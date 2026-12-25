# Merge a pull request

Merges a pull request once its reviewer has found its head free of major issues and every check of
that head has passed.  It is meant to be started by the comment of the reviewer, so that a pull
request can be merged as soon as it is ready, or its readiness can be announced without merging it.

## Conditions

All of them hold for the current head, or the pull request is left alone (it is not an error: the
action may be started again, and tells why in a notice):

- It is open, not a draft, from the same repository, opened by the owner, and into the default branch
  (see below for forks).
- The reviewer has commented a receipt of the verdict, for the head which is merged, or the last
  verdict of one of the `approvers` is an approval of that head.  The approval gets a hooray.
  A Sourcery comment review saying that the changes look great, with no assessment holding the
  approval back, counts as one. A Devin Review comment review explicitly reporting no issues
  also counts, provided it names the current head in GitHub review metadata and no later Devin
  review reports findings or withdraws approval. A cubic review explicitly reporting no issues
  across one or more files also counts on the current head; a later cubic review without a clean
  verdict cancels it. Kai must explicitly report ready to merge with a perfect score in a
  submitted review of the current head. Qodo and Greptile publish conversation comments;
  only the latest recognized result with the exact repository and full commit SHA can count.
  Qodo must explicitly report no material findings, and Greptile must report a 5/5 score
  with the corresponding review marker. A successful review check or status alone does not count.
- It has no `hold` label.
- Every check run and status of the head has completed with success, neutral or skipped, and the
  check named by `required-check` (the last job of the flow of the pull request) has succeeded.
- It has no unresolved review thread.

The head is merged with `--match-head-commit`, so a push made after the checks are read is not
merged by accident.  No code of the pull request is checked out or run.

## Announce readiness and leave the pull request open

With `auto-merge: false` (the default), once every applicable condition above holds, the action posts
"PR ready to be merged! Thanks! 🎉" and exits, leaving the pull request and its branch open.
It makes no merge request, does not delete the branch or start post-merge workflows, and sets none
of the merge outputs. The comment includes an invisible marker identifying the eligible head, so
repeated triggers for that head do not post another readiness comment when using the standard
workflow token or the owner's token. A failure to post the readiness notification fails the action.

Why: Claude Code Auto-fix monitors only open pull requests. A pre-merge comment saying that a PR
was merged could be missed or misleading if merging fails. The session can see the readiness
notification and the pull request remains open until a separate, explicit merge.

Set `auto-merge: true` to merge immediately once every condition holds. The action posts its
merge confirmation only after the actual merge.

## Pull requests of forks

With `auto-merge: false`, a pull request from any fork into the default branch is announced as ready,
and the verdicts on it are acknowledged, like one of the owner. With `auto-merge: true`, it is merged
only with `contributors: true`, if GitHub says that its author is a `CONTRIBUTOR`, `COLLABORATOR` or
`MEMBER` (a first pull request is left to be merged by hand), and on the receipt of the reviewer
alone, not on the approvals of the `approvers`.

All the conditions above hold, but for the repository and the author, and these:

- Each check of `contributor-checks` has succeeded, in place of `required-check`, which is skipped
  on a fork. Name only those which run on forks.
- It changes nothing under `.github`: its own workflows run its checks.
- Its title matches `contributor-title`, as a squash merge takes it.

Their branch is never deleted.

Their squash commit credits them: its body holds the messages of the commits, as GitHub writes them,
then `Contributed by <name> (<login>).` and a `Co-authored-by` line with their GitHub address, before
those of the commits.

## After the merge

- The pull request gets the comment "PR merged! Thanks! 🎉".  A failure to post it is only a
  warning.
- With `delete-branch: true`, the branch is deleted, unless pull requests are based on it or it
  has moved on since the head which was merged.
- A merge made with the token of a workflow starts no workflow: the files in `start-workflows` are
  started on the default branch.

## Pull requests which change workflows

The token of a workflow may not merge them.  Give `workflows-token` (the token of the owner, with
write access to the contents, the workflows and the pull requests) to merge them too: it is used
for the merge command and nothing else.  A push made with it starts the workflows by itself.
Without it, the pull request gets a comment saying that it is left to be merged by hand.

## Use

```yaml
name: Merge

on:
  issue_comment:
    types: [ created ]
  workflow_dispatch:
    inputs:
      pull_request:
        description: Number of the pull request to merge, if it is ready
        required: true
        type: string

permissions: {}

concurrency:
  group: merge-${{ github.event.issue.number || inputs.pull_request }}
  cancel-in-progress: false

jobs:
  merge:
    # Only the receipts of the reviewer start it; the rest is checked by the action.
    if: >-
      github.event_name == 'workflow_dispatch' ||
      (github.event.issue.pull_request &&
       github.event.comment.user.login == 'chatgpt-codex-connector[bot]' &&
       contains(github.event.comment.body, 'find any major issues'))
    runs-on: ubuntu-latest
    timeout-minutes: 10
    permissions:
      actions: write
      checks: read
      contents: write
      issues: write
      pull-requests: write
      statuses: read
    steps:
      - uses: nbauma109/ci/merge@v1
        with:
          pull-request: ${{ github.event.issue.number || inputs.pull_request }}
          workflows-token: ${{ secrets.PAT_TOKEN }}
          delete-branch: true
          auto-merge: false
          start-workflows: coverage.yml roundtrip.yml
```

The workflow of the default branch is the one which runs when a comment starts it, so a pull
request cannot change what merges it.

## Inputs

| Input | Default | |
| :--- | :--- | :--- |
| `pull-request` | | Number of the pull request (required) |
| `token` | the token of the workflow | Reads, comments, merges and deletes the branch |
| `workflows-token` | none | Merges the pull requests which change workflows |
| `reviewer` | `chatgpt-codex-connector[bot]` | Account whose receipt holds the verdict |
| `receipt-marker` | `<!-- codex-review-receipt:v1 -->` | Marks that comment |
| `clean-text` | `Codex Review: Didn't find any major issues.` | The clean verdict |
| `approvers` | `devin-ai-integration[bot] sourcery-ai[bot] coderabbitai[bot] cubic-dev-ai[bot] kaicontext[bot] qodo-code-review[bot] qodo-free-for-open-source-projects[bot] qodo-merge-pro[bot] greptile-apps[bot]` | Other reviewers whose approval merges |
| `ignore-check` | `Relay the review` | Check which relays an approval, not waited for |
| `required-check` | `Request Codex review` | Check which says the flow is complete; none if empty |
| `hold-label` | `hold` | Label which keeps a pull request unmerged |
| `merge-method` | `squash` | `squash`, `merge` or `rebase` |
| `start-workflows` | none | Workflows to start after a merge made with `token` |
| `delete-branch` | `false` | Whether to delete the merged branch |
| `contributors` | `false` | Whether to merge the pull requests of contributors' forks |
| `contributor-checks` | the three gates | Checks which those have to have, one per line |
| `contributor-title` | Conventional Commits | Pattern of their title; any if empty |
| `auto-merge` | `false` | Merge when true; otherwise announce readiness and leave the pull request open |
| `dry-run` | `false` | Tells what would be done, without doing it |

Outputs: `merged`, `branch` and `sha`, set only when the pull request was merged (never in a dry run).
