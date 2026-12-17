# Known flaky Go tests: `.github/flaky-tests.txt`

A Go repository on `go-service-ci` can list the tests it knows to be flaky in
`.github/flaky-tests.txt`. When the Test step fails and **every** failed test
is on that list, those tests alone are run once more in the same job; if they
pass, `ci / go` passes, with a warning per retried test. A flake then costs
seconds instead of a rerun of the whole suite (knkCS/agent-control-plane#1845).

The retry is [`scripts/flaky-retry.sh`](../scripts/flaky-retry.sh), whose
header holds the reasoning; its fixture tests are
[`tests/flaky-retry/run.sh`](../tests/flaky-retry/run.sh).

> **Not wired yet.** The script exists, but `go-service-ci`'s Test step does
> not call it until the wiring lands (a change to the workflow). Until then a
> list changes nothing.

## Without the file, nothing changes

The list is opt-in. A repository without `.github/flaky-tests.txt` (or with
one that lists nothing) gets the Test step as before: a failed test fails the
job, with no retry.

The file lives outside `.github/workflows/` on purpose: an agent can add or
remove a flake as an ordinary change, which it cannot do to a workflow file.

## The format

One test per line, three fields separated by blanks:

```text
# Known flaky tests: <package> <TestName> <owner/name#number>
# Remove a line when its issue fixes the test.

github.com/knkCS/agent-control-plane/internal/dockerproxy TestEgressAllowed knkCS/agent-control-plane#1826
```

- **`<package>`**: the test's package by its import path, exactly as
  `go test -json` reports it (its `Package` field), not a `./` path.
- **`<TestName>`**: a top-level test function, `TestSomething`. Not a subtest
  (`TestA/case`): a failed subtest fails its top-level test too, and that is
  the name the list carries and the retry runs, whole.
- **`<owner/name#number>`**: the issue that describes the flake. Every line
  needs one, so a flake is always somebody's open work, and the warning names
  it.
- Blank lines and lines starting with `#` (after optional blanks) are ignored.
  A comment after the fields is not allowed, since the issue holds a `#`.

A line that does not fit (two or four fields, a test name with a `/` or a
`|`, an issue without `#number`) is an error that names the line, and the
step fails: a typo in the list must not quietly turn the retry off, or widen
what it selects.

## What is retried

Only when all of these hold:

- the Test step failed with **failed tests**, and
- **every** failed test (by package and top-level name) is on the list.

Then each failed test is run **once**, per package, with the step's own flags
(`-race`, `-cover`, `-timeout`):

```sh
go test -race -cover -timeout 30m -run '^(TestA|TestB)$' example.com/svc/internal/a
go test -race -cover -timeout 30m -run '^(TestC)$'       example.com/svc/internal/b
```

The step's flags are reused as they are, so they are the ones that mean the
same for a narrower run (`-race`, `-cover`, `-timeout`, `-tags`); the retry is
never handed `-json`, `-run`, `-count` or an output file like `-coverprofile`.

When every retry passes, the step passes and prints a `::warning::` per
retried test naming it and its issue, so flakes stay visible on the run. When
a retry fails, the step fails with the retry's output: a broken test is not
passed as a flake.

## What never is

- **An unlisted failure, and every failure beside it.** One failed test that
  is not on the list, and nothing is retried: a new failure never rides along
  with a known flake.
- **A failure that is not a failed test**: a build failure, a vet failure, a
  package that failed outside its tests (TestMain, a data race reported after
  the tests, `os.Exit`).
- **A panic or a timeout**, even of a listed test. Either kills the test
  binary, so the tests after it never ran; retrying only the failed one would
  pass a package whose other tests nobody saw. A test that started and never
  finished is the same case.
- **A second retry.** A listed test that fails its retry fails the step.
- **Anything but Go tests**: UI and other suites are not retried.

In each of these cases the step fails as before, prints the failed tests'
output, and says why it did not retry.
