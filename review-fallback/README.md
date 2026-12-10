# Fall back to another reviewer

Codex reviews first.  When it answers that its usage limit is reached, the action gives that answer
a thumbs up and comments `@sourcery-ai review`.  When Sourcery answers that it is sorry (a limit, a
diff too large), the action gives that a thumbs up too and comments `@coderabbitai review`.  Each
reviewer is asked once for each head.  The `merge` action merges on the approval of any of them.

It reads the whole pull request rather than the event which started it, so starting it twice does
nothing more.  It runs before `merge` in the workflow which the comments of the reviewers start.

Inputs: `pull-request`, `request-token` (the token of the owner), `token` and `dry-run`.
