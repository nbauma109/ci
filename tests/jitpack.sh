#!/usr/bin/env bash
# Exercise the waiting for JitPack with a mock curl.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/jitpack-tests.XXXXXX")"
trap 'rm -rf -- "${tmp}"' EXIT
mkdir "$tmp/bin"
# Each request for the publication takes the next code of $CODES; the last one repeats.
cat > "$tmp/bin/curl" <<'MOCK'
#!/usr/bin/env bash
out='' headers='' url="${!#}" previous=''
for arg in "$@"; do
  [[ "$previous" != --output ]] || out="$arg"
  [[ "$previous" != --dump-header ]] || headers="$arg"
  previous="$arg"
done
echo "$url" >> "$LOG"
case "$url" in
  *.pom)
    code="$(head -n1 "$CODES")"
    [[ "$(wc -l < "$CODES")" -le 1 ]] || sed -i.bak 1d "$CODES"
    [[ "$code" != 429 ]] || printf 'Retry-After: %s\r\n' "${RETRY_AFTER:-7}" > "$headers"
    [[ -z "${PUB_RETRY:-}" ]] || printf 'Retry-After: %s\r\n' "$PUB_RETRY" > "$headers"
    printf '%s' "$code" ;;
  */api/builds/*)
    [[ "${API_CODE:-200}" != 429 ]] || printf 'Retry-After: 3\r\n' > "$headers"
    [[ -z "${STATUS_RETRY:-}" ]] || printf 'Retry-After: %s\r\n' "$STATUS_RETRY" > "$headers"
    printf '{"status" : "%s"}' "$STATUS" > "$out"; printf '%s' "${API_CODE:-200}" ;;
  */build.log) printf '%s\n' "${BUILD_LOG:-the log}" > "$out" ;;
esac
MOCK
# Waiting is recorded among the requests, not done.
printf '#!/usr/bin/env bash\necho "sleep $1" >> "$LOG"\n' > "$tmp/bin/sleep"
chmod +x "$tmp/bin/curl" "$tmp/bin/sleep"
export PATH="$tmp/bin:$PATH" LOG="$tmp/requests" CODES="$tmp/codes" STATUS=Queued
export REPOSITORY=owner/repo VERSION=abc123 JITPACK_DELAY=2 JITPACK_MAX_DELAY=5 JITPACK_TIMEOUT=60
cd "$tmp"
log_request='build.log'
asked_for_log() { grep -q "${log_request}" "$LOG"; }
fail() { echo "FAILED: $1" >&2; cat "$tmp/out" "$LOG" >&2; exit 1; }
run() { # codes of the publication
  printf '%s\n' "$@" > "$CODES"; : > "$LOG"
  bash "$root/jitpack/jitpack.sh" > "$tmp/out" 2>&1
}

run 502 200 || fail 'a build still going on is waited for'
grep -q '^https://jitpack.io/com/github/owner/repo/abc123/repo-abc123.pom$' "$LOG" || fail 'single module'
[[ "$(cat jitpack-build.log)" == 'the log' ]] || fail 'the log is kept'
grep -qx '| the log' "$tmp/out" || fail 'the log is shown'
[[ "$(grep -c '\.pom$' "$LOG")" == 2 ]] || fail 'the publication is asked for again'

API_CODE=429 run 502 200 || fail 'a refused status request is waited out'
grep -qx 'sleep 3' "$LOG" || fail 'the Retry-After of the status is obeyed'

run 502 502 502 502 200 || fail 'a long build is waited for'
[[ "$(grep '^sleep' "$LOG" | tr '\n' ' ')" == 'sleep 2 sleep 4 sleep 5 sleep 5 ' ]] || fail 'the waits grow up to the longest'

JITPACK_DELAY=0 run 200 && fail 'a delay of zero fails'
JITPACK_DELAY='a[$(touch injected)]' run 200 && fail 'a delay which is no number fails'
[[ ! -e injected ]] || fail 'the delay is not evaluated'

run 429 200 || fail '429 is waited out'
[[ "$(sed -n '2p' "$LOG")" == 'sleep 7' && "$(sed -n '3p' "$LOG")" == *.pom ]] || fail 'Retry-After is obeyed'
! grep -q '/api/builds/' "$LOG" || fail 'nothing else is asked after a 429'

RETRY_AFTER=08 run 429 200 || fail 'a Retry-After with a leading zero'
grep -qx 'sleep 8' "$LOG" || fail 'it is read as base 10'

# Only GNU date reads the date form, which is what the runners have.
if date -d 'Thu, 01 Jan 1970 00:00:00 GMT' +%s >/dev/null 2>&1; then
  RETRY_AFTER="$(LC_ALL=C date -u -d '+20 seconds' '+%a, %d %b %Y %H:%M:%S GMT')" run 429 200 || fail 'a Retry-After date'
  grep -qE '^sleep (1[5-9]|20)$' "$LOG" || fail 'the date is waited for'
fi

MODULE=part run 200 || fail 'module'
grep -q '/owner/repo/part/abc123/part-abc123.pom$' "$LOG" || fail 'module address'

STATUS=Error run 404 && fail 'a failed build fails'
grep -q 'build failed' "$tmp/out" || fail 'a failed build is reported'

JITPACK_TIMEOUT=2 run 502 && fail 'the deadline fails'
grep -q 'in time' "$tmp/out" || fail 'the deadline is reported'
VERSION=release/1.0 run 200 || fail 'a tag with a slash'
grep -q '/release~1.0/repo-release~1.0.pom$' "$LOG" || fail 'slashes become tildes'

JITPACK_TIMEOUT=08 run 200 || fail 'a timeout with a leading zero'
JITPACK_TIMEOUT='a[$(touch injected)]' run 200 && fail 'a timeout which is no number fails'
[[ ! -e injected ]] || fail 'the timeout is not evaluated'

JITPACK_TIMEOUT=5 run 429 && fail 'a Retry-After beyond the deadline fails'
! asked_for_log || fail 'a refusing JitPack is left alone'


# A line of the log which looks like a workflow command is not passed on as one.
BUILD_LOG='::error::pretend' run 200 || fail 'a log with workflow commands'
[[ "$(grep -c '^::' "$tmp/out")" == 2 ]] || fail 'the log cannot give commands to the runner'
grep -q '^::stop-commands::' "$tmp/out" || fail 'the commands are stopped for the display'
tail -n1 "$tmp/out" | grep -Eq '^::[0-9a-f]{32}::$' || fail 'the commands are resumed'
grep -qx '| ::error::pretend' "$tmp/out" || fail 'the log is shown'
grep -qx '::error::pretend' jitpack-build.log || fail 'the log is kept as it is'

# The status is not asked before the wait which the publication asks for.
PUB_RETRY=9 run 503 200 || fail 'a Retry-After of the publication'
! grep -q '/api/builds/' "$LOG" || fail 'the status waits for the publication'
grep -qx 'sleep 9' "$LOG" || fail 'the Retry-After of the publication is obeyed'

# The Retry-After of the status counts whatever its code.
STATUS_RETRY=11 run 502 200 || fail 'a Retry-After of the status'
grep -qx 'sleep 11' "$LOG" || fail 'the Retry-After of the status is obeyed'

# A refused input leaves no log of an earlier use.
run 200
JITPACK_TIMEOUT=0 run 200 && fail 'a timeout of zero fails'
[[ ! -e jitpack-build.log ]] || fail 'a refused input leaves the old log behind'

# A wait which does not fit holds for the log, whatever the code.
STATUS_RETRY=3600 run 502 && fail 'a wait which does not fit fails'
! asked_for_log || fail 'the log is not asked for before the wait'
PUB_RETRY=3600 run 503 && fail 'a publication wait which does not fit fails'
! asked_for_log || fail 'the log is not asked for before the publication wait'
STATUS=Error STATUS_RETRY=3600 run 404 && fail 'a failed build with a wait fails'
! asked_for_log || fail 'the log is not asked for before the wait after a failed build'

# The files go to the folder of the action, and nothing else is removed.
mkdir jpout; : > keep.log; : > jpout/jitpack-build.log
JITPACK_OUT=jpout run 200 || fail 'a folder of its own'
[[ -f jpout/jitpack-build.log && -e keep.log ]] || fail 'the files are in the folder'
# A wait which comes with a successful publication holds for the log.
PUB_RETRY=9 run 200 || fail 'a publication with a Retry-After'
grep -qx 'sleep 9' "$LOG" || fail 'the wait is made before the log'
[[ "$(grep -n 'sleep 9' "$LOG" | cut -d: -f1)" -lt "$(grep -n "${log_request}" "$LOG" | cut -d: -f1)" ]] || fail 'the wait comes first'
PUB_RETRY=3600 run 200 || fail 'a wait which does not fit still succeeds'
! asked_for_log || fail 'the log is not asked for before a wait which does not fit'

echo 'jitpack tests passed'
