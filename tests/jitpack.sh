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
    [[ "$code" != 429 ]] || printf 'Retry-After: 2\r\n' > "$headers"
    printf '%s' "$code" ;;
  */api/builds/*) printf '{"status" : "%s"}' "$STATUS" > "$out"; printf 200 ;;
  */build.log) echo 'the log' ;;
esac
MOCK
chmod +x "$tmp/bin/curl"
export PATH="$tmp/bin:$PATH" LOG="$tmp/requests" CODES="$tmp/codes" STATUS=Queued
export REPOSITORY=owner/repo VERSION=abc123 DELAY=0 MAX_DELAY=0 TIMEOUT=60
cd "$tmp"
fail() { echo "FAILED: $1" >&2; cat "$tmp/out" "$LOG" >&2; exit 1; }
run() { # codes of the publication
  printf '%s\n' "$@" > "$CODES"; : > "$LOG"
  bash "$root/jitpack/jitpack.sh" > "$tmp/out" 2>&1
}

run 502 200 || fail 'a build still going on is waited for'
grep -q '^https://jitpack.io/com/github/owner/repo/abc123/repo-abc123.pom$' "$LOG" || fail 'single module'
[[ "$(cat jitpack-build.log)" == 'the log' ]] || fail 'the log is kept'

run 429 200 || fail '429 is waited out'
grep -q 'Next look in 2s' "$tmp/out" || fail 'Retry-After is obeyed'
! grep -q '/api/builds/' "$LOG" || fail 'nothing else is asked after a 429'

MODULE=part run 200 || fail 'module'
grep -q '/owner/repo/part/abc123/part-abc123.pom$' "$LOG" || fail 'module address'

STATUS=Error run 404 && fail 'a failed build fails'
grep -q 'build failed' "$tmp/out" || fail 'a failed build is reported'

TIMEOUT=0 run 502 && fail 'the deadline fails'
grep -q 'in time' "$tmp/out" || fail 'the deadline is reported'
echo 'jitpack tests passed'
