#!/usr/bin/env bash
# Hands a pull request to the next reviewer when one cannot review its head, for the action of this
# directory (see its README).
#
# The environment holds GH_TOKEN, REQUEST_TOKEN, OWNER, REPOSITORY, PULL_REQUEST and DRY_RUN.  No
# code of the pull request is checked out or run.
set -euo pipefail

codex='chatgpt-codex-connector[bot]'
sourcery='sourcery-ai[bot]'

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

# Everything said on the pull request, in comments and in reviews, oldest first.
said="$( {
  gh api --paginate "repos/${REPOSITORY}/issues/${PULL_REQUEST}/comments?per_page=100" \
      --jq '.[] | {login: .user.login, body: (.body // ""), at: .created_at, node: .node_id}'
  gh api --paginate "repos/${REPOSITORY}/pulls/${PULL_REQUEST}/reviews?per_page=100" \
      --jq '.[] | {login: .user.login, body: (.body // ""), at: .submitted_at, node: .node_id}'
} | jq -s 'sort_by(.at)')"

# When the owner asked for a review with this text, for this head: empty if never.
requested_at() {
  jq -r --arg owner "${OWNER}" --arg start "$1" --arg sha "${sha}" \
      '[.[] | select(.login == $owner and (.body | startswith($start)) and (.body | contains($sha)))]
          | last | .at // empty' <<< "${said}"
}

# The node of the first refusal of a reviewer after a time: empty if there is none.
refusal_after() {
  jq -r --arg login "$1" --arg pattern "$2" --arg after "$3" \
      '[.[] | select(.login == $login and .at >= $after and (.body | test($pattern)))] | first | .node // empty' \
      <<< "${said}"
}

# Acknowledges a refusal, then asks the next reviewer, once for each head.
hand_over() {
  local refusal="$1" command="$2"
  act gh api graphql --silent -F subject="${refusal}" \
      -f query='mutation($subject: ID!) { addReaction(input: {subjectId: $subject, content: THUMBS_UP}) { clientMutationId } }' \
      || echo "::warning::Could not acknowledge the refusal."
  if [[ -n "$(requested_at "${command}")" ]]; then
    echo "${command} was already requested for ${sha}."
    return
  fi
  GH_TOKEN="${REQUEST_TOKEN}" act gh api "repos/${REPOSITORY}/issues/${PULL_REQUEST}/comments" --silent \
      -f body="${command}

<!-- review-fallback ${sha} -->"
}

codex_asked="$(requested_at '@codex review')"
if [[ -n "${codex_asked}" ]]; then
  refusal="$(refusal_after "${codex}" '^You have reached your Codex usage limits' "${codex_asked}")"
  [[ -z "${refusal}" ]] || hand_over "${refusal}" '@sourcery-ai review'
fi

# Whatever Sourcery says it is sorry for (a limit, too large a diff), it has not reviewed.
sourcery_asked="$(requested_at '@sourcery-ai review')"
if [[ -n "${sourcery_asked}" ]]; then
  refusal="$(refusal_after "${sourcery}" '^Sorry' "${sourcery_asked}")"
  [[ -z "${refusal}" ]] || hand_over "${refusal}" '@coderabbitai review'
fi
