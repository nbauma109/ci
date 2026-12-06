# Review threads gate

Succeeds if every review thread of a pull request is resolved, and prints the ones which are not.
Resolving a thread starts nothing, so a job with this action runs after the other checks, whatever
their results, and a rerun of the failed jobs is all that is needed once the threads are resolved.

```yaml
  review-threads:
    name: Review threads gate
    needs: [ coverage, sonar-gate ]
    if: ${{ !cancelled() }}
    runs-on: ubuntu-latest
    timeout-minutes: 5
    permissions:
      pull-requests: read
    steps:
      - uses: nbauma109/ci/review-threads-gate@v1
```

Inputs: `pull-request` (the one of the event).
