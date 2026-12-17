# Retry a known flaky test once

As a maintainer of a Go repository on the shared CI workflow, I want a test I listed as a known flake retried once in the same job, so that a flake does not cost a full rerun.

## Context

A Caller of `go-service-ci.yml` can list the Go tests it knows to be flaky in `.github/flaky-tests.txt`, outside `.github/workflows/` so that an agent can change it as an ordinary change. When the PR suite's Test step fails and every failed test is on the list, the step runs those tests alone once more, with its own flags, and takes the retry's verdict. Only failed tests are ever retried: a build failure, a panic or a timeout, and a package that failed outside its tests fail the step as before. A Caller without the file is not affected. The format and the rules are in `docs/flaky-tests.md`; the retry is `scripts/flaky-retry.sh`.

## Acceptance Criteria

1. When the Test step of `go-service-ci.yml` fails and every failed test is listed in the repository's `.github/flaky-tests.txt`, those tests alone are run once more in the same job; when they pass, `ci / go` passes, with a warning naming each retried test and the issue its line gives.
2. When any failed test is not listed, `ci / go` fails as before, without a retry.
3. When a listed test fails its retry too, `ci / go` fails.
4. A repository without `.github/flaky-tests.txt` gets the Test step as before.
5. The file's format (one test per line: its package, its name and the issue describing the flake; comments with `#`) is documented in knkCS/workflows.

## Evidence

Checked at commit `0d70a83d79edf45cf40e37ba3ccfa008bfcbd0de`. The Test step's `run:` script was taken unchanged from `.github/workflows/go-service-ci.yml` and run with `bash -eo pipefail` (the runner's `shell: bash`), with `TEST_COVER=true` and `TEST_TIMEOUT=30m`, in scratch Go modules under `$TMPDIR`. Their `TestFlaky` fails on its first run and passes after that, and `TestBroken` always fails. `scripts/` was placed where the step's fetch puts it (`.knkcs-workflows/scripts`). The step's exit code is the job's: `continue-on-error` is set only by the test-only `test-soft-fail` input. `bash tests/flaky-retry/run.sh` (19 cases, stub `go`) and `bash tests/flaky-retry-fixture/run.sh` (real `go` on the fixture module) both passed.

- AC1: The list names `example.com/v/flakya TestFlaky knkCS/agent-control-plane#1826`, and the first run fails `TestFlaky`. The step printed `flaky retry: go test -race -cover -timeout 30m -run '^(TestFlaky)$' example.com/v/flakya`, then `ok`, then `::warning::flaky retry: example.com/v/flakya TestFlaky failed and passed on its retry; known flake, see knkCS/agent-control-plane#1826`, and exited 0. `TestStable`, which passed, was not rerun. With two packages, both listed with different issues, each package got its own `-run` retry and its own warning naming its issue (`owner/repo#1`, `owner/repo#2`), and the step exited 0. `tests/flaky-retry-fixture/run.sh` showed the same with real `go`.
- AC2: Two failing packages, with only `flakya` listed. The step printed no `flaky retry: go test` line, listed the failed tests and printed `::error::flaky retry: not retried: not listed in …/.github/flaky-tests.txt: example.com/v/flakyb TestFlaky`. It exited 1. `tests/flaky-retry/run.sh` passed its "unlisted failure" and "mix of listed and unlisted" cases (exit 1).
- AC3: `example.com/v/broken TestBroken` is listed and always fails. The step retried it once with `-run '^(TestBroken)$'`, the retry failed, and the step printed `::error::flaky retry: a listed test failed its retry too; not a flake this time` and exited 1. `tests/flaky-retry/run.sh` passed its "listed failure fails its retry" cases (exit 1).
- AC4: With no `.github/flaky-tests.txt`, the step runs `exec go test -race -cover -timeout 30m ./...`. This has the same flags as the step before the wiring (`git diff b18f8d7 HEAD`: `go test -race ${{ inputs.test-cover && '-cover' || '' }} -timeout ${{ inputs.test-timeout }} ./...`), with no `-json` and no retry. The `Fetch the flaky retry` step only runs when `hashFiles` finds the list. The run printed plain `go test` output (`--- FAIL: TestFlaky`, `FAIL example.com/v/flakya`) and exited 1 with no retry. This repository has no `.github/flaky-tests.txt`, so its other self-test suites use this path.
- AC5: `docs/flaky-tests.md`, under "The format", documents the format: one test per line, `<package> <TestName> <owner/name#number>` (the import path, a top-level test, the issue describing the flake), and blank lines and lines starting with `#` ignored. The script accepted this format: a list with `#` comments and blank lines worked in the AC1 runs. `tests/flaky-retry/run.sh` passed "malformed lines are errors, each named" (exit 2).

## Shaped by

- knkCS/agent-control-plane#1874: created
