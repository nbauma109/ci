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
  local number="$1" branch="$2" base_sha="$3" head_sha="$4" existing id previous body status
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
    echo "### ⚠️ \`${DEFAULT_BRANCH}\` cannot be merged into this branch"
    echo
    echo "Merging [\`${base_sha:0:7}\`](${SERVER}/${REPOSITORY}/commit/${base_sha}) of \`${DEFAULT_BRANCH}\`" \
        "into [\`${head_sha:0:7}\`](${SERVER}/${REPOSITORY}/commit/${head_sha}) of \`${branch}\` conflicts in" \
        "${#files[@]} file(s):"
    echo
    conflict_table "${number}" "${base_sha}" "${head_sha}" "${files[@]}" || return 1
    echo
    echo "<details><summary>Resolve them locally</summary>"
    echo
    echo '```bash'
    echo "git fetch origin"
    printf 'git switch -- %q\n' "${branch}"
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
    --jq '.[] | select(.head.repo.full_name == env.REPOSITORY and ([.labels[].name] | index("hold") | not))
        | [.number, .head.ref, .user.login, .head.sha] | @tsv')"

while IFS=$'\t' read -r number branch author head_sha; do
  [[ -n "${number}" ]] || continue
  if [[ -n "${ONLY}" && "${number}" != "${ONLY}" ]]; then
    continue
  fi

  # Re-read the PR so closed, held, retargeted or updated PRs are not acted upon
  # using the initial listing.
  if ! current="$(gh api "repos/${REPOSITORY}/pulls/${number}" --jq 'select(.state == "open" and .base.ref == env.DEFAULT_BRANCH and .head.repo.full_name == env.REPOSITORY and ([.labels[].name] | index("hold") | not)) | [.head.ref, .user.login, .head.sha] | @tsv')"; then
    failures=$((failures + 1))
    continue
  fi
  [[ -n "${current}" ]] || continue
  IFS=$'\t' read -r branch author head_sha <<< "${current}"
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

  if [[ "${author}" == "dependabot[bot]" ]]; then
    echo "Pull request ${number}: asking Dependabot to rebase."
    gh api --method POST "repos/${REPOSITORY}/issues/${number}/comments" \
        -f body="@dependabot rebase" --silent || failures=$((failures + 1))
    continue
  fi

  echo "Pull request ${number}: merging ${DEFAULT_BRANCH} into ${branch}."
  if merged="$(gh api --method POST "repos/${REPOSITORY}/merges" -f base="${branch}" -f head="${base_sha}" \
      -f commit_message="Merge ${DEFAULT_BRANCH} into ${branch}" 2> "${tmp}/error")"; then
    merge_sha="$(jq -r '.sha // empty' <<< "${merged:-null}")"
    if [[ -n "${merge_sha}" ]]; then
      report_merge "${number}" "${base_sha}" "${merge_sha}" || failures=$((failures + 1))
    else
      clear_conflicts "${number}" || failures=$((failures + 1))
    fi
  elif grep -q 'HTTP 409' "${tmp}/error"; then
    # The head may have moved since the comparison. Fetch it again for diagnosis.
    if ! head_sha="$(gh api "repos/${REPOSITORY}/pulls/${number}" --jq '.head.sha')" ||
       ! git -c credential.helper= -c 'credential.helper=!gh auth git-credential' fetch --quiet origin "${head_sha}"; then
      failures=$((failures + 1))
      continue
    fi
    report_conflicts "${number}" "${branch}" "${base_sha}" "${head_sha}" || failures=$((failures + 1))
  else
    echo "::error::Pull request ${number} is not updated: $(cat "${tmp}/error")"
    failures=$((failures + 1))
  fi
done <<< "${pull_requests}"

(( failures == 0 ))
