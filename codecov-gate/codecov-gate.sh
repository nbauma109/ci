#!/usr/bin/env bash
# Waits for the checks of Codecov on a commit, for the action of this directory.
#
# The environment holds GH_TOKEN, REPOSITORY, SHA, CHECKS (names, space separated), ATTEMPTS and
# INTERVAL (in seconds).
set -euo pipefail

if [[ ! "${SHA}" =~ ^[0-9a-f]{7,40}$ ]]; then
  echo "::error::'${SHA}' is not a commit."
  exit 1
fi

wanted="$(wc -w <<< "${CHECKS}")"
names="$(jq -cn --arg checks "${CHECKS}" '$checks | split(" ") | map(select(. != ""))')"

for attempt in $(seq 1 "${ATTEMPTS}"); do
  results="$(gh api --paginate "repos/${REPOSITORY}/commits/${SHA}/check-runs?per_page=100" \
      --jq ".check_runs[] | select(.name as \$name | ${names} | index(\$name)) | [.name, .status, .conclusion // \"none\"] | @tsv")"
  if [[ "$(awk -F '\t' '$2 == "completed"' <<< "${results}" | cut -f 1 | sort -u | wc -l)" -eq "${wanted}" ]]; then
    printf '%s\n' "${results}"
    [[ -z "$(awk -F '\t' '$3 != "success"' <<< "${results}")" ]]
    exit
  fi

  echo "Attempt ${attempt}: Codecov has not reported yet."
  sleep "${INTERVAL}"
done
exit 1
