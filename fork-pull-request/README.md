# Find the pull request of a fork

The run of a pull request from a fork gets no secret, so it cannot request the Codex review.  A
workflow of the default branch does, once that run has succeeded, and this action tells it which
pull request: the open one, not a draft, into the default branch, whose head is the commit of the
run.  It gives none if the pull request changes anything under `.github`, as its run then says
nothing about its checks, or if its files cannot all be listed.

```yaml
name: Fork review

on:
  workflow_run:
    workflows: [ Pull request ]
    types: [ completed ]

permissions: {}

jobs:
  codex-review:
    name: Request Codex review of a fork
    if: >-
      github.event.workflow_run.conclusion == 'success' &&
      github.event.workflow_run.event == 'pull_request' &&
      github.event.workflow_run.head_repository.full_name != github.repository
    runs-on: ubuntu-latest
    timeout-minutes: 5
    permissions:
      pull-requests: read
    steps:
      - id: fork
        uses: nbauma109/ci/fork-pull-request@v1
      - if: steps.fork.outputs.pull-request != ''
        uses: nbauma109/ci/request-codex-review@v1
        with:
          token: ${{ secrets.CODEX_GITHUB_TOKEN }}
          pull-request: ${{ steps.fork.outputs.pull-request }}
          sha: ${{ steps.fork.outputs.sha }}
```

Each request costs Codex credits.  GitHub holds the first run of a new contributor until it is
approved, so nothing is requested for them before that.

Inputs: `token`, and `head-repository`, `head-branch` and `sha` (the ones of the run).
