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
  *'--method PUT repos/test/repo/pulls/3/update-branch'*)
    case "$CASE" in
      fork-conflict) echo 'gh: Merge conflict between base and head (HTTP 422)' >&2; exit 1 ;;
      fork-refused) echo 'gh: Validation Failed (HTTP 422)' >&2; exit 1 ;;
      fork-raced) : > "$LOG.updated"; echo 'gh: expected head sha did not match (HTTP 422)' >&2; exit 1 ;;
    esac
    : > "$LOG.updated" ;;
  *'pulls/3 --jq .base.ref'*) if [[ "$CASE" == fork-retargeted ]]; then echo other; else echo main; fi ;;
  *'pulls/3 --jq .head.sha'*)
    if [[ ! -e "$LOG.updated" ]]; then echo "$HEAD_SHA"
    else
      case "$CASE" in
        fork) echo merged-sha ;;
        fork-raced|fork-pushed) echo current-sha ;;
        fork-pushed-behind) echo behind-sha ;;
        *) echo "$HEAD_SHA" ;;
      esac
    fi ;;
  *'commits/current-sha --jq'*|*'commits/behind-sha --jq'*) echo someone-elses-sha ;;
  *'...current-sha'*|*'...base-sha'*) echo 0 ;;
  *'commits/merged-sha --jq'*) echo "$HEAD_SHA base-sha" ;;
  *'pulls/3 '*) printf 'feature\tstranger\t%s\t%s\n' "$HEAD_SHA" "$([[ "$CASE" == fork-closed ]] && echo closed || echo fork)" ;;
  *'pulls/'*'--jq .head.sha'*) echo "$HEAD_SHA" ;;
  *'pulls/1 '*) printf 'feature\towner\t%s\tsame\n' "$HEAD_SHA" ;;
  *'pulls/2 '*) printf 'feature2\towner\t%s\tsame\n' "$HEAD_SHA" ;;
  *'pulls -f'*) if [[ "$CASE" == fork* ]]; then echo 3; else printf '1\n2\n'; fi ;;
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
printf '#!/usr/bin/env bash\n' > "$tmp/bin/sleep"
chmod +x "$tmp/bin/gh" "$tmp/bin/sleep"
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
git update-ref refs/pull/1/head "$HEAD_SHA"
git update-ref refs/pull/2/head "$HEAD_SHA"
git update-ref refs/pull/3/head "$HEAD_SHA"
git remote add origin .
run_case() {
  export CASE="$1"
  local expected="$2" status=0
  : > "$LOG"
  rm -f -- "$LOG.updated"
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
# A fork is updated through its pull request, never through the branches of the repository.
run_case fork 0
grep -q "pulls/3/update-branch -f expected_head_sha=$HEAD_SHA" "$LOG"
grep -q 'issues/3/comments -F body=' "$LOG"
grep -q 'Merged `main`' "$BODY"
if grep -q '/merges' "$LOG"; then echo 'Unexpected merge' >&2; exit 1; fi
unchanged() {
  if grep -qE 'update-branch|/merges|--method (POST|PATCH|DELETE|PUT)' "$LOG"; then echo 'Unexpected change' >&2; exit 1; fi
}
run_case fork-closed 0
unchanged
run_case fork-retargeted 0
unchanged
for raced in fork-raced fork-pushed; do
  run_case "$raced" 0
  if grep -q -- '--method POST' "$LOG"; then echo 'Unexpected merge report' >&2; exit 1; fi
  grep -q -- '--method DELETE' "$LOG"
done
run_case fork-pushed-behind 1
run_case fork-conflict 0
grep -q -- 'gh pr checkout 3' "$BODY"
run_case fork-refused 1
run_case fork-stuck 1
echo "All regression tests passed."
