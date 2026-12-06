#!/usr/bin/env bash
# Exercise the real script against local Git history and a mock GitHub CLI.
set -euo pipefail
script="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/update-pull-requests/update-pull-requests.sh"
tmp="$(mktemp -d "${TMPDIR:-.}/update-pr-tests.XXXXXX")"
tmp="$(cd "$tmp" && pwd)"
trap 'rm -rf -- "${tmp}"' EXIT
export GH_TOKEN=mock REPOSITORY=test/repo DEFAULT_BRANCH=main SERVER=https://github.com ONLY='' RUNNER_TEMP="$tmp"
export LOG="$tmp/log" BODY="$tmp/body"
mkdir "$tmp/bin"
cat > "$tmp/bin/gh" <<'MOCK'
#!/usr/bin/env bash
set -eu
echo "$*" >> "$LOG"
case "$*" in
  *'api user'*) echo owner ;;
  *'pulls/'*'--jq .head.sha'*) echo "$HEAD_SHA" ;;
  *'pulls/1'*) printf 'feature\towner\t%s\n' "$HEAD_SHA" ;;
  *'pulls/2'*) printf 'feature2\towner\t%s\n' "$HEAD_SHA" ;;
  *'pulls -f'*) printf '1\tfeature\towner\t%s\n2\tfeature2\towner\t%s\n' "$HEAD_SHA" "$HEAD_SHA" ;;
  *'/compare/'*) echo 1 ;;
  *'/check-runs?'*) [[ "$CASE" != checks-error ]] || exit 1; [[ "$CASE" != passed ]] || printf 'build\tcompleted\tsuccess\n' ;;
  *'/status?'*) : ;;
  *'/merges'*) if [[ "$CASE" == conflict ]]; then echo 'HTTP 409' >&2; exit 1; fi; printf '{"sha":"%s"}\n' "$HEAD_SHA" ;;
  *'/comments?per_page='*) printf '99\t<!-- update-pull-requests:conflicts old -->\n' ;;
  *'--method DELETE'*) : ;;
  *'--method POST'*'/comments'*|*'--method PATCH'*'/comments/'*)
    [[ "$CASE" != post-error ]] || exit 1
    for arg in "$@"; do
      if [[ "$arg" == body=@* ]]; then cp "${arg#body=@}" "$BODY"; fi
    done ;;
  *) echo "Unexpected invocation: $*" >&2; exit 1 ;;
esac
MOCK
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"
git init -q -b main "$tmp/repo"
cd "$tmp/repo"
git config user.name Test
git config user.email test@example.com
file='café|file.txt'
echo original > "$file"
git add .
git commit -qm initial
git switch -qc feature
echo head > "$file"
git commit -qam head
export HEAD_SHA="$(git rev-parse HEAD)"
git switch -q main
echo base > "$file"
git commit -qam base
git remote add origin .
run_case() {
  export CASE="$1"
  local expected="$2" status=0
  : > "$LOG"
  bash "$script" || status=$?
  [[ "$status" == "$expected" ]]
}
run_case checks-error 1
if grep -q '/merges' "$LOG"; then echo 'Unexpected merge' >&2; exit 1; fi
run_case passed 0
if grep -q '/merges' "$LOG"; then echo 'Unexpected merge' >&2; exit 1; fi
run_case post-error 1
if grep -q -- '--method DELETE' "$LOG"; then echo 'Unexpected deletion' >&2; exit 1; fi
run_case conflict 0
grep -q '1 file(s)' "$BODY"
grep -q 'caf%C3%A9%7Cfile.txt' "$BODY"
grep -q 'café&#124;file.txt' "$BODY"
grep -q -- 'git switch -- feature' "$BODY"
echo "All regression tests passed."
