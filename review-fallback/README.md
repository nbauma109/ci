# Fall back to another reviewer

Codex reviews first. If it reports its usage limit, the action requests Devin Review with
`/devin review`, then gives the refusal a thumbs up. If Devin explicitly refuses to review
(e.g. because of quota or a rate limit), the action asks `@sourcery-ai review`. If Sourcery refuses
(a limit or a diff too large), it asks `@coderabbitai review`. At its limit Sourcery may report
the refusal in the summary of its `Sourcery review` check instead; a check skipped because the
pull request lacks its review label does not count. When CodeRabbit is rate limited as well
(comment, check or status), one comment says that no reviewer is left.

Each automated request carries an invisible marker with the current head SHA. Only the furthest
requested reviewer for that head can advance the chain; already-requested Sourcery or CodeRabbit
reviews from before this change finish without starting Devin retroactively. A refusal already
acknowledged by the workflow is ignored. A pending review or silence is **not** a refusal.
There is no automatic timeout, as in the original fallback action.

A head which has been reviewed (a Codex receipt naming it, an approval, or a Sourcery or Devin
review summary on that commit, including a summary with findings) is handed to nobody, regardless
of earlier refusals. The `merge` action also recognizes the Devin no-issues review summary, but
not a generic successful Devin status; all existing merge conditions still apply.

## Devin setup

- Install the [Devin GitHub App](https://docs.devin.ai/integrations/github) on each participating
  repository, link the owner's GitHub account to Devin, and grant manual Review access and
  sufficient review quota. The owner needs write or admin access.
- Keep automatic Devin reviews and independently triggered custom reviews disabled for this
  fallback-only setup. Disable automatic PR-description edits if desired.
- Use the existing owner `request-token` (for example `secrets.PAT_TOKEN`) for the slash command;
  no Devin API key or organization ID is required. See the [Devin Review docs](https://docs.devin.ai/work-with-devin/devin-review#triggering-a-review-from-a-pr-comment).
- In the caller's review relay/merge workflows, include comments and submitted reviews from
  `devin-ai-integration[bot]` and the `status` event for the `Devin Review` context, resolving the
  PR from the status SHA. Keep `check_run` support for Sourcery and CodeRabbit. Pass the PR
  number to this action before calling `merge`. Keep the per-PR concurrency group with
  `cancel-in-progress: false` so two deliveries do not request the same review simultaneously.
- Keep the existing read permissions for pull requests, issues, checks and statuses, with
  write permissions for the comments/reactions. A Devin status that is failed or pending
  will continue to block merge under the existing all-checks-passed gate.

Devin's refusal text is not specified in the public docs: this action recognizes explicit
unavailability phrases in its bot comments/reviews and its authenticated commit status.
If Devin does not post a recognized refusal, inspect the PR and manually request the next
reviewer if appropriate; do not treat silence or findings as a refusal. Confirm the
actual refusal wording on a pilot PR before rolling out fleet-wide.

The action reads the whole pull request rather than the event which started it.
It runs before `merge` in the workflow which the reviewers' comments start.
Inputs: `pull-request`, `request-token` (the token of the owner), `token` and `dry-run`.
