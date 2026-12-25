# Shared CI actions

Composite actions which the repositories of `nbauma109` share, to avoid copying scripts between
their workflows.  Each action is a folder with an `action.yml`, its scripts in files of their own,
and a README.  Workflows pin them with `@v1`.

| Action | What it does |
| :--- | :--- |
| `merge` | Merges a pull request once Codex found its head free of major issues and every check passed, then optionally starts workflows and deletes the branch |
| `codecov-gate` | Waits for the checks of Codecov on a commit and requires them to pass |
| `sonar-gate` | Waits for the SonarQube Cloud check and requires that no issue is open on the pull request |
| `review-threads-gate` | Requires that every review thread is resolved |
| `review-fallback` | Asks one configured fallback (Devin by default) when Codex reaches its usage limit |
| `request-codex-review` | Asks Codex to review the head, once per commit, with the token of the owner |
| `fork-pull-request` | Finds the pull request of a fork whose checks passed, for a workflow of the default branch to request its review |
| `jitpack` | Has JitPack build a revision and waits for it without being refused (HTTP 429) |
| `update-pull-requests` | Brings the open pull requests up to date with the default branch |

The jobs which use them (their `needs`, `if`, permissions and timeouts) stay in each repository's
workflow: repositories differ there.  What differs between repositories inside an action is an
input, with the values the first repository used as defaults.

## Changing an action

- Run its script in dry-run mode (`dry-run: true`, or `DRY_RUN=true` for a script) against real pull
  requests before opening the pull request: it prints what it would do.  `tests/` holds the tests
  of `update-pull-requests`, which `.github/workflows/test.yml` runs.
- Read every value carried over from a script which an action replaces from the file itself, line by
  line, never from memory.
- A script never prints a token, and takes the pull request number, commit and names it uses
  through the environment, checking their shape before using them.
- Repositories use `@v1`, a tag which moves.  After a change is merged, move it to the tip of `main`
  (`gh api --method PATCH repos/nbauma109/ci/git/refs/tags/v1 -f sha=<sha> -F force=true`), but only
  when the owner asks for it: every repository gets the change at once.
