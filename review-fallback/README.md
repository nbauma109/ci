# Fall back to another reviewer

Codex reviews first.  When it answers that its usage limit is reached, the action gives that answer
a thumbs up and comments `@sourcery-ai review`.  When Sourcery answers that it is sorry (a limit, a
diff too large), the action gives that a thumbs up too and comments `@coderabbitai review`.  At its limit Sourcery may say so in the
summary of its `Sourcery review` check only, which counts too; a check skipped because the pull
request lacks the review label does not.  When CodeRabbit is rate limited as well (comment, check
or status), one comment says that no reviewer is left.  The workflow has to start on the `check_run`
event as well, as a check posts no comment.  Each
reviewer is asked once for each head.  The `merge` action merges on the approval of any of them.

A head which has been reviewed (a Codex receipt naming it, an approval, or a Sourcery review
summary) is handed to nobody, whatever refusals of it remain in the conversation.  A refusal which
already has the thumbs up of the workflow has been dealt with, and is ignored too.

It reads the whole pull request rather than the event which started it, so starting it twice does
nothing more.  It runs before `merge` in the workflow which the comments of the reviewers start.

Inputs: `pull-request`, `request-token` (the token of the owner), `token` and `dry-run`.
