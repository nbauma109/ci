# Fall back to another reviewer

Codex reviews first. If it reports its usage limit, this action requests exactly one
fallback reviewer for the current head, then gives the Codex refusal a thumbs up.

| `fallback-reviewer` | On-demand command |
| --- | --- |
| `devin` (default) | `/devin review` |
| `sourcery` | `@sourcery-ai review` |
| `coderabbit` | `@coderabbitai review` |
| `cubic` | `@cubic-dev-ai review this PR` |
| `random` | One of the four above, chosen uniformly at the first fallback request |

For example:

```yaml
- uses: nbauma109/ci/review-fallback@v1
  with:
    pull-request: ${{ github.event.issue.number }}
    request-token: ${{ secrets.PAT_TOKEN }}
    fallback-reviewer: random
```

Install every reviewer eligible for your configuration (all four for `random`) and disable
their automatic reviews. Random does not discover which apps are installed or available.

The request carries an invisible marker with the current head SHA. Once any fallback has
been requested for that SHA, subsequent events do not request another reviewer, even after
a refusal or a change in configuration. A new head is eligible again after a new Codex
request and refusal. Existing fallback requests from older versions count as well.

There is no automatic timeout, second fallback, or automated exhaustion comment. If the
chosen reviewer refuses or is silent, inspect the PR and request another review manually
if needed. This removes the need to guess Devin's undocumented usage-limit message.

The action still ignores acknowledged Codex refusals, refusals before the current request,
and heads already reviewed (including reviews with findings). Only the owner's open,
non-draft pull requests from the same repository are eligible. The `merge` action still
recognizes approved reviews and the supported clean-review summaries on the current head;
existing checks and merge conditions are unchanged.

## Setup

- For Devin, install the [Devin GitHub App](https://docs.devin.ai/integrations/github), link
  the owner's GitHub account, and grant Review access. The owner needs write or admin access.
  Disable automatic reviews and independently triggered custom reviews. See
  [Devin Review docs](https://docs.devin.ai/work-with-devin/devin-review#triggering-a-review-from-a-pr-comment).
- For Sourcery and CodeRabbit, install their GitHub apps and configure them for on-demand
  reviews.
- For cubic, install the [cubic GitHub App](https://github.com/apps/cubic-dev-ai).
  In cubic project Settings → AI review, select the repository (or All repositories) and
  turn off AI reviews, or commit the root [`cubic.yaml`](../cubic.yaml) used by this repository.
  The file disables automatic reviews (including incremental and draft reviews), automatic
  PR descriptions and auto-fix; manual reviews still work. cubic only reads configuration
  from the default branch. See the [configuration reference](https://docs.cubic.dev/configure/cubic-yaml)
  and [AI review settings](https://docs.cubic.dev/ai-review/ai-review-settings#faq).
  Public-repository reviews are subject to cubic's
  [usage limits and safeguards](https://docs.cubic.dev/account/ai-review-usage).
- Use the existing owner `request-token` (for example `secrets.PAT_TOKEN`) for the commands.
  No additional API secret is required for these four GitHub apps.
- Include the selected bot's review/comment events in the caller's review relay/merge
  workflow: `devin-ai-integration[bot]`, `sourcery-ai[bot]`, `coderabbitai[bot]`, or `cubic-dev-ai[bot]`.
  For cubic, include submitted PR reviews; it publishes a GitHub comment review even
  when no issues are found.
  For Devin, include the `status` event for the `Devin Review` context so merge readiness can
  be rechecked once the status completes. Retain check/status support for the other bots.
  A supported clean review or native approval is required; passing checks alone are not sufficient.
- Keep the per-PR concurrency group with `cancel-in-progress: false`, and the existing
  read/write permissions for the review relay, so simultaneous deliveries do not duplicate
  requests.

Inputs: `pull-request`, `request-token`, `token`, `fallback-reviewer` (default `devin`), and
`dry-run`.
