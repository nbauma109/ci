#!/usr/bin/env bash
# Requests a fallback reviewer when Codex cannot review the head (see the README).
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
    '.state == "open" and (.draft | not) and .head.repo != null
        and (.head.repo.full_name != $repository or .user.login == $owner)' \
    <<< "${pull_request}" > /dev/null; then
  echo "Only the owner's open pull requests and those of forks get a review."
  exit 0
fi
sha="$(jq -r '.head.sha' <<< "${pull_request}")"
[[ "${sha}" =~ ^[0-9a-f]{40}$ ]] || { echo "::error::Invalid pull request head."; exit 1; }

# Everything said on the pull request, in comments and in reviews, oldest first.
said="$( {
  gh api --paginate "repos/${REPOSITORY}/issues/${PULL_REQUEST}/comments?per_page=100" \
      --jq '.[] | {login: .user.login, body: (.body // ""), at: .created_at,
          updated: .updated_at, node: .node_id}'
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

# Gives a refusal a thumbs up. A refusal made by a check alone has nothing to react to.
acknowledge() {
  local subject="$1"
  [[ -n "${subject}" ]] || return 0
  act gh api graphql --silent -F subject="${subject}" \
      -f query='mutation($subject: ID!) { addReaction(input: {subjectId: $subject, content: THUMBS_UP}) { clientMutationId } }' \
      || echo "::warning::Could not acknowledge the refusal."
}

pool=(devin sourcery coderabbit cubic kai qodo greptile)

# How the request for a reviewer starts.
request_of() {
  case "$1" in
    devin) echo '/devin review' ;;
    sourcery) echo '@sourcery-ai review' ;;
    coderabbit) echo '@coderabbitai review' ;;
    cubic) echo '@cubic-dev-ai review' ;;
    kai) echo '@kaicontext review' ;;
    qodo) echo '/qodo-review' ;;
    greptile) echo '@greptileai' ;;
  esac
}

# Whether the check of this name on the head, completed after a time, says in its title or in what
# its summary shows that it did not review.
check_refused() {
  local found
  found="$(NAME="$1" PATTERN="$2" AFTER="$3" gh api --paginate \
      "repos/${REPOSITORY}/commits/${sha}/check-runs?per_page=100" \
      --jq '.check_runs[] | select(.name == env.NAME and .status == "completed" and .completed_at >= env.AFTER)
          | select((.output.title // "") + " " + ((.output.summary // "") | split("<!--")[0] // "")
              | test(env.PATTERN)) | .id')"
  [[ -n "${found}" ]]
}

# Whether a reviewer asked at a time has answered that it is out of quota, cannot take the pull
# request or will only review hours later. Sets refusal to the node of that answer, if it made one.
# A bot may edit an older comment to say so, so the time of the last edit counts.
refused() {
  local reviewer="$1" after="$2" login pattern check='' title=''
  refusal=''
  case "${reviewer}" in
    sourcery)
      login="${sourcery}" pattern='^(\*\*)?Sorry[ ,]'
      check='Sourcery review' title='reached its review limit' ;;
    coderabbit)
      login="${coderabbit}" pattern='(?m)^((> )?## )?(Review limit reached|Rate Limit Exceeded)'
      check='CodeRabbit' title='Review rate limited' ;;
    kai) login='kaicontext[bot]' pattern='(?m)^> \*\*Kai will review this change in about ' ;;
    # No such answer has been seen from the others.
    *) return 1 ;;
  esac
  refusal="$(jq -r --arg login "${login}" --arg pattern "${pattern}" --arg after "${after}" --arg sha "${sha}" \
      '[.[] | select(.login == $login and (.updated // .at) >= $after and (.commit == null or .commit == $sha)
          and (.body | test($pattern)))] | first | .node // empty' <<< "${said}")"
  [[ -n "${refusal}" ]] || { [[ -n "${check}" ]] && check_refused "${check}" "${title}" "${after}"; }
}

# The reviewers already asked for this head, the last one asked, and those left.
last='' last_at='' left=()
for reviewer in "${pool[@]}"; do
  at="$(requested_at "$(request_of "${reviewer}")")"
  if [[ -z "${at}" ]]; then
    left+=("${reviewer}")
  elif [[ -z "${last_at}" || "${at}" > "${last_at}" ]]; then
    last="${reviewer}" last_at="${at}"
  fi
done

if [[ -n "${last}" ]]; then
  # A configured reviewer is the only one. Random draws again when the last one refuses: once
  # another is asked, that refusal is no longer the answer of the last one.
  if [[ "${fallback_reviewer}" != random ]] || ! refused "${last}" "${last_at}"; then
    echo "A fallback reviewer was already requested for ${sha}."
    exit 0
  fi
  if (( ${#left[@]} == 0 )); then
    echo "::warning::Every fallback reviewer was already requested for ${sha}."
    exit 0
  fi
else
  codex_asked="$(requested_at '@codex review')"
  [[ -n "${codex_asked}" ]] || exit 0
  refusal="$(refusal_after "${codex}" '^You have reached your Codex usage limits' "${codex_asked}")"
  [[ -n "${refusal}" ]] || exit 0
fi

if [[ "${fallback_reviewer}" == random ]]; then
  fallback_reviewer="$(shuf -n 1 -e "${left[@]}")"
fi
command="$(request_of "${fallback_reviewer}")"
[[ -n "${command}" ]] || { echo "::error::Unexpected fallback reviewer: ${fallback_reviewer}."; exit 1; }
[[ "${fallback_reviewer}" != cubic ]] || command+=' this PR'

# Request before acknowledging: a failed request can be retried on another delivery.
GH_TOKEN="${REQUEST_TOKEN}" act gh api "repos/${REPOSITORY}/issues/${PULL_REQUEST}/comments" --silent \
    -f body="${command}

<!-- review-fallback ${sha} -->"
acknowledge "${refusal}"
