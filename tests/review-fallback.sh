#!/usr/bin/env bash
# Exercise the fallback and the approvals of the merge with a mock GitHub CLI.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/review-fallback-tests.XXXXXX")"
trap 'rm -rf -- "${tmp}"' EXIT
export GH_TOKEN=mock REQUEST_TOKEN=mock OWNER=owner REPOSITORY=owner/repo PULL_REQUEST=1 DRY_RUN=false
export LOG="$tmp/log" DATA="$tmp"
export SHA=0123456789012345678901234567890123456789
mkdir "$tmp/bin"
cat > "$tmp/bin/gh" <<'MOCK'
#!/usr/bin/env bash
set -eu
echo "$*" | tr '\n' ' ' >> "$LOG"; echo >> "$LOG"
filter='' previous=''
for arg in "$@"; do [[ "$previous" != --jq ]] || filter="$arg"; previous="$arg"; done
emit() { if [[ -n "$filter" ]]; then jq -rc "$filter" "$1"; else cat "$1"; fi; }
case "$*" in
  *viewerHasReacted*) for arg in "$@"; do case "$arg" in subject=*) ! grep -qxF "${arg#subject=}" "$DATA/acked" 2>/dev/null || echo THUMBS_UP ;; esac; done ;;
  *addReaction*|*'comments --silent'*|'pr merge'*) : ;;
  *'graphql'*) : ;;
  *'/issues/1/comments?'*) emit "$DATA/comments" ;;
  *'/pulls/1/reviews?'*) emit "$DATA/reviews" ;;
  *'/check-runs?'*) emit "$DATA/checks" ;;
  *'/status?'*) emit "$DATA/status" ;;
  *'/status'*) emit "$DATA/status" ;;
  *'/pulls/1/files?'*) : ;;
  *'repos/owner/repo/pulls/1') emit "$DATA/pull" ;;
  *) echo "Unexpected invocation: $*" >&2; exit 1 ;;
esac
MOCK
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"

cat > "$tmp/pull" <<EOF
{"state":"open","draft":false,"user":{"login":"owner"},"labels":[],"base":{"ref":"main"},
 "head":{"sha":"$SHA","ref":"feature","repo":{"full_name":"owner/repo"}}}
EOF
comment() { # login body minute
  jq -nc --arg l "$1" --arg b "$2" --arg t "2026-01-01T00:0$3:00Z" \
      '{user:{login:$l},body:$b,created_at:$t,submitted_at:$t,node_id:("node-" + $t)}'
}
review() { # login state commit
  jq -nc --arg l "$1" --arg s "$2" --arg c "$3" \
      '{user:{login:$l},state:$s,commit_id:$c,body:"",submitted_at:"2026-01-01T00:05:00Z",node_id:"approval"}'
}
given() { # comments, reviews
  jq -sc . <<< "$1" > "$tmp/comments"
  jq -sc . <<< "$2" > "$tmp/reviews"
  : > "$LOG"
}
fail() { echo "FAILED: $1" >&2; cat "$LOG" >&2; exit 1; }
asked() { grep -qF -- "body=$1" "$LOG"; }
limit='You have reached your Codex usage limits for code reviews.'
codex='chatgpt-codex-connector[bot]'
ask_devin='/devin review'
devin='devin-ai-integration[bot]'
ask_sourcery='@sourcery-ai review'
echo '{"statuses":[]}' > "$tmp/status"
fallback() { bash "$root/review-fallback/review-fallback.sh" > /dev/null; }

codex_limit="$(comment owner "@codex review this commit $SHA" 1; comment "$codex" "$limit" 2)"
ask_rabbit='@coderabbitai review'
no_request() {
  ! grep -q 'comments --silent' "$LOG" || fail "$1"
}
only_request() {
  asked "$1" || fail "expected $1"
  [[ "$(grep -c 'comments --silent' "$LOG")" == 1 ]] || fail 'exactly one request'
  grep -q "review-fallback $SHA" "$LOG" || fail 'request records its head'
  grep -q 'THUMBS_UP' "$LOG" || fail 'the limit gets a thumbs up'
}

unset FALLBACK_REVIEWER
given "$codex_limit" ''
fallback
only_request "$ask_devin"

for choice in devin sourcery coderabbit; do
  case "$choice" in
    devin) expected="$ask_devin" ;;
    sourcery) expected="$ask_sourcery" ;;
    coderabbit) expected="$ask_rabbit" ;;
  esac
  given "$codex_limit" ''
  FALLBACK_REVIEWER="$choice" fallback
  only_request "$expected"
done

# Stub the random selection, validating its complete pool, to cover every possible outcome.
cat > "$tmp/bin/shuf" <<'MOCK'
#!/usr/bin/env bash
[[ "$*" == '-n 1 -e devin sourcery coderabbit' ]] || exit 1
echo shuf >> "$LOG"
echo "$RANDOM_PICK"
MOCK
chmod +x "$tmp/bin/shuf"
for choice in devin sourcery coderabbit; do
  case "$choice" in
    devin) expected="$ask_devin" ;;
    sourcery) expected="$ask_sourcery" ;;
    coderabbit) expected="$ask_rabbit" ;;
  esac
  given "$codex_limit" ''
  RANDOM_PICK="$choice" FALLBACK_REVIEWER=random fallback
  only_request "$expected"
  grep -qx shuf "$LOG" || fail 'random selects from the pool'

  # A previous fallback request is terminal under all settings, regardless of its response.
  for setting in devin sourcery coderabbit random; do
    given "$(printf '%s\n' "$codex_limit"; comment owner "$expected $SHA" 3
             comment "$devin" 'Devin Review: Rate limit exceeded' 4
             comment 'sourcery-ai[bot]' 'Sorry, review limit reached' 4
             comment 'coderabbitai[bot]' 'Rate Limit Exceeded' 4)" ''
    RANDOM_PICK="$choice" FALLBACK_REVIEWER="$setting" fallback
    no_request 'already requested: never advance or reselect'
    ! grep -qx shuf "$LOG" || fail 'random is not rolled again'
  done
done

given "$codex_limit" ''
if FALLBACK_REVIEWER=wrong fallback 2>/dev/null; then fail 'invalid choice accepted'; fi
[[ ! -s "$LOG" ]] || fail 'invalid choice must not contact GitHub'

given "$codex_limit" ''
DRY_RUN=true FALLBACK_REVIEWER=sourcery fallback
no_request 'dry run never posts'
! grep -q 'addReaction' "$LOG" || fail 'dry run never reacts'

given "$codex_limit" ''
echo 'node-2026-01-01T00:02:00Z' > "$tmp/acked"
fallback
no_request 'an acknowledged limit is ignored'
! grep -q 'addReaction' "$LOG" || fail 'it is not acknowledged again'
: > "$tmp/acked"

# A Codex verdict of the same head stops fallback regardless of earlier refusals.
receipt="<!-- codex-review-receipt:v1 -->
Codex Review: Didn't find any major issues.
**Reviewed commit:** \`${SHA:0:10}\`"
given "$(printf '%s\n' "$codex_limit"; comment "$codex" "$receipt" 4)" ''
fallback
no_request 'reviewed head asks nobody'

given "$(printf '%s\n' "$codex_limit"; comment "$codex" "${receipt/${SHA:0:10}/ffffffffff}" 3)" ''
fallback
only_request "$ask_devin"

given "$codex_limit" "$(review 'coderabbitai[bot]' APPROVED "$SHA")"
fallback
no_request 'approved head asks nobody'

given "$(comment "$codex" "$limit" 1; comment owner "@codex review this commit $SHA" 2)" ''
fallback
no_request 'stale limit ignored'

given "$(comment owner "@codex review this commit $SHA" 1; comment someone "$limit" 2)" ''
fallback
no_request 'untrusted limit ignored'

given "$(comment "$codex" "$limit" 2)" ''
fallback
no_request 'no Codex request for head'

given "$(printf '%s\n' "$codex_limit"; comment owner "$ask_devin ffff" 3)" ''
fallback
only_request "$ask_devin"

devin_review() {
  review "$devin" COMMENTED "${2:-$SHA}" | jq -c --arg b "$1" '.body = $b'
}
devin_clean=$'## ✅ Devin Review: No Issues Found\n\nDevin Review analyzed this PR and found no bugs or issues to report.'
devin_findings='**Devin Review** found 2 potential issues.'
devin_new_findings=$'> [!NOTE]\n> **Newer findings are available below.**\n\n**Devin Review** found 1 new potential issue.'
for summary in "$devin_clean" "$devin_findings" "$devin_new_findings"; do
  given "$codex_limit" "$(devin_review "$summary")"
  fallback
  no_request 'completed review stops fallback even with earlier Codex refusal'
done
given "$codex_limit" "$(devin_review "$devin_clean" ffff)"
fallback
only_request "$ask_devin"

export DEFAULT_BRANCH=main REVIEWER="$codex" RECEIPT_MARKER=receipt CLEAN_TEXT=clean \
    APPROVERS='devin-ai-integration[bot] sourcery-ai[bot] coderabbitai[bot]' IGNORE_CHECK='Relay the review' REQUIRED_CHECK=flow \
    HOLD_LABEL=hold MERGE_METHOD=squash START_WORKFLOWS='' DELETE_BRANCH=false WORKFLOWS_TOKEN='' \
    GITHUB_OUTPUT="$tmp/output" ATTEMPTS=2 DELAY=0 AUTO_MERGE=true
echo '{"check_runs":[{"name":"flow","status":"completed","conclusion":"success","app":{"slug":"actions"}},
  {"name":"Relay the review","status":"in_progress","conclusion":null,"app":{"slug":"actions"}}]}' > "$tmp/checks"
merged() { bash "$root/merge/merge.sh" > /dev/null; grep -q '^pr merge' "$LOG"; }

# A status success alone reports completion, not the absence of findings.
given '' ''
jq -nc '{statuses:[{context:"Devin Review",state:"success"}]}' > "$tmp/status"
! merged || fail 'Devin successful status alone does not merge'
given '' "$(devin_review "$devin_clean")"
jq -nc '{statuses:[{context:"Devin Review",state:"failure"}]}' > "$tmp/status"
! merged || fail 'failed Devin status still blocks a clean verdict'
echo '{"statuses":[]}' > "$tmp/status"

given '' "$(devin_review "$devin_clean")"
merged || fail 'Devin clean review of the head merges'
given '' "$(devin_review "$devin_clean" ffff)"
! merged || fail 'stale Devin clean review does not merge'
given '' "$(devin_review "$devin_clean"; devin_review "$devin_findings")"
! merged || fail 'later Devin findings cancel the clean review'
given '' "$(devin_review "$devin_clean"; devin_review "$devin_new_findings")"
! merged || fail 'later incremental Devin findings cancel the clean review'
given '' "$(devin_review "$devin_findings")"
! merged || fail 'Devin findings do not merge'
given '' "$(review someone COMMENTED "$SHA" | jq -c --arg b "$devin_clean" '.body = $b')"
! merged || fail 'untrusted clean review does not merge'

given '' "$(review 'sourcery-ai[bot]' APPROVED "$SHA")"   # no text at all: the state is the approval
merged || fail 'an approval of the head merges'
grep -q HOORAY "$LOG" || fail 'the approval gets a hooray'

given '' "$(review 'coderabbitai[bot]' APPROVED ffff)"
! merged || fail 'an approval of an older head does not merge'

given '' "$(review 'coderabbitai[bot]' APPROVED "$SHA"; review 'coderabbitai[bot]' CHANGES_REQUESTED "$SHA")"
! merged || fail 'a later request for changes cancels an approval'

praise() { # summary, state
  review 'sourcery-ai[bot]' "${2:-COMMENTED}" "$SHA" | jq -c --arg b "$1" '.body = $b'
}
great="Hey - I've reviewed your changes and they look great!"
footer=$'\n\n***\n\n<details>\n<summary>Share</summary>\n</details>\n<!-- Sourcery assessment -->'

given '' "$(praise "$great$footer")"
merged || fail 'praise without a verdict counts as approval'

given '' "$(praise "$great"$'\n\n### Sourcery assessment\n\n**Needs a human reviewer.**')"
! merged || fail 'praise with an approval held back does not merge'

given '' "$(praise "$great"; praise "Hey - I've found 2 issues")"
! merged || fail 'later findings cancel the praise'

given '' "$(praise "$great"; praise '')"
merged || fail 'a later reply does not cancel the praise'

given '' "$(review someone APPROVED "$SHA")"
! merged || fail 'only the reviewers approve'

echo '{"check_runs":[{"name":"flow","status":"completed","conclusion":"success","app":{"slug":"actions"}},
  {"name":"build","status":"completed","conclusion":"failure","app":{"slug":"actions"}}]}' > "$tmp/checks"
given '' "$(review 'sourcery-ai[bot]' APPROVED "$SHA")"
! merged || fail 'a failed check keeps it unmerged'
echo 'All tests passed.'
