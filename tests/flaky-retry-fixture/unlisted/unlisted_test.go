package unlisted

import (
	"testing"

	"example.com/selftest/flakyretry/internal/flaky"
)

// TestStable always passes: its output must not reach the Test step's log,
// just as `go test` without -v leaves a passing test out.
func TestStable(t *testing.T) {
	t.Log("TestStable ran")
	if Answer() != 42 {
		t.Fatal("Answer() != 42")
	}
}

// TestFlaky fails on its first run in a job and passes on its retry.
func TestFlaky(t *testing.T) {
	flaky.FailFirstRun(t, "unlisted")
}
