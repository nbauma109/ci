#!/usr/bin/env bash
# Has JitPack build a revision, waits for the publication and fetches the log of the build.
#
# JitPack answers HTTP 429 to a runner which asks too often.  The build goes on after JitPack gave up
# on the request which started it, so look again at growing intervals, never in a tight loop, and
# wait as long as a Retry-After header says.
#
# Environment: REPOSITORY (owner/name), VERSION, MODULE (artifact of a multi-module build, empty for
# a single module), TIMEOUT, DELAY and MAX_DELAY (seconds).  Writes jitpack-publication.pom and
# jitpack-build.log in the current directory.
set -euo pipefail

[[ "${REPOSITORY:?}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || { echo "Invalid repository" >&2; exit 2; }
[[ "${VERSION:?}" =~ ^[A-Za-z0-9_.+-]+$ ]] || { echo "Invalid version" >&2; exit 2; }
[[ "${MODULE:-}" =~ ^[A-Za-z0-9_.-]*$ ]] || { echo "Invalid module" >&2; exit 2; }

owner="${REPOSITORY%%/*}"
name="${REPOSITORY#*/}"
base="https://jitpack.io/com/github/${owner}/${name}"
if [[ -n "${MODULE:-}" ]]; then
  artifact="${base}/${MODULE}/${VERSION}/${MODULE}-${VERSION}.pom"
else
  artifact="${base}/${VERSION}/${name}-${VERSION}.pom"
fi
status_url="https://jitpack.io/api/builds/com.github.${owner}/${name}/${VERSION}"
delay="${DELAY:-30}"
max_delay="${MAX_DELAY:-120}"
deadline=$((SECONDS + ${TIMEOUT:-1200}))
headers="$(mktemp)"
trap 'rm -f "${headers}"' EXIT

fetch() { # url output max-time: prints the HTTP status, 000 without an answer
  local url="$1" output="$2" max_time="$3"
  : > "${headers}"
  curl --proto '=https' --silent --show-error --location --max-time "${max_time}" \
      --dump-header "${headers}" --output "${output}" --write-out '%{http_code}' "${url}" || true
}

pause() { # waits the longer of the current delay and Retry-After, or fails at the deadline
  local after wait="${delay}"
  after="$(tr -d '\r' < "${headers}" | awk 'tolower($1) == "retry-after:" && $2 ~ /^[0-9]+$/ { s = $2 } END { print s }')"
  if [[ -n "${after}" && "${after}" -gt "${wait}" ]]; then wait="${after}"; fi
  ((SECONDS + wait < deadline)) || return 1
  echo "Next look in ${wait}s"
  sleep "${wait}"
  delay=$((delay * 2 > max_delay ? max_delay : delay * 2))
}

result=1
while true; do
  code="$(fetch "${artifact}" jitpack-publication.pom 420)"
  echo "Publication: HTTP ${code}"
  if [[ "${code}" == 200 ]]; then
    result=0
    break
  fi
  if [[ "${code}" != 429 ]]; then
    state="$(fetch "${status_url}" jitpack-status.json 60)"
    if [[ "${state}" == 200 ]] && grep -Eq '"status"[[:space:]]*:[[:space:]]*"Error"' jitpack-status.json; then
      echo "JitPack reports that the build failed" >&2
      break
    fi
  fi
  pause || { echo "JitPack did not publish in time" >&2; break; }
done
rm -f jitpack-status.json

# Without --retry-delay curl backs off by itself and obeys Retry-After.
curl --proto '=https' --fail --silent --show-error --location --retry 7 --retry-all-errors \
    --retry-max-time 600 --max-time 120 "${base}/${VERSION}/build.log" 2>&1 | tee jitpack-build.log || result=1
exit "${result}"
