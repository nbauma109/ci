#!/usr/bin/env bash
# Waits for the check of SonarQube Cloud on a commit, for the action of this directory.
#
# The environment holds GH_TOKEN, REPOSITORY, SHA, CHECK_NAME, APP, ATTEMPTS and INTERVAL (in seconds).
set -euo pipefail

if [[ ! "${SHA}" =~ ^[0-9a-f]{7,40}$ ]]; then
  echo "::error::'${SHA}' is not a commit."
  exit 1
fi

name="$(jq -rn --arg name "${CHECK_NAME}" '$name | @uri')"
for attempt in $(seq 1 "${ATTEMPTS}"); do
  result="$(gh api "repos/${REPOSITORY}/commits/${SHA}/check-runs?check_name=${name}" \
      --jq ".check_runs[] | select(.app.slug == env.APP) | .status + \" \" + (.conclusion // \"none\")")"
  if [[ "${result}" == completed* ]]; then
    echo "${result}"
    [[ "${result}" == "completed success" ]]
    exit
  fi

  echo "Attempt ${attempt}: SonarQube Cloud has not reported yet."
  sleep "${INTERVAL}"
done
exit 1
