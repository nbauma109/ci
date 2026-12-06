#!/usr/bin/env bash
# Fails if a review thread of a pull request is unresolved, for the action of this directory.
#
# The environment holds GH_TOKEN, OWNER, REPOSITORY and PULL_REQUEST.
set -euo pipefail

[[ "${PULL_REQUEST}" =~ ^[0-9]+$ ]] || { echo "::error::'${PULL_REQUEST}' is not a pull request."; exit 1; }

unresolved="$(gh api graphql --paginate -F owner="${OWNER}" -F name="${REPOSITORY#*/}" -F number="${PULL_REQUEST}" \
    -f query='query($owner: String!, $name: String!, $number: Int!, $endCursor: String) {
      repository(owner: $owner, name: $name) {
        pullRequest(number: $number) {
          reviewThreads(first: 100, after: $endCursor) {
            nodes { isResolved path comments(first: 1) { nodes { url } } }
            pageInfo { hasNextPage endCursor }
          }
        }
      }
    }' --jq '.data.repository.pullRequest.reviewThreads.nodes[] | select(.isResolved | not) | .path + " " + .comments.nodes[0].url')"
printf '%s\n' "${unresolved}"
[[ -z "${unresolved}" ]]
