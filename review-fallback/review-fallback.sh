#!/usr/bin/env bash
# Requests one fallback reviewer when Codex cannot review the head (see the README).
#
# The environment holds GH_TOKEN, REQUEST_TOKEN, OWNER, REPOSITORY, PULL_REQUEST, FALLBACK_REVIEWER and DRY_RUN.  No
# code of the pull request is checked out or run.
set -euo pipefail

codex='chatgpt-codex-connector[bot]'
devin='devin-ai-integration[bot]'
sourcery='sourcery-ai[bot]'
coderabbit='coderabbitai[bot]'
cubic='cubic-dev-ai[bot]'
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# The default also applies when the script is invoked directly.
fallback_reviewer="${FALLBACK_REVIEWER-devin}"
case "${fallback_reviewer}" in
  devin|sourcery|coderabbit|cubic|kai|qodo|greptile|random) ;;
  *) echo "::error::fallback-reviewer must be devin, sourcery, coderabbit, cubic, kai, qodo, greptile or random."; exit 1 ;;
esac

# Runs a command which changes something, or only tells that it would.
act() {
  if [[ "${DRY_RUN}" == true ]]; then
    echo "Would run: $*"
  else
    "$@"
  fi
}

[[ "${PULL_REQUEST}" =~ ^[0-9]+$ ]] || { echo "::error::'${PULL_REQUEST}' is not a pull request."; exit 1; }
if [[ -z "${REQUEST_TOKEN}" ]]; then
  echo "::error::The token which requests reviews is empty: is the secret of the workflow set?"
  exit 1
fi

pull_request="$(gh api "repos/${REPOSITORY}/pulls/${PULL_REQUEST}")"
if ! jq --exit-status --arg repository "${REPOSITORY}" --arg owner "${OWNER}" \
    '.state == "open" and (.draft | not) and .head.repo.full_name == $repository and .user.login == $owner' \
    <<< "${pull_request}" > /dev/null; then
  echo "Only the owner's open pull requests get a review."
  exit 0
fi
sha="$(jq -r '.head.sha' <<< "${pull_request}")"
[[ "${sha}" =~ ^[0-9a-f]{40}$ ]] || { echo "::error::Invalid pull request head."; exit 1; }

# Everything said on the pull request, in comments and in reviews, oldest first.
said="$( {
  gh api --paginate "repos/${REPOSITORY}/issues/${PULL_REQUEST}/comments?per_page=100" \
      --jq '.[] | {login: .user.login, body: (.body // ""), at: .created_at, node: .node_id}'
  gh api --paginate "repos/${REPOSITORY}/pulls/${PULL_REQUEST}/reviews?per_page=100" \
      --jq '.[] | {login: .user.login, body: (.body // ""), at: .submitted_at, node: .node_id,
          state: .state, commit: .commit_id}'
} | jq -s 'sort_by(.at)')"

# Once the head has been reviewed, no other reviewer is asked, even though an earlier usage limit
# answer or refusal about the same head is still in the conversation.  A review of the head is a Codex
# receipt naming its commit (whatever the verdict), an approval of Sourcery or CodeRabbit, or an explicit review
# from a supported provider (including findings).
if jq -L "${root}" --exit-status --arg repo "${REPOSITORY}" --arg sha "${sha}" --arg codex "${codex}" --arg sourcery "${sourcery}" \
    --arg coderabbit "${coderabbit}" --arg devin "${devin}" --arg cubic "${cubic}" \
    'include "review-verdicts";
    any(.[];
        (.login as $login | .body | new_comment_review($login) and new_comment_head($login; $repo; $sha))
        or (.commit == $sha and (.login | kai or qodo or greptile) and (.state | IN("APPROVED", "CHANGES_REQUESTED", "COMMENTED")))
        or (.login == $codex and (.body | contains("<!-- codex-review-receipt:v1 -->"))
            and ((.body | capture("Reviewed commit:\\*\\* `(?<commit>[0-9a-f]{7,40})`") | .commit) as $commit
                | $sha | startswith($commit)))
        or (.commit == $sha
            and (((.login == $sourcery or .login == $coderabbit) and .state == "APPROVED")
                or (.login == $sourcery and (.body | startswith("Hey - ")))
                or (.login == $cubic and (.state == "APPROVED" or .state == "CHANGES_REQUESTED"
                    or (.state == "COMMENTED" and ((.body | contains("<!-- cubic:review-summary:start -->")
                        and contains("<!-- cubic:review-summary:end -->"))
                        or (.body | test("^\\*\\*(No issues found|[1-9][0-9]* issues? found|[1-9][0-9]* existing issues? remain)"))))))
                or (.login == $devin and (.state == "APPROVED" or .state == "CHANGES_REQUESTED"
                    or (.state == "COMMENTED" and (.body | test("(?m)^## ✅ Devin Review: No Issues Found|^\\*\\*Devin Review\\*\\* found [0-9]+ (new )?potential issues?\\."))))))))' \
    <<< "${said}" > /dev/null; then
  echo "${sha} has been reviewed: no other reviewer is asked."
  exit 0
fi

# When the owner asked for a review with this text, for this head: empty if never.
requested_at() {
  jq -r --arg owner "${OWNER}" --arg start "$1" --arg sha "${sha}" \
      '[.[] | select(.login == $owner and (.body | startswith($start)) and (.body | contains($sha)))]
          | last | .at // empty' <<< "${said}"
}

# Whether the workflow has already given this a thumbs up: it has been dealt with.
acknowledged() {
  local subject="$1" mine
  mine="$(gh api graphql -F subject="${subject}" \
      -f query='query($subject: ID!) { node(id: $subject) { ... on Reactable { reactionGroups { content viewerHasReacted } } } }' \
      --jq '.data.node.reactionGroups[] | select(.content == "THUMBS_UP" and .viewerHasReacted) | .content')"
  [[ -n "${mine}" ]]
}

# The node of the first refusal of a reviewer after a time which has not been dealt with: empty if
# there is none.
refusal_after() {
  local login="$1" pattern="$2" after="$3" node
  while read -r node; do
    [[ -n "${node}" ]] || continue
    if ! acknowledged "${node}"; then
      echo "${node}"
      return
    fi
  done <<< "$(jq -r --arg login "${login}" --arg pattern "${pattern}" --arg after "${after}" --arg sha "${sha}" \
      '.[] | select(.login == $login and .at >= $after and (.commit == null or .commit == $sha) and (.body | test($pattern))) | .node' <<< "${said}")"
}

# Gives the Codex refusal a thumbs up.
acknowledge() {
  local subject="$1"
  [[ -n "${subject}" ]] || return 0
  act gh api graphql --silent -F subject="${subject}" \
      -f query='mutation($subject: ID!) { addReaction(input: {subjectId: $subject, content: THUMBS_UP}) { clientMutationId } }' \
      || echo "::warning::Could not acknowledge the refusal."
}

# The first fallback request for this head is terminal, even if the configuration changes
# or an older version of the action already requested a fallback. Never roll random again
# for this SHA: a new head draws independently.
for command in '/devin review' '@sourcery-ai review' '@coderabbitai review' '@cubic-dev-ai review' '@kaicontext review' '/qodo-review' '@greptileai'; do
  if [[ -n "$(requested_at "${command}")" ]]; then
    echo "A fallback reviewer was already requested for ${sha}."
    exit 0
  fi
done

codex_asked="$(requested_at '@codex review')"
[[ -n "${codex_asked}" ]] || exit 0
refusal="$(refusal_after "${codex}" '^You have reached your Codex usage limits' "${codex_asked}")"
[[ -n "${refusal}" ]] || exit 0

if [[ "${fallback_reviewer}" == random ]]; then
  fallback_reviewer="$(shuf -n 1 -e devin sourcery coderabbit cubic kai qodo greptile)"
fi
case "${fallback_reviewer}" in
  devin) command='/devin review' ;;
  sourcery) command='@sourcery-ai review' ;;
  coderabbit) command='@coderabbitai review' ;;
  cubic) command='@cubic-dev-ai review this PR' ;;
  kai) command='@kaicontext review' ;;
  qodo) command='/qodo-review' ;;
  greptile) command='@greptileai' ;;
  *) echo "::error::Unexpected fallback reviewer: ${fallback_reviewer}."; exit 1 ;;
esac

# Request before acknowledging: a failed request can be retried on another delivery.
GH_TOKEN="${REQUEST_TOKEN}" act gh api "repos/${REPOSITORY}/issues/${PULL_REQUEST}/comments" --silent \
    -f body="${command}

<!-- review-fallback ${sha} -->"
acknowledge "${refusal}"
