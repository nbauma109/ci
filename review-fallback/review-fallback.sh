#!/usr/bin/env bash
# Hands a pull request to the next reviewer when one cannot review its head, for the action of this
# directory (see its README).
#
# The environment holds GH_TOKEN, REQUEST_TOKEN, OWNER, REPOSITORY, PULL_REQUEST and DRY_RUN.  No
# code of the pull request is checked out or run.
set -euo pipefail

codex='chatgpt-codex-connector[bot]'
devin='devin-ai-integration[bot]'
sourcery='sourcery-ai[bot]'
coderabbit='coderabbitai[bot]'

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
# receipt naming its commit (whatever the verdict), an approval of Sourcery or CodeRabbit, or a review
# summary of Sourcery or Devin (including findings).
if jq --exit-status --arg sha "${sha}" --arg codex "${codex}" --arg sourcery "${sourcery}" \
    --arg coderabbit "${coderabbit}" --arg devin "${devin}" \
    'any(.[];
        (.login == $codex and (.body | contains("<!-- codex-review-receipt:v1 -->"))
            and ((.body | capture("Reviewed commit:\\*\\* `(?<commit>[0-9a-f]{7,40})`") | .commit) as $commit
                | $sha | startswith($commit)))
        or (.commit == $sha
            and (((.login == $sourcery or .login == $coderabbit) and .state == "APPROVED")
                or (.login == $sourcery and (.body | startswith("Hey - ")))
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

# Gives a refusal a thumbs up.  A refusal made by a check alone has nothing to react to.
acknowledge() {
  local subject="$1"
  [[ -n "${subject}" ]] || return 0
  act gh api graphql --silent -F subject="${subject}" \
      -f query='mutation($subject: ID!) { addReaction(input: {subjectId: $subject, content: THUMBS_UP}) { clientMutationId } }' \
      || echo "::warning::Could not acknowledge the refusal."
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

# Acknowledges a refusal, then asks the next reviewer, once for each head.
hand_over() {
  local refusal="$1" command="$2"
  if [[ -n "$(requested_at "${command}")" ]]; then
    echo "${command} was already requested for ${sha}."
  else
    GH_TOKEN="${REQUEST_TOKEN}" act gh api "repos/${REPOSITORY}/issues/${PULL_REQUEST}/comments" --silent \
        -f body="${command}

<!-- review-fallback ${sha} -->"
  fi
  # The thumbs up says that the refusal has been dealt with, so it comes after the request.
  acknowledge "${refusal}"
}

# Only the furthest requested reviewer for this head can hand it over. This also lets an
# existing Sourcery/CodeRabbit request from before the Devin rollout finish without restarting.
codex_asked="$(requested_at '@codex review')"
devin_asked="$(requested_at '/devin review')"
sourcery_asked="$(requested_at '@sourcery-ai review')"
coderabbit_asked="$(requested_at '@coderabbitai review')"
if [[ -z "${coderabbit_asked}" ]]; then
  if [[ -n "${sourcery_asked}" ]]; then
    # A missing review label is not a refusal.
    refusal="$(refusal_after "${sourcery}" '^Sorry' "${sourcery_asked}")"
    if [[ -n "${refusal}" ]] || check_refused 'Sourcery review' 'reached its review limit' "${sourcery_asked}"; then
      hand_over "${refusal}" '@coderabbitai review'
    fi
  elif [[ -n "${devin_asked}" ]]; then
    # Only an explicit refusal qualifies, not a finding, pending status or silence.
    # The GitHub app posts a commit status named Devin Review; only its own status counts.
    devin_limit='(?i)^(?:#{1,6} )?(?:Devin Review[: ]+)?(?:Sorry[,! ]*)?(?:(?:you have|you have already|Devin has|we have) reached (?:your|the|its) [^.!\n]*limit|(?:review |usage |spending |rate )?limit (?:reached|exceeded)|quota exceeded|out of credits|insufficient (?:credits|quota)|(?:cannot|could not|unable to|failed to) (?:start|run|perform|complete) (?:a |the )?review)'
    refusal="$(refusal_after "${devin}" "${devin_limit}" "${devin_asked}")"
    devin_status="$(gh api "repos/${REPOSITORY}/commits/${sha}/status")"
    if jq -e --arg devin "${devin}" --arg after "${devin_asked}" \
        'any(.statuses[]; .context == "Devin Review" and .creator.login == $devin
            and .updated_at >= $after and .state == "success")' <<< "${devin_status}" > /dev/null; then
      echo "Devin completed its review of ${sha}: no other reviewer is asked."
      exit 0
    fi
    limited_status="$(jq -r --arg devin "${devin}" --arg after "${devin_asked}" --arg pattern "${devin_limit}" \
        '.statuses[] | select(.context == "Devin Review" and .creator.login == $devin
            and .updated_at >= $after and (.state == "error" or .state == "failure")
            and ((.description // "") | test($pattern))) | .id' <<< "${devin_status}")"
    if [[ -n "${refusal}" || -n "${limited_status}" ]]; then
      hand_over "${refusal}" '@sourcery-ai review'
    fi
  elif [[ -n "${codex_asked}" ]]; then
    refusal="$(refusal_after "${codex}" '^You have reached your Codex usage limits' "${codex_asked}")"
    [[ -z "${refusal}" ]] || hand_over "${refusal}" '/devin review'
  fi
fi

# CodeRabbit is the last one: when it is limited too, say so once.
if [[ -n "${coderabbit_asked}" ]]; then
  refusal="$(refusal_after "${coderabbit}" 'Review limit reached|Rate Limit Exceeded' "${coderabbit_asked}")"
  limited_status="$(gh api "repos/${REPOSITORY}/commits/${sha}/status" \
      --jq '.statuses[] | select(.context == "CodeRabbit" and .description == "Review rate limited") | .id')"
  if [[ -n "${refusal}" || -n "${limited_status}" ]] \
      || check_refused 'CodeRabbit' 'Review rate limited' "${coderabbit_asked}"; then
    acknowledge "${refusal}"
    notice="<!-- review-fallback exhausted ${sha} -->"
    if jq --exit-status --arg notice "${notice}" 'any(.[]; .body | contains($notice))' <<< "${said}" > /dev/null; then
      echo "It was already said that no reviewer is left for ${sha}."
    else
      act gh api "repos/${REPOSITORY}/issues/${PULL_REQUEST}/comments" --silent \
          -f body="No reviewer could review ${sha}: Codex, Devin, Sourcery and CodeRabbit were tried. Ask one of them again later.

${notice}"
    fi
  fi
fi
