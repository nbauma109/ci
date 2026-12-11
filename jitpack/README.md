# jitpack

Has JitPack build a revision, waits for the publication and keeps the log of the build.

```yaml
- uses: nbauma109/ci/jitpack@v1
  with:
    module: enhanced-class-decompiler # only for a build with several modules
```

The job needs no checkout and no permission.  Give it a timeout above the `timeout` input (1200
seconds by default) plus the time to fetch the log.

JitPack answers HTTP 429 to a runner which asks too often, and goes on building after it gave up on
the request which started the build.  The action therefore looks again after 30, 60, then every 120
seconds, waits longer when `Retry-After` says so, and stops early when the status of the build is
`Error`.

A workflow which uses the action more than once in a run gives each use its own `artifact-name`.
