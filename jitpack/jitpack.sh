#!/usr/bin/env bash
# Has JitPack build a revision, waits for the publication and fetches the log of the build.
#
# JitPack answers HTTP 429 to a runner which asks too often.  The build goes on after JitPack gave up
# on the request which started it, so look again at growing intervals, never in a tight loop, and
# wait as long as a Retry-After header says.
#
# Environment: REPOSITORY (owner/name), VERSION, MODULE (artifact of a multi-module build, empty for
# a single module), JITPACK_TIMEOUT, JITPACK_DELAY and JITPACK_MAX_DELAY (seconds), and JITPACK_OUT (a folder
# of its own for the files, the current directory if unset).  Writes jitpack-publication.pom and
# jitpack-build.log there.
set -euo pipefail

# First of all, so that a refused input never leaves the log of an earlier use to be uploaded, and
# never write through a link which something else left there.  Only files of the three names are
# removed, in the folder of the action: nothing of the workspace of the caller is touched.
cd "${JITPACK_OUT:-.}"
rm -f -- jitpack-publication.pom jitpack-build.log jitpack-status.json

[[ "${REPOSITORY:?}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || { echo "Invalid repository" >&2; exit 2; }
# JitPack writes the slashes of a tag as tildes.
: "${VERSION:?}"
tilde='~' # a literal one: newer versions of bash would expand it to the home folder
VERSION=${VERSION//\//$tilde}
[[ "${VERSION}" =~ ^[A-Za-z0-9_.+~-]+$ ]] || { echo "Invalid version" >&2; exit 2; }
[[ "${MODULE:-}" =~ ^[A-Za-z0-9_.-]*$ ]] || { echo "Invalid module" >&2; exit 2; }
# Checked before any arithmetic, which would evaluate whatever it is given.
timeout="${JITPACK_TIMEOUT:-1200}"
delay="${JITPACK_DELAY:-30}"
max_delay="${JITPACK_MAX_DELAY:-120}"
for seconds in "${timeout}" "${delay}" "${max_delay}"; do
  # Zero would ask JitPack in a tight loop.
  [[ "${seconds}" =~ ^[0-9]{1,6}$ ]] && ((10#${seconds} > 0)) \
      || { echo "Invalid number of seconds" >&2; exit 2; }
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
delay=$((10#${delay}))
max_delay=$((10#${max_delay}))
deadline=$((SECONDS + 10#${timeout}))
headers="$(mktemp)"
trap 'rm -f "${headers}"' EXIT
fetch() { # url output max-time: prints the HTTP status, 000 without an answer
  local url="$1" output="$2" max_time="$3"
  local left=$((deadline - SECONDS))
  : > "${headers}"
  # Ask nothing once the time is up.
  if ((left <= 0)); then echo 000; return; fi
  if ((left < max_time)); then max_time="${left}"; fi
  curl --proto '=https' --silent --show-error --location --max-time "${max_time}" \
      --dump-header "${headers}" --output "${output}" --write-out '%{http_code}' "${url}" || true
}

retry_after() { # the seconds of the Retry-After header of the last answer, if any
  local value then
  value="$(tr -d '\r' < "${headers}" \
      | awk 'tolower($1) == "retry-after:" { sub(/^[^:]*:[ \t]*/, ""); v = $0 } END { print v }')"
  if [[ "${value}" =~ ^[0-9]{1,9}$ ]]; then
    echo $((10#${value}))
  elif [[ "${value}" == *GMT ]] && then="$(date -d "${value}" +%s 2>/dev/null)"; then
    # The other form of the header: the time before which not to ask again.
    echo $((then - $(date +%s)))
  fi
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
    # The log is another request: a wait which came with the answer holds for it too.
    after="$(retry_after)"
    if [[ -n "${after}" ]] && ! pause "${after}"; then
      echo "JitPack asked to be left alone: the log is not asked for" | tee jitpack-build.log
      rm -f jitpack-status.json
      exit 0
    fi
    break
  fi
  after="$(retry_after)"
  # Do not ask the status of a build before the wait which the publication asked for is over.
  if [[ "${code}" != 429 && -z "${after}" ]]; then
    state="$(fetch "${status_url}" jitpack-status.json 60)"
    status_after="$(retry_after)"
    if [[ -n "${status_after}" ]]; then
      # Wait as long as this answer says, whatever its status.
      after="${status_after}"
    fi
    if [[ "${state}" == 429 ]]; then
      # A refusal.
      code=429
    elif [[ "${state}" == 200 ]] && grep -Eq '"status"[[:space:]]*:[[:space:]]*"Error"' jitpack-status.json; then
      echo "JitPack reports that the build failed" >&2
      # A wait which was asked for holds before the log is asked for too.
      if [[ -n "${after}" ]] && ! pause "${after}"; then refused=true; fi
      break
    fi
  fi
  if ! pause "${after}"; then
    echo "JitPack did not publish in time" >&2
    # Any wait which JitPack asked for and which does not fit holds for the log as well.
    [[ "${code}" != 429 && -z "${after}" ]] || refused=true
    break
  fi
done
rm -f jitpack-status.json

# JitPack asked to be left alone for longer than there is time: do not ask for the log.
if [[ "${refused}" == true ]]; then
  echo "JitPack refused the last request: the log is not asked for" | tee jitpack-build.log
  exit 1
fi

# Without --retry-delay curl backs off by itself and obeys Retry-After.  The log goes to the file,
# and is shown with a prefix on each line: a line which starts with two colons would otherwise be
# taken by the runner for one of its workflow commands; the commands are also stopped for the time
# of the display, as the older form of them is found anywhere in a line.
curl --proto '=https' --fail --silent --show-error --location --retry 7 --retry-all-errors \
    --retry-max-time 600 --max-time 120 --output jitpack-build.log "${base}/${VERSION}/build.log" || result=1
if [[ -f jitpack-build.log ]]; then
  stop_token="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
  echo "::stop-commands::${stop_token}"
  tr -d '\r' < jitpack-build.log | sed 's/^/| /'
  echo "::${stop_token}::"
fi
exit "${result}"
