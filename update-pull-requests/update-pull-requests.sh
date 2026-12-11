#!/usr/bin/env bash
# Brings the open pull requests up to date with the default branch, for the action of this
# directory (see its README, which describes what is done and why).
#
# The environment holds GH_TOKEN, REPOSITORY, DEFAULT_BRANCH, SERVER and, to update one
# pull request only, ONLY.  The history must have been checked out, with git 2.38 or later.
set -euo pipefail

if [[ -z "${GH_TOKEN:-}" ]]; then
  echo "::error::The token is empty: is the secret of the workflow set?"
  exit 1
fi
ONLY="${ONLY:-}"
: "${REPOSITORY:?}" "${DEFAULT_BRANCH:?}" "${SERVER:?}" "${RUNNER_TEMP:?}"
if [[ -n "${ONLY}" && ! "${ONLY}" =~ ^[0-9]+$ ]]; then
  echo "::error::'${ONLY}' is not the number of a pull request."
  exit 1
fi

me="$(gh api user --jq '.login')"
marker='<!-- update-pull-requests:conflicts'
failures=0
tmp="$(mktemp -d "${RUNNER_TEMP}/update-prs.XXXXXX")"
trap 'rm -rf -- "${tmp}"' EXIT

# Link of a path in a revision: path segments, not slashes, are escaped.
encode() {
  local path="$1"
  jq -rn --arg path "${path}" '$path | split("/") | map(@uri) | join("/")'
}

# Whether the checks of a commit are all there and all passed (as merge.yml reads them).
all_passed() {
  local sha="$1" results statuses failed
  results="$(gh api --paginate "repos/${REPOSITORY}/commits/${sha}/check-runs?per_page=100" \
      --jq '.check_runs[] | [.name, .status, .conclusion // "none"] | @tsv')" || return 2
  statuses="$(gh api --paginate "repos/${REPOSITORY}/commits/${sha}/status?per_page=100" \
      --jq '.statuses[] | [.context, "completed", .state] | @tsv')" || return 2
  results="$(printf '%s\n%s\n' "${results}" "${statuses}" | sed '/^$/d')" || return 2
  [[ -n "${results}" ]] || return 1
  failed="$(awk -F '\t' '$2 != "completed" || $3 !~ /^(success|neutral|skipped)$/' <<< "${results}")" || return 2
  [[ -z "${failed}" ]]
}

# The comment of the conflicts we left on a pull request, if any: its id and its marker.
conflict_comment() {
  local number="$1"
  gh api --paginate "repos/${REPOSITORY}/issues/${number}/comments?per_page=100" \
      --jq ".[] | select(.user.login == \"${me}\" and (.body | startswith(\"${marker}\")))
          | [.id, (.body | split(\"\n\")[0])] | @tsv" | tail -n 1
}

# Escape untrusted filenames in Markdown table cells.
markdown_label() {
  local value="$1"
  jq -rn --arg value "${value}" '$value | @html | gsub("[|]"; "&#124;") | gsub("[`]"; "&#96;") | gsub("\\["; "&#91;") | gsub("\\]"; "&#93;") | gsub("[\r\n\t]"; " ")'
}

conflict_table() {
  local number="$1" base_sha="$2" head_sha="$3" shown=0 total=0 file name dir anchor master branch encoded
  shift 3
  total="$#"
  echo "| File | \`${DEFAULT_BRANCH}\` | Branch | Changes |"
  echo "| :--- | :---: | :---: | :---: |"
  for file in "$@"; do
    [[ -n "${file}" ]] || continue
    if (( shown == 50 )); then
      break
    fi
    shown=$((shown + 1))
    name="${file##*/}"
    dir=""
    if [[ "${file}" == */* ]]; then
      dir="${file%/*}"
      if (( ${#dir} > 36 )); then
        dir="…${dir: -35}"
      fi
      dir="$(markdown_label "${dir}")" || return 1
      dir="<br><sub>${dir}</sub>"
    fi
    anchor="$(printf '%s' "${file}" | sha256sum | cut -d ' ' -f 1)" || return 1
    name="$(markdown_label "${name}")" || return 1
    encoded="$(encode "${file}")" || return 1
    master="deleted"
    if git cat-file -e "${base_sha}:${file}" 2> /dev/null; then
      master="[view](${SERVER}/${REPOSITORY}/blob/${base_sha}/${encoded})"
    fi
    branch="deleted"
    if git cat-file -e "${head_sha}:${file}" 2> /dev/null; then
      branch="[view](${SERVER}/${REPOSITORY}/blob/${head_sha}/${encoded})"
    fi
    echo "| [${name}](${SERVER}/${REPOSITORY}/pull/${number}/files#diff-${anchor})${dir} | ${master} | ${branch} | [diff](${SERVER}/${REPOSITORY}/pull/${number}/files#diff-${anchor}) |"
  done
  if (( total > shown )); then
    echo
    echo "…and $((total - shown)) more files."
  fi
}

report_conflicts() {
  local number="$1" branch="$2" base_sha="$3" head_sha="$4" kind="$5" existing id previous body status label
  local -a files=() raw=()
  # Merge in the same direction as GitHub; preserve raw path bytes.
  if git merge-tree --write-tree --name-only --no-messages -z "${head_sha}" "${base_sha}" > "${tmp}/tree"; then
    echo "::error::Pull request ${number}: GitHub reported a conflict but local merge is clean."
    return 1
  else
    status=$?
    if [[ "${status}" != 1 ]]; then
      echo "::error::Pull request ${number}: merge-tree failed (${status})."
      return 1
    fi
  fi
  # First NUL-delimited field is the tree object ID.
  mapfile -d '' -t raw < "${tmp}/tree" || return 1
  if (( ${#raw[@]} > 1 )); then
    printf '%s\0' "${raw[@]:1}" | sort -zu > "${tmp}/paths" || return 1
    mapfile -d '' -t files < "${tmp}/paths" || return 1
  fi
  if (( ${#files[@]} == 0 )); then
    echo "::error::Pull request ${number}: no conflicting paths found."
    return 1
  fi
  existing="$(conflict_comment "${number}")" || return 1
  id="${existing%%$'\t'*}"
  previous="${existing#*$'\t'}"
  body="${marker} base=${base_sha} head=${head_sha} -->"
  if [[ "${previous}" == "${body}" ]]; then
    echo "Pull request ${number}: the conflicts are already reported."
    return
  fi
  {
    echo "${body}"
    # The name of the branch of a fork is chosen by anyone.
    label="$(markdown_label "${branch}")" || return 1
    echo "### ⚠️ \`${DEFAULT_BRANCH}\` cannot be merged into this branch"
    echo
    echo "Merging [\`${base_sha:0:7}\`](${SERVER}/${REPOSITORY}/commit/${base_sha}) of \`${DEFAULT_BRANCH}\`" \
        "into [\`${head_sha:0:7}\`](${SERVER}/${REPOSITORY}/commit/${head_sha}) of <code>${label}</code> conflicts in" \
        "${#files[@]} file(s):"
    echo
    conflict_table "${number}" "${base_sha}" "${head_sha}" "${files[@]}" || return 1
    echo
    echo "<details><summary>Resolve them locally</summary>"
    echo
    echo '```bash'
    echo "git fetch origin"
    if [[ "${kind}" == "fork" ]]; then
      echo "gh pr checkout ${number}"
    else
      printf 'git switch -- %q\n' "${branch}"
    fi
    printf 'git merge -- %q\n' "origin/${DEFAULT_BRANCH}"
    echo "# resolve the conflicts, then commit and push"
    echo '```'
    echo
    echo "</details>"
  } > "${tmp}/comment.md" || return 1
  if [[ -n "${id}" ]]; then
    gh api --method PATCH "repos/${REPOSITORY}/issues/comments/${id}" -F body=@"${tmp}/comment.md" --silent
  else
    gh api --method POST "repos/${REPOSITORY}/issues/${number}/comments" -F body=@"${tmp}/comment.md" --silent
  fi
}

report_merge() {
  local number="$1" base_sha="$2" merge_sha="$3"
  printf '✅ Merged `%s` ([`%s`](%s/%s/commit/%s)) into this branch: [`%s`](%s/%s/commit/%s)\n' \
      "${DEFAULT_BRANCH}" "${base_sha:0:7}" "${SERVER}" "${REPOSITORY}" "${base_sha}" \
      "${merge_sha:0:7}" "${SERVER}" "${REPOSITORY}" "${merge_sha}" > "${tmp}/comment.md" || return 1
  gh api --method POST "repos/${REPOSITORY}/issues/${number}/comments" -F body=@"${tmp}/comment.md" --silent || return 1
  clear_conflicts "${number}"
}

# Whether a commit holds the default branch, as it was when the run started.
holds_default() {
  local sha="$1" behind
  behind="$(gh api "repos/${REPOSITORY}/compare/${base_sha}...${sha}" --jq '.behind_by')" || return 1
  [[ "${behind}" == "0" ]]
}

# Whether the head of a pull request, as it is now, is another one than the given one and holds the
# default branch: someone else brought it up to date.  The conflicts reported are then gone.
moved_up_to_date() {
  local number="$1" head_sha="$2" new_sha
  new_sha="$(gh api "repos/${REPOSITORY}/pulls/${number}" --jq '.head.sha')" || return 1
  [[ "${new_sha}" != "${head_sha}" ]] || return 1
  holds_default "${new_sha}" || return 1
  clear_conflicts "${number}"
}

# Merges the default branch into the branch of a fork, which only the "Update branch" of the pull
# request reaches.  It answers before the merge is made: the head is polled for it.  Returns 3 on a
# conflict.
update_fork() {
  local number="$1" head_sha="$2" new_sha parents first second attempt target
  # "Update branch" merges whatever the pull request targets when it is asked.
  target="$(gh api "repos/${REPOSITORY}/pulls/${number}" --jq '.base.ref')" || return 1
  if [[ "${target}" != "${DEFAULT_BRANCH}" ]]; then
    echo "Pull request ${number}: it no longer targets ${DEFAULT_BRANCH}, it is left alone."
    return 0
  fi
  if ! gh api --method PUT "repos/${REPOSITORY}/pulls/${number}/update-branch" \
      -f expected_head_sha="${head_sha}" --silent 2> "${tmp}/error"; then
    if grep -qi 'merge conflict' "${tmp}/error"; then
      return 3
    fi
    if moved_up_to_date "${number}" "${head_sha}"; then
      return 0
    fi
    echo "::error::Pull request ${number} is not updated: $(cat "${tmp}/error")"
    return 1
  fi
  for (( attempt = 0; attempt < 30; attempt++ )); do
    sleep 2
    new_sha="$(gh api "repos/${REPOSITORY}/pulls/${number}" --jq '.head.sha')" || return 1
    [[ "${new_sha}" != "${head_sha}" ]] || continue
    parents="$(gh api "repos/${REPOSITORY}/commits/${new_sha}" --jq '[.parents[].sha] | join(" ")')" || return 1
    read -r first second <<< "${parents}"
    # A merge of ours brings the default branch in, whatever someone else may have merged.
    if [[ "${first}" == "${head_sha}" && -n "${second}" ]] && holds_default "${second}"; then
      report_merge "${number}" "${second}" "${new_sha}" || return 1
      return 0
    fi
    # Someone else pushed: there is no merge of ours to report.
    if moved_up_to_date "${number}" "${head_sha}"; then
      return 0
    fi
    echo "::error::Pull request ${number}: its head moved, and is still behind ${DEFAULT_BRANCH}."
    return 1
  done
  echo "::error::Pull request ${number}: the update was accepted, but its head did not move."
  return 1
}

clear_conflicts() {
  local number="$1" existing id
  # The conflicts it reported are gone.
  existing="$(conflict_comment "${number}")" || return 1
  id="${existing%%$'\t'*}"
  if [[ -n "${id}" ]]; then
    gh api --method DELETE "repos/${REPOSITORY}/issues/comments/${id}" --silent || return 1
  fi
}

git -c credential.helper= -c 'credential.helper=!gh auth git-credential' fetch --quiet origin "+refs/heads/*:refs/remotes/origin/*"
base_sha="$(git rev-parse "origin/${DEFAULT_BRANCH}")"

pull_requests="$(gh api --method GET --paginate "repos/${REPOSITORY}/pulls" \
    -f state=open -f base="${DEFAULT_BRANCH}" -f per_page=100 \
    --jq '.[] | select(.head.repo != null and ([.labels[].name] | index("hold") | not)) | .number')"

while read -r number; do
  [[ -n "${number}" ]] || continue
  if [[ -n "${ONLY}" && "${number}" != "${ONLY}" ]]; then
    continue
  fi

  # Re-read the PR so closed, held, retargeted or updated PRs are not acted upon
  # using the initial listing.
  if ! current="$(gh api "repos/${REPOSITORY}/pulls/${number}" --jq 'select(.state == "open" and .base.ref == env.DEFAULT_BRANCH and .head.repo != null and ([.labels[].name] | index("hold") | not)) | [.head.ref, .user.login, .head.sha, (if .head.repo.full_name == env.REPOSITORY then "same" elif .maintainer_can_modify then "fork" else "closed" end)] | @tsv')"; then
    failures=$((failures + 1))
    continue
  fi
  [[ -n "${current}" ]] || continue
  IFS=$'\t' read -r branch author head_sha kind <<< "${current}"
  if ! behind="$(gh api "repos/${REPOSITORY}/compare/${base_sha}...${head_sha}" --jq '.behind_by')"; then
    failures=$((failures + 1))
    continue
  fi
  if [[ "${behind}" == "0" ]]; then
    echo "Pull request ${number}: already up to date."
    clear_conflicts "${number}" || failures=$((failures + 1))
    continue
  fi
  if all_passed "${head_sha}"; then
    echo "Pull request ${number}: every check of ${head_sha} has passed, it is left to be merged."
    continue
  else
    status=$?
    if [[ "${status}" != 1 ]]; then
      echo "::error::Pull request ${number}: could not retrieve checks."
      failures=$((failures + 1))
      continue
    fi
  fi

  if [[ "${kind}" == "closed" ]]; then
    echo "Pull request ${number}: its fork does not allow edits by maintainers, it is left alone."
    continue
  fi

  if [[ "${author}" == "dependabot[bot]" ]]; then
    echo "Pull request ${number}: asking Dependabot to rebase."
    gh api --method POST "repos/${REPOSITORY}/issues/${number}/comments" \
        -f body="@dependabot rebase" --silent || failures=$((failures + 1))
    continue
  fi

  echo "Pull request ${number}: merging ${DEFAULT_BRANCH} into ${branch}."
  conflict=false
  if [[ "${kind}" == "fork" ]]; then
    status=0
    update_fork "${number}" "${head_sha}" || status=$?
    case "${status}" in
      0) ;;
      3) conflict=true ;;
      *) failures=$((failures + 1)) ;;
    esac
  elif merged="$(gh api --method POST "repos/${REPOSITORY}/merges" -f base="${branch}" -f head="${base_sha}" \
      -f commit_message="Merge ${DEFAULT_BRANCH} into ${branch}" 2> "${tmp}/error")"; then
    merge_sha="$(jq -r '.sha // empty' <<< "${merged:-null}")"
    if [[ -n "${merge_sha}" ]]; then
      report_merge "${number}" "${base_sha}" "${merge_sha}" || failures=$((failures + 1))
    else
      clear_conflicts "${number}" || failures=$((failures + 1))
    fi
  elif grep -q 'HTTP 409' "${tmp}/error"; then
    conflict=true
  else
    echo "::error::Pull request ${number} is not updated: $(cat "${tmp}/error")"
    failures=$((failures + 1))
  fi

  if [[ "${conflict}" == true ]]; then
    # The head and the default branch may have moved since the comparison. Fetch them again for
    # diagnosis, and report the commits fetched; the ref of the pull request reaches the commits of
    # a fork too.
    if ! git -c credential.helper= -c 'credential.helper=!gh auth git-credential' fetch --quiet origin "+refs/heads/${DEFAULT_BRANCH}:refs/remotes/origin/${DEFAULT_BRANCH}" ||
       ! conflict_base="$(git rev-parse --verify "origin/${DEFAULT_BRANCH}")" ||
       ! git -c credential.helper= -c 'credential.helper=!gh auth git-credential' fetch --quiet origin "refs/pull/${number}/head" ||
       ! head_sha="$(git rev-parse --verify 'FETCH_HEAD^{commit}')"; then
      failures=$((failures + 1))
      continue
    fi
    report_conflicts "${number}" "${branch}" "${conflict_base}" "${head_sha}" "${kind}" || failures=$((failures + 1))
  fi
done <<< "${pull_requests}"

(( failures == 0 ))
