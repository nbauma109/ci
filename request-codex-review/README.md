# Request the Codex review

Comments `@codex review this commit <head>`, then the message, on a pull request, once for each commit: a rerun of the job does not pay for
a second review of the same head.  The first line of the comment names the head, so that
this holds whatever the message says.  Codex only reviews on the request of an account connected to it,
which the account of a workflow is not, so the comment is made with a token of the owner (the
action checks that its account is the owner of the repository).

It is meant to be the last job of the flow of a pull request, which `needs` all the others: the
conditions of the pull request are the ones of that job.

```yaml
  codex-review:
    name: Request Codex review
    needs: [ coverage, codecov-gate, sonar-gate, review-threads ]
    if: >-
      success() &&
      github.event.pull_request.head.repo.full_name == github.repository &&
      github.event.pull_request.user.login == github.repository_owner &&
      !github.event.pull_request.draft
    runs-on: ubuntu-latest
    timeout-minutes: 5
    steps:
      - uses: nbauma109/ci/request-codex-review@v1
        with:
          token: ${{ secrets.CODEX_GITHUB_TOKEN }}
```

Inputs: `token`, `pull-request` and `sha` (the ones of the event), `message` (what follows that line,
`SHA` standing for the head) and `dry-run`.
