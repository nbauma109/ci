# Shared CI of nbauma109

Actions shared by the repositories of `nbauma109`, and what to know before changing them or rolling
them out.  Work on more than one repository, or on the CI of any, starts here: open the session in
this repository and add the other repositories as folders, so that the pull requests opened in them
can be followed (Auto-fix only watches the pull requests of the folders of its session).

## The repositories

| Repository | Default branch | Workflows `merge` starts after a merge made with the token of a workflow |
| :--- | :--- | :--- |
| procyon | master | `coverage.yml roundtrip.yml jitpack.yml gradle-wrapper-validation.yml update-pull-requests.yml` |
| jd-core | master | `coverage.yml jitpack.yml update-pull-requests.yml` |
| jd-core-v0 | master | `coverage.yml jitpack.yml update-pull-requests.yml` |
| jd-gui-duo | master | `tests.yml packaging-tests.yml jitpack.yml update-pull-requests.yml` |
| jd-util | master | `coverage.yml ci.yml jitpack.yml update-pull-requests.yml` |
| ecd | master | `coverage.yml build.yml jitpack.yml update-pull-requests.yml` |
| netbeans-visual-diff-standalone | master | `codecov.yml jitpack.yml update-pull-requests.yml` |
| transformer-api | master | `coverage.yml jitpack.yml update-pull-requests.yml` |

Their folders are in `~/git`.  Each has the secrets `PAT_TOKEN` (the owner's token, for the pushes
which must start workflows, and for merging pull requests which change workflows) and
`CODEX_GITHUB_TOKEN` (the owner's token, which asks Codex for a review: it does not answer to the
token of a workflow).  The table is a snapshot: read the real values from each repository's own
`merge.yml`, never from memory.

## The flow of a pull request

Modelled like CONTROL-M: many jobs, each giving one condition, and a job starts only once all the
conditions it `needs` are there.  Not one last job which loops over everything.

1. `pull-request.yml` runs the builds and the gates (`codecov-gate`, `sonar-gate`,
   `review-threads-gate`), and its last job, `request-codex-review`, asks for the review once all
   of them have passed.  The jobs, with their `needs` and conditions, stay in each repository, as
   repositories differ; the scripts are the actions of this one.
2. Codex answers with a comment.  `merge.yml`, started by that comment (so the copy on the default
   branch runs), calls `merge`, which merges a pull request whose head Codex found free of major
   issues and whose checks have all passed.  A `hold` label keeps it unmerged.
3. A pull request which changes workflows is merged with `PAT_TOKEN` (`workflows-token`) once the
   default branch of its repository has the shared `merge.yml`; before that, it is left to be merged
   by hand (the old script says so in a comment), and whoever works on it merges it.

Only merge by hand when, for the current head, every check is green (Codecov and Sonar included)
and Codex has replied "Didn't find any major issues".  A flaky failure still blocks: rerun or fix.
Request the Codex review only once everything else is green, as it costs credits.  A merge is a
command of its own, never bundled with the deletion of a branch (the `delete-branch` input of
`merge` does that, in CI).

CI runs on pull requests and pushes, never on a schedule.

## Changing an action

- Run the script of the action in dry-run mode (`dry-run: true` or `DRY_RUN=true`) against real pull
  requests of a repository before opening the pull request: it prints what it would do.
- Read every value carried over from a script which an action replaces from the file itself, line by
  line (a list of workflows to start was once typed from memory and lost an entry).
- The repositories use `@v1`, a tag which moves.  After a change is merged, move it to the tip of
  `main` (`gh api --method PATCH repos/nbauma109/ci/git/refs/tags/v1 -f sha=<sha> -F force=true`),
  but only when the owner asks for it.
- Roll a change out with a pilot first (procyon), then one pull request per repository, with the
  values of each read by script from its own files.  A pull request which changes workflows only
  needs its repository's `PAT_TOKEN` and `CODEX_GITHUB_TOKEN`: never print or ask for the values.

## Not shared yet

`dependabot-auto-merge.yml` is a copy in each repository.
