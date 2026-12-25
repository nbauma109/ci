#!/usr/bin/env bash
# Exercise the search for the pull request of a fork with a mock GitHub CLI.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/fork-pull-request-tests.XXXXXX")"
trap 'rm -rf -- "${tmp}"' EXIT
export GH_TOKEN=mock REPOSITORY=owner/repo DEFAULT_BRANCH=main HEAD_BRANCH=feature
export DATA="$tmp" GITHUB_OUTPUT="$tmp/output"
export SHA=0123456789012345678901234567890123456789
mkdir "$tmp/bin"
cat > "$tmp/bin/gh" <<'MOCK'
#!/usr/bin/env bash
set -eu
filter='' previous=''
for arg in "$@"; do [[ "$previous" != --jq ]] || filter="$arg"; previous="$arg"; done
emit() { if [[ -n "$filter" ]]; then jq -r "$filter" "$1"; else cat "$1"; fi; }
case "$*" in
  *'repos/owner/repo/pulls -f state=open -f head=fork:feature -f base=main'*) emit "$DATA/pulls" ;;
  *'/pulls/7/files?'*) emit "$DATA/files" ;;
  *'repos/owner/repo/pulls/7 '*) emit "$DATA/pull" ;;
  *) echo "Unexpected invocation: $*" >&2; exit 1 ;;
esac
MOCK
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"

fail() { echo "FAILED: $1" >&2; exit 1; }
given() { # draft, head of the list, head afterwards, changed files, file [previous name]
  local draft="$1" listed="$2" head="$3" count="$4" file="$5" previous="${6:-}"
  jq -n --argjson d "${draft}" --arg s "${listed}" \
      '[{number:7,draft:$d,head:{sha:$s,repo:{full_name:"fork/repo"}}}]' > "$tmp/pulls"
  jq -n --arg s "${head}" --argjson c "${count}" '{changed_files:$c,head:{sha:$s}}' > "$tmp/pull"
  jq -n --arg f "${file}" --arg p "${previous}" \
      '[{filename:$f} + (if $p == "" then {} else {previous_filename:$p} end)]' > "$tmp/files"
}
find_it() { # [repository of the head]
  local repository="${1:-fork/repo}"
  : > "$GITHUB_OUTPUT"
  HEAD_REPOSITORY="${repository}" bash "$root/fork-pull-request/fork-pull-request.sh" > /dev/null
}
none() { # why, [repository of the head]
  local why="$1" repository="${2:-}"
  find_it "${repository}"
  [[ ! -s "$GITHUB_OUTPUT" ]] || fail "${why}"
}
other=9999999999999999999999999999999999999999

given false "$SHA" "$SHA" 1 src/A.java
find_it
[[ "$(cat "$GITHUB_OUTPUT")" == "pull-request=7
sha=$SHA" ]] || fail 'a green pull request of a fork is found'
none 'a branch of the repository is not one of a fork' owner/repo
given true "$SHA" "$SHA" 1 src/A.java;          none 'a draft is left'
given false "$other" "$other" 1 src/A.java;     none 'an older commit is left'
given false "$SHA" "$other" 1 src/A.java;       none 'a head which moved meanwhile is left'
given false "$SHA" "$SHA" 3001 src/A.java;      none 'too many files are left'
given false "$SHA" "$SHA" 1 .github/workflows/pull-request.yml; none 'a change of workflow is left'
given false "$SHA" "$SHA" 1 old.yml .github/workflows/old.yml;  none 'a workflow moved away is left'
echo 'fork-pull-request: all tests passed'
