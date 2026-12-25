#!/usr/bin/env bash
# Finds the pull request of a fork to be reviewed, for the action of this directory.
#
# The environment holds GH_TOKEN, REPOSITORY, DEFAULT_BRANCH, HEAD_REPOSITORY, HEAD_BRANCH, SHA and
# GITHUB_OUTPUT.  It only reads: the names of the fork are data.
set -euo pipefail

leave() { echo "No review to request: $1"; exit 0; }

[[ "${SHA}" =~ ^[0-9a-f]{40}$ ]] || { echo "::error::'${SHA}' is not a commit."; exit 1; }
[[ "${HEAD_REPOSITORY}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] \
    || { echo "::error::'${HEAD_REPOSITORY}' is not a repository."; exit 1; }
[[ "${HEAD_REPOSITORY}" != "${REPOSITORY}" ]] || leave "the branch is not in a fork."

# A run of a fork does not name its pull request: it is the open one of that branch.
pulls="$(gh api --method GET "repos/${REPOSITORY}/pulls" -f state=open \
    -f head="${HEAD_REPOSITORY%%/*}:${HEAD_BRANCH}" -f base="${DEFAULT_BRANCH}" -f per_page=100)"
number="$(jq -r --arg sha "${SHA}" --arg repository "${HEAD_REPOSITORY}" \
    'first(.[] | select(.head.sha == $sha and .head.repo.full_name == $repository and (.draft | not))
        | .number) // empty' <<< "${pulls}")"
[[ -n "${number}" ]] || leave "no open pull request into ${DEFAULT_BRANCH} has ${SHA} as its head."
[[ "${number}" =~ ^[0-9]+$ ]] || { echo "::error::'${number}' is not a pull request."; exit 1; }

# The run of a fork takes its workflows from the merge of its pull request: one which changes them,
# or the actions beside them, says nothing about its checks.  GitHub lists 3000 files at most.
changed="$(gh api "repos/${REPOSITORY}/pulls/${number}" --jq .changed_files)"
(( changed <= 3000 )) || leave "#${number} changes too many files to be listed."
own="$(gh api --paginate "repos/${REPOSITORY}/pulls/${number}/files?per_page=100" \
    --jq '.[] | .filename, (.previous_filename // empty) | select(startswith(".github/"))')"
[[ -z "${own}" ]] || leave "#${number} changes .github, so it is left to be requested by hand."

# The files listed have to be those of the commit of the run.
head="$(gh api "repos/${REPOSITORY}/pulls/${number}" --jq .head.sha)"
[[ "${head}" == "${SHA}" ]] || leave "#${number} has moved on from ${SHA}."

echo "A review of ${REPOSITORY}#${number} at ${SHA} can be requested."
{
  echo "pull-request=${number}"
  echo "sha=${SHA}"
} >> "${GITHUB_OUTPUT}"
