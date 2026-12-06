#!/usr/bin/env bash
# Requests the review of Codex, for the action of this directory.
#
# The environment holds GH_TOKEN, OWNER, REPOSITORY, PULL_REQUEST, SHA, MESSAGE and DRY_RUN.
set -euo pipefail

if [[ -z "${GH_TOKEN}" ]]; then
  echo "::error::The token is empty: is the secret of the workflow set?"
  exit 1
fi
[[ "${PULL_REQUEST}" =~ ^[0-9]+$ ]] || { echo "::error::'${PULL_REQUEST}' is not a pull request."; exit 1; }
[[ "${SHA}" =~ ^[0-9a-f]{40}$ ]] || { echo "::error::'${SHA}' is not a commit."; exit 1; }

account="$(gh api user --jq .login)"
if [[ "${account}" != "${OWNER}" ]]; then
  echo "::error::The token belongs to ${account}, not to ${OWNER}."
  exit 1
fi

# Rerunning jobs must not pay for a second review of the same commit.
requested="$(gh api --paginate "repos/${REPOSITORY}/issues/${PULL_REQUEST}/comments?per_page=100" \
    --jq ".[] | select(.user.login == env.OWNER and (.body | startswith(\"@codex review\")) and (.body | contains(\"${SHA:0:8}\"))) | .id")"
if [[ -n "${requested}" ]]; then
  echo "A Codex review of ${SHA} was already requested."
  exit 0
fi

# The head is named in the first line, which is also what the check above looks for.
body="@codex review this commit ${SHA}

${MESSAGE//SHA/${SHA}}"
if [[ "${DRY_RUN}" == true ]]; then
  echo "Would comment on ${REPOSITORY}#${PULL_REQUEST}:"
  echo "${body}"
else
  gh api "repos/${REPOSITORY}/issues/${PULL_REQUEST}/comments" --silent -f body="${body}"
fi
