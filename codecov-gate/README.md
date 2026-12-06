# Codecov gate

Waits for the checks of Codecov (`codecov/patch` and `codecov/project`) on a commit, and succeeds if
all of them passed.  Codecov reports on its own once the coverage has been uploaded to it, so the job
which uses this action `needs` the one which uploads, and a later job `needs` this one.

```yaml
  codecov-gate:
    name: Codecov gate
    needs: coverage
    runs-on: ubuntu-latest
    timeout-minutes: 25
    permissions:
      checks: read
    steps:
      - uses: nbauma109/ci/codecov-gate@v1
```

Inputs: `sha` (the head of the pull request), `checks` (the names to wait for), `attempts` (40) and
`interval` (30 seconds).  Fails if a check did not succeed or Codecov has not reported by the end.
