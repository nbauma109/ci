#!/usr/bin/env bash
# Merges a pull request which is ready, for the action of this directory (see its README, which
# describes the conditions and why).
#
# The environment holds GH_TOKEN, WORKFLOWS_TOKEN, OWNER, REPOSITORY, DEFAULT_BRANCH, PULL_REQUEST,
# REVIEWER, RECEIPT_MARKER, CLEAN_TEXT, APPROVERS, IGNORE_CHECK, REQUIRED_CHECK, HOLD_LABEL, MERGE_METHOD, START_WORKFLOWS,
# DELETE_BRANCH, CONTRIBUTORS, CONTRIBUTOR_CHECKS, CONTRIBUTOR_TITLE, AUTO_MERGE and DRY_RUN.
# No code of the pull request is checked out or run.
set -euo pipefail

# Says why the pull request is not merged, and ends there: it may be merged on a later call.
leave() {
  echo "::notice::Pull request ${PULL_REQUEST} is not merged: $1"
  exit 0
}

# Runs a command which changes something, or only tells that it would.
act() {
  if [[ "${DRY_RUN}" == true ]]; then
    echo "Would run: $*"
  else
    "$@"
  fi
}

[[ "${PULL_REQUEST}" =~ ^[0-9]+$ ]] || leave "its number is not a number."
auto_merge="${AUTO_MERGE:-false}"
case "${auto_merge}" in
  true | false) ;;
  *) echo "::error::auto-merge must be true or false."; exit 1 ;;
esac
case "${MERGE_METHOD}" in
  squash | merge | rebase) ;;
  *) echo "::error::'${MERGE_METHOD}' is not a way to merge."; exit 1 ;;
esac

pull_request="$(gh api "repos/${REPOSITORY}/pulls/${PULL_REQUEST}")"
jq --exit-status '.state == "open" and (.draft | not)' <<< "${pull_request}" > /dev/null \
    || leave "it is not open for merging."
# A pull request from a fork has stricter conditions, further down.  Any is announced as ready, which
# leaves the merge to the owner; only that of a contributor, someone whose work is already part of
# the repository or who collaborates on it, is merged, and only if asked.
fork=false
if ! jq --exit-status --arg repository "${REPOSITORY}" --arg owner "${OWNER}" --arg base "${DEFAULT_BRANCH}" \
    '.head.repo.full_name == $repository and .user.login == $owner and .base.ref == $base' \
    <<< "${pull_request}" > /dev/null; then
  jq --exit-status --arg repository "${REPOSITORY}" --arg base "${DEFAULT_BRANCH}" \
      '.head.repo != null and .head.repo.full_name != $repository and .base.ref == $base' \
      <<< "${pull_request}" > /dev/null \
      || leave "only the owner's pull requests and those of forks into ${DEFAULT_BRANCH} are looked at."
  fork=true
  # Their branch is in the fork: a branch of the same name here is another one.
  DELETE_BRANCH=false
  if [[ "${auto_merge}" == true ]]; then
    if [[ "${CONTRIBUTORS:-false}" != true ]] || ! jq --exit-status \
        '.author_association | IN("COLLABORATOR", "MEMBER", "CONTRIBUTOR")' <<< "${pull_request}" > /dev/null; then
      leave "only the owner's pull requests and those of contributors are merged."
    fi
    # Only the reviewer counts to merge them.
    APPROVERS=''
  fi
fi
sha="$(jq -r '.head.sha' <<< "${pull_request}")"
branch="$(jq -r '.head.ref' <<< "${pull_request}")"

# The verdict has to be about the head which is merged, and is acknowledged where it is.
verdicts="$(gh api --paginate "repos/${REPOSITORY}/issues/${PULL_REQUEST}/comments?per_page=100" \
    --jq ".[] | select(.user.login == env.REVIEWER
        and (.body | contains(env.RECEIPT_MARKER))
        and (.body | contains(env.CLEAN_TEXT)))
        | [.id, (.body | capture(\"Reviewed commit:\\\\*\\\\* \`(?<commit>[0-9a-f]{7,40})\`\") | .commit)] | @tsv")"
clean=false
while IFS=$'\t' read -r comment commit; do
  if [[ -n "${commit}" && "${sha}" == "${commit}"* ]]; then
    clean=true
    if ! act gh api --method POST "repos/${REPOSITORY}/issues/comments/${comment}/reactions" \
        --silent -f content=hooray; then
      echo "::warning::Could not acknowledge the comment ${comment}."
    fi
  fi
done <<< "${verdicts}"

# The approval of a fallback reviewer counts too: its last verdict, if it is about this head.
# Sourcery sometimes only comments that the changes look great, without approving: that counts, but
# not when its assessment holds the approval back. A clean Devin Review summary also counts,
# as does a clean cubic summary; later findings cancel them. A successful check alone is not a verdict.
praise="Hey - I've reviewed your changes and they look great!"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
for approver in ${APPROVERS}; do
  approval="$(gh api --paginate "repos/${REPOSITORY}/pulls/${PULL_REQUEST}/reviews?per_page=100" \
      --jq '.[]' | jq -L "${root}" -rs --arg login "${approver}" --arg sha "${sha}" --arg praise "${praise}" \
      'include "review-verdicts";
      def summary: (.body // "") | split("<details>")[0] // "" | split("<!--")[0] // "";
      def praised: .user.login == "sourcery-ai[bot]" and (summary | startswith($praise))
          and ((summary | contains("Sourcery assessment") | not) or (summary | contains("**Approved.**")));
      def devin_summary: .user.login == "devin-ai-integration[bot]" and .state == "COMMENTED"
          and ((.body // "") | test("(?m)^## ✅ Devin Review: No Issues Found|^\\*\\*Devin Review\\*\\* found [0-9]+ (new )?potential issues?\\."));
      def devin_clean: devin_summary and ((.body // "") | startswith("## ✅ Devin Review: No Issues Found"))
          and ((.body // "") | contains("Devin Review analyzed this PR and found no bugs or issues to report."));
      def cubic_summary: .user.login == "cubic-dev-ai[bot]" and .state == "COMMENTED";
      def cubic_clean: cubic_summary and
          ((.body // "") | if contains("<!-- cubic:review-summary:start -->") then
              split("<!-- cubic:review-summary:start -->")[1]
              | if contains("<!-- cubic:review-summary:end -->") then . else "" end
              | (split("<!-- cubic:review-summary:end -->")[0] // "")
              | split("\n") | map(select(length > 0 and (startswith("<!--") | not))) | first // ""
            else (split("\n")[0] // "") end
            | test("^\\*\\*No issues found\\*\\* across [1-9][0-9]* files?$"));
      [.[] | select(.user.login == $login
          and ((.state | IN("APPROVED", "CHANGES_REQUESTED", "DISMISSED"))
              or ((.body // "") | startswith("Hey - ")) or devin_summary or cubic_summary or (.user.login | kai or qodo or greptile) and .state == "COMMENTED"))]
          | last | select((.state == "APPROVED" or praised or devin_clean or cubic_clean or ((.user.login | kai) and .state == "COMMENTED" and ((.body // "") | kai_clean))) and .commit_id == $sha) | .node_id')"
  # Qodo and Greptile can publish the verdict as an edited conversation comment.
  # Only their latest marked result, explicitly bound to this HEAD, can count.
  case "${approver}" in
    'qodo-code-review[bot]'|'qodo-free-for-open-source-projects[bot]'|'qodo-merge-pro[bot]'|'greptile-apps[bot]')
      comment_approval="$(gh api --paginate "repos/${REPOSITORY}/issues/${PULL_REQUEST}/comments?per_page=100" \
          --jq '.[]' | jq -L "${root}" -rs --arg login "${approver}" --arg repo "${REPOSITORY}" --arg sha "${sha}" \
          'include "review-verdicts";
           [.[] | select(.user.login == $login and ((.body // "") | new_comment_review($login)))]
           | sort_by(.updated_at // .created_at) | last
           | select((.body // "") | new_comment_head($login; $repo; $sha) and new_comment_clean($login))
           | .node_id // empty')"
      # A native verdict can be superseded by a newer summary, so for these bots prefer
      # the explicit, head-bound summary and fail closed if it is absent or non-clean.
      native_veto="$(gh api --paginate "repos/${REPOSITORY}/pulls/${PULL_REQUEST}/reviews?per_page=100" \
          --jq '.[]' | jq -rs --arg login "${approver}" --arg sha "${sha}" \
          '[.[] | select(.user.login == $login and .commit_id == $sha and
              (.state | IN("APPROVED", "CHANGES_REQUESTED", "DISMISSED")))]
           | last | select(.state == "CHANGES_REQUESTED" or .state == "DISMISSED") | .node_id // empty')"
      approval=""
      [[ -n "${native_veto}" ]] || approval="${comment_approval}"
      ;;
  esac
  if [[ -n "${approval}" ]]; then
    clean=true
    act gh api graphql --silent -F subject="${approval}" \
        -f query='mutation($subject: ID!) { addReaction(input: {subjectId: $subject, content: HOORAY}) { clientMutationId } }' \
        || echo "::warning::Could not acknowledge the approval of ${approver}."
  fi
done
"${clean}" || leave "no reviewer has found its head ${sha} free of major issues."
jq --exit-status --arg label "${HOLD_LABEL}" '[.labels[].name] | index($label) | not' <<< "${pull_request}" > /dev/null \
    || leave "it is on hold."

# The check of a reviewer may still be running just after its approval, so it is waited for.  The
# job which relays that approval is running while this does, and is left out.
for attempt in $(seq 1 "${ATTEMPTS:-18}"); do
  results="$(gh api --paginate "repos/${REPOSITORY}/commits/${sha}/check-runs?per_page=100" \
      --jq '.check_runs[] | select(.name != env.IGNORE_CHECK)
          | [.name, .status, .conclusion // "none", .app.slug] | @tsv')"
  awk -F '\t' '$2 != "completed" && $4 ~ /^(devin-ai-integration|sourcery-ai|coderabbitai|cubic-dev-ai|kaicontext|qodo-code-review|qodo-free-for-open-source-projects|qodo-merge-pro|greptile-apps)$/ { found = 1 } END { exit !found }' \
      <<< "${results}" || break
  [[ "${attempt}" == "${ATTEMPTS:-18}" ]] || sleep "${DELAY:-10}"
done
statuses="$(gh api --paginate "repos/${REPOSITORY}/commits/${sha}/status?per_page=100" \
    --jq '.statuses[] | [.context, "completed", .state] | @tsv')"
failed="$(printf '%s\n%s\n' "${results}" "${statuses}" | sed '/^$/d' \
    | awk -F '\t' '$2 != "completed" || $3 !~ /^(success|neutral|skipped)$/')"
[[ -z "${failed}" ]] || leave "not every check of ${sha} has passed: ${failed//$'\n'/; }"
if "${fork}"; then
  # Their runs may wait for an approval and have no check at all yet, so the gates are named.
  while IFS= read -r check; do
    [[ -n "${check}" ]] || continue
    grep -qxF "${check}"$'\tcompleted\tsuccess\tgithub-actions' <<< "${results}" \
        || leave "the check '${check}' of ${sha} has not succeeded."
  done <<< "${CONTRIBUTOR_CHECKS}"
elif [[ -n "${REQUIRED_CHECK}" ]]; then
  # The last job of the flow only succeeds once every condition of the flow is there.
  grep -qF "${REQUIRED_CHECK}"$'\tcompleted\tsuccess\t' <<< "${results}" \
      || leave "the pull request flow of ${sha} is not complete."
fi

unresolved="$(gh api graphql --paginate -F owner="${OWNER}" -F name="${REPOSITORY#*/}" -F number="${PULL_REQUEST}" \
    -f query='query($owner: String!, $name: String!, $number: Int!, $endCursor: String) {
      repository(owner: $owner, name: $name) {
        pullRequest(number: $number) {
          reviewThreads(first: 100, after: $endCursor) {
            nodes { isResolved }
            pageInfo { hasNextPage endCursor }
          }
        }
      }
    }' --jq '.data.repository.pullRequest.reviewThreads.nodes[] | select(.isResolved | not) | "open"')"
[[ -z "${unresolved}" ]] || leave "it has unresolved review threads."

if "${fork}"; then
  # Their checks are run by the workflows of the pull request, so they tell nothing if it changes
  # them.  The API lists at most 3000 files.
  jq --exit-status '.changed_files <= 3000' <<< "${pull_request}" > /dev/null \
      || leave "it changes too many files to be checked."
  github_files="$(gh api --paginate "repos/${REPOSITORY}/pulls/${PULL_REQUEST}/files?per_page=100" \
      --jq '.[] | .filename, (.previous_filename // empty) | select(startswith(".github/"))')"
  [[ -z "${github_files}" ]] || leave "it changes .github, so it is left to be merged by hand."
  # A squash merge takes the title, which classifies the change.
  title="$(jq -r '.title' <<< "${pull_request}")"
  if [[ -n "${CONTRIBUTOR_TITLE}" && ! "${title}" =~ ${CONTRIBUTOR_TITLE} ]]; then
    leave "its title has no type of Conventional Commits."
  fi
fi

# In readiness-only mode, the session monitor still sees the open pull request. Never merge,
# delete its branch, start post-merge workflows, or claim it was merged.
if [[ "${auto_merge}" == false ]]; then
  # The head or hold label may have changed while waiting for the checks.
  current_pr="$(gh api "repos/${REPOSITORY}/pulls/${PULL_REQUEST}")"
  jq --exit-status --arg sha "${sha}" --arg label "${HOLD_LABEL}" --arg base "${DEFAULT_BRANCH}" \
      '.state == "open" and (.draft | not) and .head.sha == $sha and .base.ref == $base
          and ([.labels[].name] | index($label) | not)' <<< "${current_pr}" > /dev/null \
      || leave "it changed while checking whether it was ready."
  # Keep the visible text fixed, and mark the head so later triggers do not repeat it.
  ready_comment=$'PR ready to be merged! Thanks! 🎉\n\n'"<!-- merge-ready:v1 ${sha} -->"
  announced="$(gh api --paginate "repos/${REPOSITORY}/issues/${PULL_REQUEST}/comments?per_page=100" \
      --jq '.[] | select(.user.login == "github-actions[bot]" or .user.login == env.OWNER) | .body')"
  if ! grep -Fxq -- "<!-- merge-ready:v1 ${sha} -->" <<< "${announced}"; then
    act gh api --method POST "repos/${REPOSITORY}/issues/${PULL_REQUEST}/comments" --silent \
        -f body="${ready_comment}"
  fi
  echo "::notice::Pull request ${PULL_REQUEST} is ready to merge at ${sha}; it is left open."
  exit 0
fi

# The token of a workflow may not merge a pull request which changes workflow files.
merge_token="${GH_TOKEN}"
with_workflows_token=false
workflows="$(gh api --paginate "repos/${REPOSITORY}/pulls/${PULL_REQUEST}/files?per_page=100" \
    --jq '.[] | .filename, (.previous_filename // empty) | select(startswith(".github/workflows/"))')"
if [[ -n "${workflows}" ]]; then
  if [[ -z "${WORKFLOWS_TOKEN}" ]]; then
    act gh api "repos/${REPOSITORY}/issues/${PULL_REQUEST}/comments" --silent \
        -f body="Ready to merge, but left to be merged by hand: it changes workflows, which the token of a workflow may not merge."
    leave "it changes workflows."
  fi
  merge_token="${WORKFLOWS_TOKEN}"
  with_workflows_token=true
fi

merge_option="--${MERGE_METHOD}"
credit=()
if "${fork}" && [[ "${MERGE_METHOD}" == squash ]]; then
  login="$(jq -r '.user.login' <<< "${pull_request}")"
  name="$(gh api "users/${login}" --jq '.name // ""')"
  message="$(gh api --paginate "repos/${REPOSITORY}/pulls/${PULL_REQUEST}/commits?per_page=100" --jq '.[]' \
      | jq -rs --arg name "${name}" --arg login "${login}" --argjson id "$(jq '.user.id' <<< "${pull_request}")" \
          -f "$(dirname "${BASH_SOURCE[0]}")/squash-message.jq")"
  credit=(--body "${message}")
fi
merged_comment="PR merged! Thanks! 🎉"
GH_TOKEN="${merge_token}" act gh pr merge "${PULL_REQUEST}" --repo "${REPOSITORY}" "${merge_option}" --match-head-commit "${sha}" \
    ${credit[@]+"${credit[@]}"}
# A dry run merged nothing: the steps after it must not take the pull request for merged.
if [[ "${DRY_RUN}" != true ]]; then
  {
    echo "merged=true"
    echo "branch=${branch}"
    echo "sha=${sha}"
  } >> "${GITHUB_OUTPUT}"
fi

# The pull request is merged whether or not the comment can be posted.
act gh api --method POST "repos/${REPOSITORY}/issues/${PULL_REQUEST}/comments" --silent \
    -f body="${merged_comment}" \
    || echo "::warning::Could not comment on the merged pull request ${PULL_REQUEST}."

# A merge made with the token of a workflow starts no workflow.
if [[ "${with_workflows_token}" == false && -n "${START_WORKFLOWS}" ]]; then
  for workflow in ${START_WORKFLOWS}; do
    act gh workflow run "${workflow}" --repo "${REPOSITORY}" --ref "${DEFAULT_BRANCH}"
  done
fi

if [[ "${DELETE_BRANCH}" != true || "${branch}" == "${DEFAULT_BRANCH}" ]]; then
  exit 0
fi

dependents="$(gh api --method GET "repos/${REPOSITORY}/pulls" -f state=open -f base="${branch}" --jq '.[].number')"
if [[ -n "${dependents}" ]]; then
  echo "::notice::${branch} is kept, as pull requests are based on it: ${dependents//$'\n'/, }"
  exit 0
fi

# A branch which has moved on holds commits which were not merged.
current="$(gh api "repos/${REPOSITORY}/git/matching-refs/heads/${branch}" \
    --jq ".[] | select(.ref == \"refs/heads/${branch}\") | .object.sha")"
if [[ "${current}" != "${sha}" ]]; then
  echo "::notice::${branch} is no longer at ${sha}, so it is not deleted."
  exit 0
fi

act gh api --method DELETE "repos/${REPOSITORY}/git/refs/heads/${branch}"
