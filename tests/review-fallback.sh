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
  *reviewThreads*) [[ ! -f "$DATA/unresolved" ]] || cat "$DATA/unresolved" ;;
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
review() { # login state commit [body]
  local login="$1" state="$2" commit="$3" body="${4:-}"
  jq -nc --arg l "$login" --arg s "$state" --arg c "$commit" --arg b "$body" \
      '{user:{login:$l},state:$s,commit_id:$c,body:$b,submitted_at:"2026-01-01T00:05:00Z",node_id:"approval"}'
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
readonly sourcery='sourcery-ai[bot]'
readonly coderabbit='coderabbitai[bot]'
echo '{"statuses":[]}' > "$tmp/status"
echo '{"check_runs":[]}' > "$tmp/checks"
fallback() { bash "$root/review-fallback/review-fallback.sh" > /dev/null; }

codex_limit="$(comment owner "@codex review this commit $SHA" 1; comment "$codex" "$limit" 2)"
ask_rabbit='@coderabbitai review'
ask_cubic='@cubic-dev-ai review this PR'
cubic='cubic-dev-ai[bot]'
ask_kai='@kaicontext review'
ask_qodo='/qodo-review'
ask_greptile='@greptileai'
kai='kaicontext[bot]'
qodo='qodo-free-for-open-source-projects[bot]'
greptile='greptile-apps[bot]'
no_request() {
  local reason="$1"
  ! grep -q 'comments --silent' "$LOG" || fail "$reason"
}
only_request() {
  local expected="$1"
  asked "$expected" || fail "expected $expected"
  [[ "$(grep -c 'comments --silent' "$LOG")" == 1 ]] || fail 'exactly one request'
  grep -q "review-fallback $SHA" "$LOG" || fail 'request records its head'
  [[ "$(grep -c 'addReaction.*THUMBS_UP' "$LOG")" == 1 ]] || fail 'the limit gets one thumbs up mutation'
}

expected_command() {
  local choice="$1"
  case "$choice" in
    devin) echo "$ask_devin" ;;
    sourcery) echo "$ask_sourcery" ;;
    coderabbit) echo "$ask_rabbit" ;;
    cubic) echo "$ask_cubic" ;;
    kai) echo "$ask_kai" ;;
    qodo) echo "$ask_qodo" ;;
    greptile) echo "$ask_greptile" ;;
    *) fail "unexpected test reviewer: $choice" ;;
  esac
}

unset FALLBACK_REVIEWER
given "$codex_limit" ''
fallback
only_request "$ask_devin"

for choice in devin sourcery coderabbit cubic kai qodo greptile; do
  expected="$(expected_command "$choice")"
  given "$codex_limit" ''
  FALLBACK_REVIEWER="$choice" fallback
  only_request "$expected"
done

# Stub the random selection, validating its complete pool, to cover every possible outcome.
cat > "$tmp/bin/shuf" <<'MOCK'
#!/usr/bin/env bash
[[ "$*" == "-n 1 -e ${POOL:-devin sourcery coderabbit cubic kai qodo greptile}" ]] || exit 1
echo shuf >> "$LOG"
echo "$RANDOM_PICK"
MOCK
chmod +x "$tmp/bin/shuf"
for choice in devin sourcery coderabbit cubic kai qodo greptile; do
  expected="$(expected_command "$choice")"
  given "$codex_limit" ''
  RANDOM_PICK="$choice" FALLBACK_REVIEWER=random fallback
  only_request "$expected"
  grep -qx shuf "$LOG" || fail 'random selects from the pool'

  # A previous request is terminal under all settings while its reviewer has not refused.
  for setting in devin sourcery coderabbit cubic kai qodo greptile random; do
    given "$(printf '%s\n' "$codex_limit"; comment owner "$expected $SHA" 3
             comment "$devin" 'Devin Review: Rate limit exceeded' 4
             comment "$cubic" 'Review limit reached' 4)" ''
    RANDOM_PICK="$choice" FALLBACK_REVIEWER="$setting" fallback
    no_request 'already requested: never advance or reselect'
    ! grep -qx shuf "$LOG" || fail 'random is not rolled again'
  done
done

# Random draws again, among those not asked yet, when the last reviewer asked refuses.
sorry="Sorry @owner, Sourcery didn't review this pull request. You've used all your free lines."
too_large='**Sorry @owner, this pull request is too large to review**'
rabbit_limit=$'<!-- summary -->\n> [!WARNING]\n> ## Review limit reached\n> Next included review available in 28 minutes.'
kai_queued=$'<!-- kai-finding -->\n### Kai review\n> [!NOTE]\n> **Kai will review this change in about 5 hours.**'
refusal_of() { # reviewer asked, login which answers, answer
  given "$(printf '%s\n' "$codex_limit"; comment owner "$(expected_command "$1") $SHA" 3; comment "$2" "$3" 4)" ''
}
for case in "sourcery|$sourcery|$sorry" "sourcery|$sourcery|$too_large" "coderabbit|$coderabbit|$rabbit_limit" \
    "kai|kaicontext[bot]|$kai_queued"; do
  asked_one="${case%%|*}" rest="${case#*|}"
  pool='devin sourcery coderabbit cubic kai qodo greptile'
  pool="${pool/$asked_one /}"
  refusal_of "$asked_one" "${rest%%|*}" "${rest#*|}"
  POOL="$pool" RANDOM_PICK=qodo FALLBACK_REVIEWER=random fallback
  only_request "$ask_qodo"
  refusal_of "$asked_one" "${rest%%|*}" "${rest#*|}"
  FALLBACK_REVIEWER="$asked_one" fallback
  no_request 'a configured reviewer has no second fallback'
done

# The refusal of an earlier reviewer is dealt with once another has been asked.
given "$(printf '%s\n' "$codex_limit"; comment owner "$ask_sourcery $SHA" 3; comment "$sourcery" "$sorry" 4
         comment owner "$ask_qodo $SHA" 5)" ''
FALLBACK_REVIEWER=random fallback
no_request 'only the last reviewer asked hands over'

# A second refusal in a row draws among what is left.
given "$(printf '%s\n' "$codex_limit"; comment owner "$ask_sourcery $SHA" 3; comment "$sourcery" "$sorry" 4
         comment owner "$ask_rabbit $SHA" 5; comment "$coderabbit" "$rabbit_limit" 6)" ''
POOL='devin cubic kai qodo greptile' RANDOM_PICK=cubic FALLBACK_REVIEWER=random fallback
only_request "$ask_cubic"

# CodeRabbit writes its limit in a comment which it may have posted long before.
given "$(printf '%s\n' "$codex_limit"; comment "$coderabbit" "$rabbit_limit" 0 | jq -c '.updated_at = "2026-01-01T00:04:00Z"'
         comment owner "$ask_rabbit $SHA" 3)" ''
POOL='devin sourcery cubic kai qodo greptile' RANDOM_PICK=devin FALLBACK_REVIEWER=random fallback
only_request "$ask_devin"
given "$(printf '%s\n' "$codex_limit"; comment "$coderabbit" "$rabbit_limit" 0; comment owner "$ask_rabbit $SHA" 3)" ''
FALLBACK_REVIEWER=random fallback
no_request 'a limit from before the request is ignored'

# Quoting a limit is not reaching it.
refusal_of coderabbit "$coderabbit" 'The walkthrough mentions "Review limit reached".'
FALLBACK_REVIEWER=random fallback
no_request 'a quoted limit is no refusal'

# Sourcery refuses in a review too, and a limit may only show in a check.
given "$(printf '%s\n' "$codex_limit"; comment owner "$ask_sourcery $SHA" 3)" "$(review "$sourcery" COMMENTED "$SHA" "$too_large")"
POOL='devin coderabbit cubic kai qodo greptile' RANDOM_PICK=kai FALLBACK_REVIEWER=random fallback
only_request "$ask_kai"
jq -nc '{check_runs:[{name:"CodeRabbit",status:"completed",completed_at:"2026-01-01T00:04:00Z",id:1,
    output:{title:"Review rate limited",summary:""}}]}' > "$tmp/checks"
given "$(printf '%s\n' "$codex_limit"; comment owner "$ask_rabbit $SHA" 3)" ''
POOL='devin sourcery cubic kai qodo greptile' RANDOM_PICK=devin FALLBACK_REVIEWER=random fallback
asked "$ask_devin" || fail 'a limited check hands over'
echo '{"check_runs":[]}' > "$tmp/checks"

# Nothing is left once all seven have been asked.
given "$(printf '%s\n' "$codex_limit"
         for choice in devin coderabbit cubic kai qodo greptile; do comment owner "$(expected_command "$choice") $SHA" 3; done
         comment owner "$ask_sourcery $SHA" 4; comment "$sourcery" "$sorry" 5)" ''
FALLBACK_REVIEWER=random fallback
no_request 'every reviewer was asked'

given "$codex_limit" ''
if FALLBACK_REVIEWER=wrong fallback 2>/dev/null; then fail 'invalid choice accepted'; fi
[[ ! -s "$LOG" ]] || fail 'invalid choice must not contact GitHub'

# Even a broken random selector must not post or acknowledge a review.
given "$codex_limit" ''
if RANDOM_PICK=wrong FALLBACK_REVIEWER=random fallback 2>/dev/null; then fail 'invalid random selection accepted'; fi
no_request 'invalid random selection never posts'
! grep -q 'addReaction' "$LOG" || fail 'invalid random selection never reacts'

given "$codex_limit" ''
DRY_RUN=true FALLBACK_REVIEWER=cubic fallback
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

given "$codex_limit" "$(review "$coderabbit" APPROVED "$SHA")"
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
  local body="$1" commit="${2:-$SHA}"
  review "$devin" COMMENTED "$commit" "$body"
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

# Based on real public cubic reviews (browser-use/jev-ultrafast#82 and
# RocketChat/Rocket.Chat#41990). Ignore the variable re-trigger link and delivery ID.
cubic_review() {
  local body="$1" commit="${2:-$SHA}"
  review "$cubic" COMMENTED "$commit" "$body"
}
cubic_clean=$'<!-- cubic:review-summary:start -->\n**No issues found** across 1 file\n<!-- cubic:review-summary:end -->'
cubic_confidence=$'<!-- cubic:review-summary:start -->\n<!-- cubic:review-summary:confidence-score:5/5 -->\n**No issues found** across 2 files\n\nConfidence score: **5/5**\n<!-- cubic:review-summary:end -->'
cubic_findings=$'<!-- cubic:review-summary:start -->\n**6 issues found** and verified against the latest diff\n<!-- cubic:review-summary:end -->'
cubic_incremental=$'<!-- cubic:review-summary:start -->\n**3 existing issues remain and 2 new issues found across 5 files (changes from recent commits).**\n<!-- cubic:review-summary:end -->'
cubic_legacy='**No issues found** across 14 files'
for summary in "$cubic_clean" "$cubic_confidence" "$cubic_findings" "$cubic_incremental" "$cubic_legacy"; do
  given "$codex_limit" "$(cubic_review "$summary")"
  fallback
  no_request 'completed cubic review stops fallback'
done
given "$codex_limit" "$(cubic_review "$cubic_clean" ffff)"
FALLBACK_REVIEWER=cubic fallback
only_request "$ask_cubic"
given "$codex_limit" "$(cubic_review 'Review limit reached')"
FALLBACK_REVIEWER=cubic fallback
only_request "$ask_cubic"
given "$codex_limit" "$(review "$cubic" APPROVED "$SHA")"
fallback
no_request 'native cubic approval stops fallback'

# An older head's fallback does not stick to a PR in random mode.
given "$(printf '%s\n' "$codex_limit"; comment owner "$ask_kai ffffffffffffffffffffffffffffffffffffffff" 3)" ''
RANDOM_PICK=qodo FALLBACK_REVIEWER=random fallback
only_request "$ask_qodo"

export DEFAULT_BRANCH=main REVIEWER="$codex" RECEIPT_MARKER=receipt CLEAN_TEXT=clean \
    APPROVERS="$devin $sourcery $coderabbit $cubic $kai qodo-code-review[bot] $qodo $greptile" IGNORE_CHECK='Relay the review' REQUIRED_CHECK=flow \
    HOLD_LABEL=hold MERGE_METHOD=squash START_WORKFLOWS='' DELETE_BRANCH=false WORKFLOWS_TOKEN='' \
    GITHUB_OUTPUT="$tmp/output" ATTEMPTS=2 DELAY=0 AUTO_MERGE=true
echo '{"check_runs":[{"name":"flow","status":"completed","conclusion":"success","app":{"slug":"actions"}},
  {"name":"Relay the review","status":"in_progress","conclusion":null,"app":{"slug":"actions"}}]}' > "$tmp/checks"
merged() { bash "$root/merge/merge.sh" > /dev/null || fail "merge action failed"; grep -q '^pr merge' "$LOG"; }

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
given '' "$(review someone COMMENTED "$SHA" "$devin_clean")"
! merged || fail 'untrusted clean review does not merge'

# cubic verdicts must come from the bot, be submitted for this head, and be explicitly clean.
for summary in "$cubic_clean" "$cubic_confidence" "$cubic_legacy"; do
  given '' "$(cubic_review "$summary")"
  merged || fail 'cubic clean review merges'
done
given '' "$(review "$cubic" APPROVED "$SHA")"
merged || fail 'native cubic approval merges'
for summary in "$cubic_findings" "$cubic_incremental" 'Review limit reached' '**No issues found** across 0 files' 'No issues found' $'<!-- cubic:review-summary:start -->\n**No issues found** across 1 file'; do
  given '' "$(cubic_review "$summary")"
  ! merged || fail 'cubic findings or ambiguous review do not merge'
  given '' "$(cubic_review "$cubic_clean"; cubic_review "$summary")"
  ! merged || fail 'later nonclean cubic review cancels a clean review'
done
given '' "$(cubic_review "$cubic_clean" ffff)"
! merged || fail 'stale cubic review does not merge'
given '' "$(review someone COMMENTED "$SHA" "$cubic_clean")"
! merged || fail 'untrusted cubic review does not merge'
given '' "$(cubic_review "$cubic_clean"; review "$cubic" CHANGES_REQUESTED "$SHA")"
! merged || fail 'later cubic request for changes cancels clean review'
given '' ''
echo '{"statuses":[{"context":"cubic","state":"success"}]}' > "$tmp/status"
! merged || fail 'successful cubic status alone does not merge'
given '' "$(cubic_review "$cubic_clean")"
echo '{"statuses":[{"context":"cubic","state":"failure"}]}' > "$tmp/status"
! merged || fail 'failed status blocks clean cubic review'
echo '{"statuses":[]}' > "$tmp/status"
given '' "$(cubic_review "$cubic_clean")"
echo open > "$tmp/unresolved"
! merged || fail 'unresolved thread blocks clean cubic review'
rm "$tmp/unresolved"
jq '.labels = [{name:"hold"}]' "$tmp/pull" > "$tmp/pull.hold"
mv "$tmp/pull" "$tmp/pull.original"
mv "$tmp/pull.hold" "$tmp/pull"
! merged || fail 'hold blocks clean cubic review'
mv "$tmp/pull.original" "$tmp/pull"
cp "$tmp/checks" "$tmp/checks.original"
jq '.check_runs += [{name:"cubic",status:"in_progress",conclusion:null,app:{slug:"cubic-dev-ai"}}]' "$tmp/checks" > "$tmp/checks.pending"
mv "$tmp/checks.pending" "$tmp/checks"
! merged || fail 'pending cubic check blocks clean cubic review'
mv "$tmp/checks.original" "$tmp/checks"

# A pull request of a fork gets a fallback reviewer too; a branch of the repository which is not
# the owner's does not.
cp "$tmp/pull" "$tmp/pull.original"
jq '.user.login = "friend" | .head.repo.full_name = "friend/repo"' "$tmp/pull.original" > "$tmp/pull"
given "$codex_limit" ''
fallback
asked "$ask_devin" || fail 'a fork gets a fallback reviewer'
jq '.user.login = "friend"' "$tmp/pull.original" > "$tmp/pull"
given "$codex_limit" ''
fallback
no_request 'another account in the repository gets no reviewer'
mv "$tmp/pull.original" "$tmp/pull"

# Qodo and Greptile summaries are conversation comments carrying exact commit links.
# Qodo: JabRef/jabref#17580; Greptile: remnawave/panel#555 (public examples).
qodo_clean=$'<h3>Code Review by Qodo</h3>\n<h3>Great, no issues found!</h3>\nQodo reviewed your code and found no material issues that require review'
qodo_clean="$qodo_clean"$'\n'"<!-- https://github.com/$REPOSITORY/commit/$SHA -->"
greptile_clean=$'<!-- greptile_summary -->\n<h2>Confidence Score: 5/5</h2>\n<!-- greptile_confidence_score:5 -->'
greptile_clean="$greptile_clean"$'\n'"<sub>Last reviewed commit: [head](https://github.com/$REPOSITORY/commit/$SHA)</sub>"
for login in 'qodo-code-review[bot]' "$qodo" "$greptile"; do
  if [[ "$login" == qodo* ]]; then summary="$qodo_clean"; else summary="$greptile_clean"; fi
  given '' ''
  ! merged || fail 'no clean review never merges'
  given "$(comment "$login" "$summary" 3)" ''
  merged || fail "clean $login comment merges"
  given "$(comment "$login" "$summary" 3)" "$(review "$login" CHANGES_REQUESTED "$SHA")"
  ! merged || fail 'native request for changes vetoes clean comment'
  given "$(comment "$login" "${summary/$SHA/ffffffffffffffffffffffffffffffffffffffff}" 3)" ''
  ! merged || fail 'stale comment cannot merge'
  given "$(comment someone "$summary" 3)" ''
  ! merged || fail 'untrusted comment cannot merge'
  given "$(printf '%s\n' "$codex_limit"; comment "$login" "$summary" 3)" ''
  fallback
  no_request 'already reviewed comment stops fallback'
  if [[ "$login" == qodo* ]]; then bad="${summary/Great, no issues found!/Issues found}"; else bad="${summary/5\/5/4\/5}"; fi
  given "$(comment "$login" "$summary" 3; comment "$login" "$bad" 4)" ''
  ! merged || fail 'later nonclean comment cancels prior clean comment'
  # Edits to an older comment can supersede a newer comment; creation order is insufficient.
  given "$(comment "$login" "$bad" 2 | jq -c '.updated_at = "2026-01-01T00:05:00Z"'; comment "$login" "$summary" 3)" ''
  ! merged || fail 'edited older negative comment cancels newer clean comment'
  given "$(comment "$login" "$summary" 2 | jq -c '.updated_at = "2026-01-01T00:05:00Z"'; comment "$login" "$bad" 3)" ''
  merged || fail 'edited older clean comment supersedes newer negative comment'
done

# Kai submits real review metadata; a status or a score outside a trusted review is not sufficient.
kai_clean='<!-- kai-review -->
## <a href="https://atlas.kaicontext.com/nbauma109/ci/pulls/23/re-review"><picture><source media="(prefers-color-scheme: dark)" srcset="https://atlas.kaicontext.com/badges/re-review-dark.svg?v=1"><img alt="Re-review" src="https://atlas.kaicontext.com/badges/re-review.svg?v=1" height="32" align="right"></picture></a><a href="https://atlas.kaicontext.com/nbauma109/ci/findings/rc-fb04fe051a84f5aa"><picture><source media="(prefers-color-scheme: dark)" srcset="https://atlas.kaicontext.com/badges/view-in-kai-dark.svg?v=1"><img alt="View in Kai" src="https://atlas.kaicontext.com/badges/view-in-kai.svg?v=1" height="32" align="right"></picture></a>Kai review · <picture><source media="(prefers-color-scheme: dark)" srcset="https://atlas.kaicontext.com/badges/status-ready-dark.svg?v=1"><img alt="" src="https://atlas.kaicontext.com/badges/status-ready.svg?v=1" height="26" align="absmiddle"></picture> Ready to merge (10/10)'
given '' "$(review "$kai" COMMENTED "$SHA" "$kai_clean")"
merged || fail 'Kai clean review merges'
given '' "$(review "$kai" COMMENTED "$SHA" "${kai_clean/Ready to merge (10\/10)/Small fixes first (6\/10)}"$'\n### Kai review · Ready to merge (10/10)')"
! merged || fail 'quoted positive Kai verdict does not override negative heading'
given '' "$(review "$kai" COMMENTED "$SHA" "${kai_clean#*$'\n'}")"
! merged || fail 'unmarked Kai comment cannot merge'
given '' "$(review "$kai" COMMENTED "$SHA" "$kai_clean"; review "$kai" COMMENTED "$SHA" "${kai_clean/Ready to merge (10\/10)/Small fixes first (6\/10)}")"
! merged || fail 'Kai later findings cancel approval'
given '' "$(review "$kai" COMMENTED ffff "$kai_clean")"
! merged || fail 'Kai stale clean review does not merge'
given "$(comment "$kai" "$kai_clean" 3)" ''
! merged || fail 'Kai unbound comment is not a verdict'

given '' "$(review "$sourcery" APPROVED "$SHA")"   # no text at all: the state is the approval
merged || fail 'an approval of the head merges'
grep -q HOORAY "$LOG" || fail 'the approval gets a hooray'

given '' "$(review "$coderabbit" APPROVED ffff)"
! merged || fail 'an approval of an older head does not merge'

given '' "$(review "$coderabbit" APPROVED "$SHA"; review "$coderabbit" CHANGES_REQUESTED "$SHA")"
! merged || fail 'a later request for changes cancels an approval'

praise() { # summary, state
  local body="$1" state="${2:-COMMENTED}"
  review "$sourcery" "$state" "$SHA" "$body"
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
given '' "$(review "$sourcery" APPROVED "$SHA")"
! merged || fail 'a failed check keeps it unmerged'
echo 'All tests passed.'
