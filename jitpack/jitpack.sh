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
# JitPack writes the slashes of a tag as tildes.
: "${VERSION:?}"
tilde='~' # a literal one: newer versions of bash would expand it to the home folder
VERSION=${VERSION//\//$tilde}
[[ "${VERSION}" =~ ^[A-Za-z0-9_.+~-]+$ ]] || { echo "Invalid version" >&2; exit 2; }
[[ "${MODULE:-}" =~ ^[A-Za-z0-9_.-]*$ ]] || { echo "Invalid module" >&2; exit 2; }
# Checked before any arithmetic, which would evaluate whatever it is given.
for seconds in "${TIMEOUT:-1200}" "${DELAY:-30}" "${MAX_DELAY:-120}"; do
  [[ "${seconds}" =~ ^[0-9]{1,6}$ ]] || { echo "Invalid number of seconds" >&2; exit 2; }
done

owner="${REPOSITORY%%/*}"
name="${REPOSITORY#*/}"
base="https://jitpack.io/com/github/${owner}/${name}"
if [[ -n "${MODULE:-}" ]]; then
  artifact="${base}/${MODULE}/${VERSION}/${MODULE}-${VERSION}.pom"
else
  artifact="${base}/${VERSION}/${name}-${VERSION}.pom"
fi
status_url="https://jitpack.io/api/builds/com.github.${owner}/${name}/${VERSION}"
delay=$((10#${DELAY:-30}))
max_delay=$((10#${MAX_DELAY:-120}))
start=${SECONDS}
deadline=$((start + 10#${TIMEOUT:-1200}))
headers="$(mktemp)"
trap 'rm -f "${headers}"' EXIT
# Never write through a link which something else left there.
rm -f jitpack-publication.pom jitpack-build.log jitpack-status.json

fetch() { # url output max-time: prints the HTTP status, 000 without an answer
  local url="$1" output="$2" max_time="$3"
  local left=$((deadline - SECONDS))
  : > "${headers}"
  # Ask nothing once the time is up, but for the first request.
  if ((left <= 0 && SECONDS > start)); then echo 000; return; fi
  if ((left < max_time)); then max_time=$((left > 1 ? left : 1)); fi
  curl --proto '=https' --silent --show-error --location --max-time "${max_time}" \
      --dump-header "${headers}" --output "${output}" --write-out '%{http_code}' "${url}" || true
}

retry_after() { # the seconds of the Retry-After header of the last answer, if any
  tr -d '\r' < "${headers}" | awk 'tolower($1) == "retry-after:" && $2 ~ /^[0-9]+$/ { s = $2 } END { print s }'
}

pause() { # waits the longer of the current delay and $1 seconds, or fails at the deadline
  local after="$1" wait="${delay}"
  if [[ -n "${after}" && "${after}" -gt "${wait}" ]]; then wait="${after}"; fi
  ((SECONDS + wait < deadline)) || return 1
  echo "Next look in ${wait}s"
  sleep "${wait}"
  delay=$((delay * 2 > max_delay ? max_delay : delay * 2))
}

result=1
refused=false
while true; do
  code="$(fetch "${artifact}" jitpack-publication.pom 420)"
  echo "Publication: HTTP ${code}"
  if [[ "${code}" == 200 ]]; then
    result=0
    break
  fi
  after="$(retry_after)"
  if [[ "${code}" != 429 ]]; then
    state="$(fetch "${status_url}" jitpack-status.json 60)"
    if [[ "${state}" == 429 ]]; then
      # Wait as long as this answer says, and treat it as a refusal.
      code=429
      after="$(retry_after)"
    elif [[ "${state}" == 200 ]] && grep -Eq '"status"[[:space:]]*:[[:space:]]*"Error"' jitpack-status.json; then
      echo "JitPack reports that the build failed" >&2
      break
    fi
  fi
  if ! pause "${after}"; then
    echo "JitPack did not publish in time" >&2
    [[ "${code}" != 429 ]] || refused=true
    break
  fi
done
rm -f jitpack-status.json

# JitPack asked to be left alone for longer than there is time: do not ask for the log.
if [[ "${refused}" == true ]]; then
  echo "JitPack refused the last request: the log is not asked for" | tee jitpack-build.log
  exit 1
fi

# Without --retry-delay curl backs off by itself and obeys Retry-After.
curl --proto '=https' --fail --silent --show-error --location --retry 7 --retry-all-errors \
    --retry-max-time 600 --max-time 120 "${base}/${VERSION}/build.log" 2>&1 | tee jitpack-build.log || result=1
exit "${result}"
