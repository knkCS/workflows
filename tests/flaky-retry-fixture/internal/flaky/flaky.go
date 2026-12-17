// Package flaky makes a test fail on its first run in a job and pass on every
// later one: the shape of a known flake, for go-service-ci's flaky retry
// (docs/flaky-tests.md). The self-test's `flaky-listed-suite` and
// `flaky-unlisted-suite` run it through the workflow's Test step.
//
// The state is a marker file, because the retry is a second `go test`
// process: nothing in memory survives. It lives in RUNNER_TEMP, which the
// runner empties at the start and end of every job, so each job (and each
// re-run attempt of one) starts with a first run that fails. FLAKY_FIXTURE_DIR
// overrides it for tests/flaky-retry-fixture/run.sh. With neither set (a
// developer's plain `go test ./...`), the test skips rather than leave a
// marker in a directory nobody empties.
package flaky

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// FailFirstRun fails t when no marker for name exists yet, and leaves one.
func FailFirstRun(t *testing.T, name string) {
	t.Helper()
	dir := os.Getenv("FLAKY_FIXTURE_DIR")
	if dir == "" {
		dir = os.Getenv("RUNNER_TEMP")
	}
	if dir == "" {
		t.Skip("neither FLAKY_FIXTURE_DIR nor RUNNER_TEMP is set: no place for the first-run marker")
	}
	marker := filepath.Join(dir, "flaky-fixture-"+strings.ReplaceAll(name, "/", "_"))
	if _, err := os.Stat(marker); err == nil {
		t.Logf("marker %s exists: a later run, passing", marker)
		return
	}
	if err := os.WriteFile(marker, nil, 0o644); err != nil {
		t.Fatalf("write marker: %v", err)
	}
	t.Errorf("first run in this job: failing on purpose, as a known flake would (marker %s)", marker)
}
