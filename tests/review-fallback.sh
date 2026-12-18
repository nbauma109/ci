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
  *'/status?'*) echo ;;
  *'/status'*) : ;;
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
ask_sourcery='@sourcery-ai review'
fallback() { bash "$root/review-fallback/review-fallback.sh" > /dev/null; }

given "$(comment owner "@codex review this commit $SHA" 1; comment "$codex" "$limit" 2)" ''
fallback
asked "${ask_sourcery}" || fail 'Codex limit asks Sourcery'
grep -q 'THUMBS_UP' "$LOG" || fail 'the limit gets a thumbs up'
! asked '@coderabbitai review' || fail 'CodeRabbit is not asked yet'

echo '{"check_runs":[]}' > "$tmp/checks"
given "$(comment owner "@codex review this commit $SHA" 1; comment "$codex" "$limit" 2)" ''
fallback
asked "${ask_sourcery}" || fail 'Codex limit asks Sourcery'

check() { # name title summary
  jq -nc --arg n "$1" --arg t "$2" --arg s "$3" '{check_runs:[{name:$n,status:"completed",
      completed_at:"2026-01-01T00:04:00Z",id:7,output:{title:$t,summary:$s}}]}' > "$tmp/checks"
}
asked_sourcery="$(comment owner "${ask_sourcery} $SHA" 3)"
check 'Sourcery review' 'Skipped' 'Sourcery has reached its review limit for now, so it did not review.<!-- x -->'
given "$asked_sourcery" ''
fallback
asked '@coderabbitai review' || fail 'a limit said by the check alone asks CodeRabbit'

check 'Sourcery review' 'Skipped' 'The pull request does not have any of the configured review labels'
given "$asked_sourcery" ''
fallback
! asked '@coderabbitai review' || fail 'a missing label is not a limit'

check 'CodeRabbit' 'Review rate limited' ''
given "$(comment owner "@coderabbitai review $SHA" 3)" ''
fallback
asked 'No reviewer could review' || fail 'the last limit is said'
echo '{"check_runs":[]}' > "$tmp/checks"

given "$(comment owner "@codex review this commit $SHA" 1; comment "$codex" "$limit" 2)" ''
echo 'node-2026-01-01T00:02:00Z' > "$tmp/acked"
fallback
! asked "${ask_sourcery}" || fail 'an acknowledged limit is ignored'
! grep -q 'addReaction' "$LOG" || fail 'it is not acknowledged again'
: > "$tmp/acked"

# The bug of jd-core 619 and 620: a limit answered one day, a clean verdict of the same head later.
receipt="<!-- codex-review-receipt:v1 -->
Codex Review: Didn't find any major issues.
**Reviewed commit:** \`${SHA:0:10}\`"
given "$(comment owner "@codex review this commit $SHA" 1; comment "$codex" "$limit" 2
         comment owner '@codex review' 3; comment "$codex" "$receipt" 4)" ''
fallback
! asked "${ask_sourcery}" || fail 'a head reviewed since the limit asks nobody'

given "$(comment owner "@codex review this commit $SHA" 1; comment "$codex" "$limit" 2
         comment "$codex" "${receipt/${SHA:0:10}/ffffffffff}" 3)" ''
fallback
asked "${ask_sourcery}" || fail 'a receipt of another commit does not count'

given "$(comment owner "@codex review this commit $SHA" 1; comment "$codex" "$limit" 2)" \
      "$(review 'coderabbitai[bot]' APPROVED "$SHA")"
fallback
! asked "${ask_sourcery}" || fail 'an approved head asks nobody'

given "$(comment "$codex" "$limit" 1; comment owner "@codex review this commit $SHA" 2)" ''
fallback
! asked "${ask_sourcery}" || fail 'a limit older than the request is ignored'

given "$(comment owner "@codex review this commit $SHA" 1; comment "$codex" "$limit" 2
         comment owner "${ask_sourcery} $SHA" 3
         comment 'sourcery-ai[bot]' 'Sorry @owner, you have reached your weekly rate limit' 4)" ''
fallback
! asked "${ask_sourcery}" || fail 'Sourcery is asked once for a head'
asked '@coderabbitai review' || fail 'Sourcery limit asks CodeRabbit'

export DEFAULT_BRANCH=main REVIEWER="$codex" RECEIPT_MARKER=receipt CLEAN_TEXT=clean \
    APPROVERS='sourcery-ai[bot] coderabbitai[bot]' IGNORE_CHECK='Relay the review' REQUIRED_CHECK=flow \
    HOLD_LABEL=hold MERGE_METHOD=squash START_WORKFLOWS='' DELETE_BRANCH=false WORKFLOWS_TOKEN='' \
    GITHUB_OUTPUT="$tmp/output" ATTEMPTS=2 DELAY=0 AUTO_MERGE=true
echo '{"check_runs":[{"name":"flow","status":"completed","conclusion":"success","app":{"slug":"actions"}},
  {"name":"Relay the review","status":"in_progress","conclusion":null,"app":{"slug":"actions"}}]}' > "$tmp/checks"
merged() { bash "$root/merge/merge.sh" > /dev/null; grep -q '^pr merge' "$LOG"; }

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
