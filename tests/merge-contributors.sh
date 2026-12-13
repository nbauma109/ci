#!/usr/bin/env bash
# Exercise the merge of the pull requests of contributors with a mock GitHub CLI.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/merge-contributors-tests.XXXXXX")"
trap 'rm -rf -- "${tmp}"' EXIT
export GH_TOKEN=mock WORKFLOWS_TOKEN='' OWNER=owner REPOSITORY=owner/repo DEFAULT_BRANCH=main PULL_REQUEST=1
export REVIEWER=codex RECEIPT_MARKER=receipt CLEAN_TEXT=clean APPROVERS=approver IGNORE_CHECK=relay
export REQUIRED_CHECK='Request Codex review' HOLD_LABEL=hold MERGE_METHOD=squash START_WORKFLOWS=''
export DELETE_BRANCH=true DRY_RUN=false ATTEMPTS=1 CONTRIBUTORS=true
export CONTRIBUTOR_CHECKS=$'First gate\nSecond gate\n'
export CONTRIBUTOR_TITLE='^(feat|fix)(\([^)]*\))?!?: .'
export LOG="$tmp/log" DATA="$tmp" GITHUB_OUTPUT="$tmp/output"
sha=0123456789012345678901234567890123456789
mkdir "$tmp/bin"
cat > "$tmp/bin/gh" <<'MOCK'
#!/usr/bin/env bash
set -eu
echo "$*" | tr '\n' ' ' >> "$LOG"; echo >> "$LOG"
filter='' previous=''
for arg in "$@"; do [[ "$previous" != --jq ]] || filter="$arg"; previous="$arg"; done
emit() { if [[ -n "$filter" ]]; then jq -rc "$filter" "$1"; else cat "$1"; fi; }
case "$*" in
  'pr merge'*) while [[ $# -gt 1 && "$1" != --body ]]; do shift; done; printf '%s\n' "${2-}" > "$DATA/body" ;;
  *'--method POST repos/owner/repo/issues/1/comments '*) [[ -z "${COMMENT_FAILS-}" ]] ;;
  *reactions*|*addReaction*|*'--method DELETE'*) : ;;
  *graphql*) : ;;
  *'/issues/1/comments?'*) emit "$DATA/comments" ;;
  *'/pulls/1/reviews?'*) emit "$DATA/reviews" ;;
  *'/check-runs?'*) emit "$DATA/checks" ;;
  *'/status?'*) : ;;
  *'/pulls/1/files?'*) emit "$DATA/files" ;;
  *'/pulls/1/commits?'*) emit "$DATA/commits" ;;
  *'users/friend'*) echo 'A <Friend>' ;;
  *'repos/owner/repo/pulls/1') emit "$DATA/pull" ;;
  *) echo "Unexpected invocation: $*" >&2; exit 1 ;;
esac
MOCK
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"

# A pull request which is merged, then changed by the given jq program in each case.
reset() {
  jq -n --arg sha "$sha" '{state:"open",draft:false,user:{login:"friend",id:42},labels:[],title:"fix: a thing",
      author_association:"CONTRIBUTOR",changed_files:1,base:{ref:"main"},
      head:{sha:$sha,ref:"feature",repo:{full_name:"friend/repo"}}}' > "$tmp/pull"
  jq -n --arg sha "$sha" '[{id:1,user:{login:"codex"},body:"receipt clean **Reviewed commit:** `\($sha[0:10])`"}]' \
      > "$tmp/comments"
  echo '[]' > "$tmp/reviews"
  echo '[{"filename":"src/A.java"}]' > "$tmp/files"
  jq -n 'def run(name; result): {name: name, status: "completed", conclusion: result, app: {slug: "github-actions"}};
      {check_runs: [run("First gate"; "success"), run("Second gate"; "success"),
          run("Request Codex review"; "skipped")]}' > "$tmp/checks"
  jq -n '[{parents: [1], commit: {message: "fix: one\n\nWhy one.\n\nCo-Authored-By: Helper <h@example.org>"}},
      {parents: [1, 2], commit: {message: "Merge main"}},
      {parents: [1], commit: {message: "test: two\n\nco-authored-by: helper <h@example.org>"}}]' > "$tmp/commits"
  : > "$LOG"
}
change() {
  local file="$1" program="$2"
  jq "$program" "$tmp/$file" > "$tmp/changed" && mv "$tmp/changed" "$tmp/$file"
}
fail() {
  local message="$1"
  echo "FAILED: $message" >&2
  cat "$LOG" >&2
  exit 1
}
merge() { bash "$root/merge/merge.sh" > "$tmp/out"; }
merged() { grep -q '^pr merge' "$LOG"; }
left() {
  local what="$1" file="$2" program="$3"
  reset
  change "$file" "$program"
  merge
  ! merged || fail "$what"
}

reset; merge
merged || fail 'a ready pull request of a contributor is merged'
thanked() { grep -q 'issues/1/comments .*body=PR merged! Thanks! 🎉' "$LOG"; }
thanked || fail 'a merged pull request is thanked'
! grep -q -- '--method DELETE' "$LOG" || fail 'the branch of a fork is not deleted'
expected='* fix: one

Why one.

* test: two

Contributed by A  Friend (friend).

---------

Co-authored-by: A  Friend <42+friend@users.noreply.github.com>
Co-Authored-By: Helper <h@example.org>'
[[ "$(cat "$tmp/body")" == "$expected" ]] || fail "the author is credited: $(cat "$tmp/body")"

reset; CONTRIBUTORS=false merge
! merged || fail 'contributors are not merged unless asked'
! thanked || fail 'a pull request which is left is not thanked'

reset; DRY_RUN=true merge
! thanked || fail 'a dry run posts no comment'

reset; COMMENT_FAILS=1 merge || fail 'a comment which cannot be posted does not fail the merge'
grep -q '::warning::Could not comment' "$tmp/out" || fail 'a comment which cannot be posted is told'

left 'a first contribution is left' pull '.author_association = "FIRST_TIME_CONTRIBUTOR"'
left 'a branch of this repository by another account is left' pull '.head.repo.full_name = "owner/repo"'
left 'another base is left' pull '.base.ref = "other"'
left 'a held pull request is left' pull '.labels = [{name:"hold"}]'
left 'a title without a type is left' pull '.title = "A thing"'
left 'too many files are left' pull '.changed_files = 3001'
left 'a change of .github is left' files '. += [{filename:".github/workflows/x.yml"}]'
left 'a rename out of .github is left' files '. += [{filename:"x",previous_filename:".github/x"}]'
left 'a missing gate is left' checks '.check_runs |= map(select(.name != "Second gate"))'
left 'a skipped gate is left' checks '.check_runs[0].conclusion = "skipped"'
left 'a gate of another app is left' checks '.check_runs[0].app.slug = "other"'
left 'a failed check is left' checks '.check_runs += [{name:"build",status:"completed",conclusion:"failure",app:{slug:"github-actions"}}]'
left 'no verdict is left' comments '[]'

reset
echo '[]' > "$tmp/comments"
jq -n --arg sha "$sha" '[{user:{login:"approver"},state:"APPROVED",commit_id:$sha,body:"",node_id:"n"}]' > "$tmp/reviews"
merge
! merged || fail 'the approval of another reviewer does not merge a contributor'

echo 'All the tests of the merge of contributors passed.'
