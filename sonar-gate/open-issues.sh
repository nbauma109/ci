#!/usr/bin/env bash
# Fails if issues are open on a pull request in SonarQube Cloud, for the action of this directory.
#
# The environment holds REPOSITORY, PROJECT (the key, if the default is not it), PULL_REQUEST and HOST.
set -euo pipefail

[[ "${PULL_REQUEST}" =~ ^[0-9]+$ ]] || { echo "::error::'${PULL_REQUEST}' is not a pull request."; exit 1; }
project="${PROJECT:-${REPOSITORY/\//_}}"

issues="$(curl --fail --silent --show-error --retry 3 --get "${HOST}/api/issues/search" \
    --data-urlencode "componentKeys=${project}" --data-urlencode "pullRequest=${PULL_REQUEST}" \
    --data-urlencode "issueStatuses=OPEN,CONFIRMED" --data-urlencode "ps=100")"
jq -r '.issues[] | "\(.component):\(.line) \(.rule) \(.message)"' <<< "${issues}"
jq --exit-status '.total == 0' <<< "${issues}" > /dev/null
