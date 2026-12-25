# Fall back to another reviewer

Codex reviews first. If it reports its usage limit, this action requests one fallback
reviewer for the current head, then gives the Codex refusal a thumbs up. In `random` mode,
another one is drawn when that reviewer refuses too.

| `fallback-reviewer` | On-demand command |
| --- | --- |
| `devin` (default) | `/devin review` |
| `sourcery` | `@sourcery-ai review` |
| `coderabbit` | `@coderabbitai review` |
| `cubic` | `@cubic-dev-ai review this PR` |
| `kai` | `@kaicontext review` |
| `qodo` | `/qodo-review` |
| `greptile` | `@greptileai` |
| `random` | One of the seven above, chosen uniformly for each eligible head |

For example:

```yaml
- uses: nbauma109/ci/review-fallback@v1
  with:
    pull-request: ${{ github.event.issue.number }}
    request-token: ${{ secrets.PAT_TOKEN }}
    fallback-reviewer: random
```

Install every reviewer eligible for your configuration (all seven for `random`) and disable
their automatic reviews. Random does not discover which apps are installed or available.

The request carries an invisible marker with the current head SHA. With a configured
reviewer, once any fallback has been requested for that SHA, subsequent events do not request
another one, even after a refusal or a change in configuration. A new head is eligible again
after a new Codex request and refusal. Random draws afresh for that head (the previous reviewer
is not sticky, although the same reviewer may be drawn by chance). Existing fallback requests
from older versions count as well.

In `random` mode, when the last reviewer asked for the head answers with one of the following,
another is drawn among those not yet asked for that head, and the refusal gets a thumbs up:

| Reviewer | Answer which hands the review over |
| --- | --- |
| Sourcery | a comment or review starting with "Sorry" (its monthly allowance, too large a pull request), or a `Sourcery review` check which "reached its review limit" |
| CodeRabbit | "Review limit reached" or "Rate Limit Exceeded", or a check titled "Review rate limited" |
| Kai | "Kai will review this change in about …" (queued for later) |

No such answer has been seen from the other reviewers. Once all seven have been asked for a
head, nothing more is requested.

There is no timeout: if the chosen reviewer is silent or answers otherwise, inspect the pull
request and request another review manually if needed.

The action still ignores acknowledged Codex refusals, refusals before the current request,
and heads already reviewed (including reviews with findings). Only open, non-draft pull requests
are eligible: the owner's from the same repository, and those of forks. Nothing is requested unless
the owner asked Codex to review that head. The `merge` action still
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
- For Kai, install [KaiContext](https://github.com/apps/kaicontext) and use the root
  `.kai-review.yaml` to disable generated descriptions while retaining findings. In each repository's
  Kai settings, set **Automatic reviews → When to review → Only when asked**; leave
  **Kai must review before merge** off. See [review depth](https://docs.kaicontext.com/help/reviews/review-depth.html).
- For Qodo, install [Qodo Code Review](https://github.com/apps/qodo-code-review) (the older
  [OSS app](https://github.com/apps/qodo-free-for-open-source-projects) is also recognized).
  Commit `.pr_agent.toml`, which disables automatic review, summaries, risk assessment and images.
  In the [portal](https://docs.qodo.ai/configuration/workflow), confirm both triggers are **Manual only**
  and merge risk and automatic remediation are off. Under [Display](https://docs.qodo.ai/configuration/display),
  turn off tip of the day, comment footer, images, in-progress and persistent update notifications;
  retain inline findings and the actual verdict with its commit marker.
- For Greptile, install [Greptile Apps](https://github.com/marketplace/greptile-apps) and confirm OSS
  approval or free allowance. Commit `.greptile/config.json`; in Settings → Code Review set
  automatic reviews to Never and disable PR description updates and Image badges. Keep the
  confidence score, findings and *textual* last-reviewed-commit footer (needed for the exact SHA).
  See [config reference](https://www.greptile.com/docs/code-review/greptile-config-reference).
- Use the existing owner `request-token` (for example `secrets.PAT_TOKEN`) for the commands.
  No additional API secret is required for these GitHub apps.
- Include the selected bot's review/comment events in the caller's review relay/merge
  workflow: `devin-ai-integration[bot]`, `sourcery-ai[bot]`, `coderabbitai[bot]`, `cubic-dev-ai[bot]`, `kaicontext[bot]`, `qodo-code-review[bot]`,
  `qodo-free-for-open-source-projects[bot]`,
  `qodo-merge-pro[bot]` or `greptile-apps[bot]`.
  For cubic, include submitted PR reviews; it publishes a GitHub comment review even
  when no issues are found.
  For Devin, include the `status` event for the `Devin Review` context so merge readiness can
  be rechecked once the status completes. Relay submitted reviews and created/edited verdict comments from the new bots, plus their
  completed checks; relay Kai commit status context `kai/review` as well. Retain check/status
  support for the other bots.
  A supported clean review or native approval is required; passing checks alone are not sufficient.
- For `random`, the caller must also start on the refusals: created and edited comments of
  `sourcery-ai[bot]` (`Sorry` or `**Sorry`), `coderabbitai[bot]` (`Review limit reached`) and
  `kaicontext[bot]` (`Kai will review this change in about`), and reviews of `sourcery-ai[bot]`
  starting the same way.
- Keep the per-PR concurrency group with `cancel-in-progress: false`, and the existing
  read/write permissions for the review relay, so simultaneous deliveries do not duplicate
  requests.

Inputs: `pull-request`, `request-token`, `token`, `fallback-reviewer` (default `devin`), and
`dry-run`.
