# SonarQube Cloud gate

Waits for the analysis of SonarQube Cloud on a commit of a pull request.  It succeeds if the
check carrying the quality gate passed **and** no issue is open on the pull request (the gate can pass
with issues, which this does not accept).

```yaml
  sonar-gate:
    name: SonarCloud gate
    needs: coverage
    runs-on: ubuntu-latest
    timeout-minutes: 25
    permissions:
      checks: read
    steps:
      - uses: nbauma109/ci/sonar-gate@v1
```

Inputs: `sha`, `pull-request` (both of the pull request of the event), `check-name`
(`SonarCloud Code Analysis`), `app` (`sonarqubecloud`), `project` (the key: the name of the repository
with an underscore for the slash, if empty), `host`, `attempts` (40) and `interval` (30 seconds).
