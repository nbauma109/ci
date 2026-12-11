# Update pull requests

Brings the open pull requests up to date with the default branch.

- **Dependabot pull request:** comments `@dependabot rebase`.
- **Any other pull request:** merges the default branch into its branch through the API of GitHub.
  For one from a fork, this is the "Update branch" of the pull request, which needs the fork to
  allow edits by maintainers.
  - Success: a comment starting with ✅ links the commit of the default branch and the merge commit.
  - Conflict: a comment lists the files in conflict in a table of short links (the file on each side
    and its diff), with the commands to resolve them locally.  It is edited in place, and left alone
    if nothing changed.  A merge which succeeds later deletes it.
- **Left alone:** a pull request whose checks have all passed (it is about to be merged, or waits for
  its Codex review), one labelled `hold`, one from a fork which does not allow edits by maintainers (those of
  organisations never do), and one already up to date.

No code of a pull request is run: the script only merges and reads the names of the files in conflict.

## Token

Use the token of the owner, not the one of the workflow: the push of a merge made with the latter
starts none of the checks of the pull request, and Dependabot answers the commands of users only.
It needs the scope `repo`, and `workflow` for the merges which bring workflow files.

## Use

```yaml
name: Update pull requests

on:
  push:
    branches: [ master ]
  workflow_dispatch:
    inputs:
      pull_request:
        description: Number of the only pull request to update (all of them if empty)
        required: false
        type: string

permissions:
  contents: read

# A run scans every pull request, so one waiting run is enough.
concurrency:
  group: update-pull-requests
  cancel-in-progress: false

jobs:
  update:
    runs-on: ubuntu-latest
    timeout-minutes: 30
    steps:
      - uses: nbauma109/ci/update-pull-requests@v1
        with:
          token: ${{ secrets.PAT_TOKEN }}
          pull-request: ${{ inputs.pull_request }}
```

A push made with the token of a workflow starts no workflow: the workflows which merge a pull
request start this one with `gh workflow run update-pull-requests.yml --ref <default branch>`.

The job needs git 2.38 or later (`git merge-tree --write-tree`), as the runners of GitHub have.
