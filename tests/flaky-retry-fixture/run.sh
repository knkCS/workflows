#!/usr/bin/env bash
#
# End-to-end test of go-service-ci's flaky retry, with a real `go` on a real
# flaky test (docs/flaky-tests.md):
#
# - the fixture module here, whose `TestFlaky` fails on its first run and
#   passes on its second (internal/flaky), in two packages: `listed`, which
#   this repository's own .github/flaky-tests.txt lists, and `unlisted`, which
#   it does not;
# - scripts/go-test-log.jq, the filter the Test step pipes `go test -json`
#   through so that its log reads as plain `go test` does;
# - scripts/flaky-retry.sh, handed the JSON, the list and the flags, as the
#   Test step hands them.
#
# tests/flaky-retry/run.sh pins the retry's every rule with a stub `go`; this
# proves the pieces fit with the real one, and it is the local counterpart of
# the self-test's `flaky-listed-suite` and `flaky-unlisted-suite`, which run
# the same fixture through the workflow itself.
#
# Requires: bash, go (with cgo, for -race), jq.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
RETRY="$REPO_ROOT/scripts/flaky-retry.sh"
LOG_JQ="$REPO_ROOT/scripts/go-test-log.jq"
LIST="$REPO_ROOT/.github/flaky-tests.txt"
MOD=example.com/selftest/flakyretry

command -v go >/dev/null || { echo "FATAL: go not on PATH" >&2; exit 2; }
command -v jq >/dev/null || { echo "FATAL: jq not on PATH" >&2; exit 2; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/flaky-retry-fixture.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
# The step's own flags, as go-service-ci passes them by default.
FLAGS=(-race -cover -timeout 30m)

failures=0
pass() { printf '  ok    %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }

# has NAME TEXT OUT / lacks NAME TEXT OUT
has() { grep -qF -- "$2" <<<"$3" || { fail "$1: output lacks '$2'"; sed 's/^/        /' <<<"$3"; return 1; }; }
lacks() { ! grep -qF -- "$2" <<<"$3" || { fail "$1: output has '$2'"; sed 's/^/        /' <<<"$3"; return 1; }; }

# step PKG: what the Test step does in PKG's directory, on a fresh job (an
# empty marker directory). Sets $code (go test's), $log (what the step's log
# shows of the run) and $json (the file handed to the retry).
step() {
  local pkg=$1
  export FLAKY_FIXTURE_DIR="$WORK/marker-$pkg"
  rm -rf "$FLAKY_FIXTURE_DIR"; mkdir -p "$FLAKY_FIXTURE_DIR"
  json="$WORK/$pkg.json"
  code=0
  log=$(cd "$HERE/$pkg" && go test -json "${FLAGS[@]}" ./... | tee "$json" | jq -nrRj -f "$LOG_JQ"; exit "${PIPESTATUS[0]}") || code=$?
}

# retry PKG: the retry, as the Test step runs it after a failure. Sets $rcode
# and $rout.
retry() {
  rcode=0
  rout=$(cd "$HERE/$1" && bash "$RETRY" --json "$json" --list "$LIST" -- "${FLAGS[@]}" 2>&1) || rcode=$?
}

echo "listed (the self-test's flaky-listed-suite):"
step listed
n="first run fails"
[ "$code" -ne 0 ] && pass "$n" || fail "$n: go test exited $code"
n="the log reads as plain go test: the failed test, no passed one, no === lines"
has "$n" "--- FAIL: TestFlaky" "$log" && has "$n" "failing on purpose" "$log" \
  && has "$n" "FAIL	$MOD/listed" "$log" \
  && lacks "$n" "TestStable" "$log" && lacks "$n" "=== RUN" "$log" && lacks "$n" '"Action"' "$log" \
  && pass "$n"
retry listed
n="retried once, passes with a warning naming the test and its issue"
if [ "$rcode" -eq 0 ]; then
  has "$n" "-run '^(TestFlaky)\$' $MOD/listed" "$rout" \
    && has "$n" "::warning::flaky retry: $MOD/listed TestFlaky failed and passed on its retry; known flake, see knkCS/workflows#118" "$rout" \
    && pass "$n"
else
  fail "$n: retry exited $rcode"; sed 's/^/        /' <<<"$rout"
fi

echo
echo "unlisted (the self-test's flaky-unlisted-suite):"
step unlisted
n="first run fails"
[ "$code" -ne 0 ] && pass "$n" || fail "$n: go test exited $code"
retry unlisted
n="not retried, fails naming the unlisted test"
if [ "$rcode" -eq 1 ]; then
  has "$n" "not listed in $LIST: $MOD/unlisted TestFlaky" "$rout" && lacks "$n" "::warning::" "$rout" \
    && lacks "$n" "-run " "$rout" && pass "$n"
else
  fail "$n: retry exited $rcode, want 1"; sed 's/^/        /' <<<"$rout"
fi

echo
echo "the log of a passing run:"
# A second run in the same "job": the marker exists, everything passes. The
# log must be what plain `go test` prints, one `ok` line per package with
# its coverage, and nothing else.
export FLAKY_FIXTURE_DIR="$WORK/marker-listed"
code=0
log=$(cd "$HERE/listed" && go test -json "${FLAGS[@]}" ./... | jq -nrRj -f "$LOG_JQ"; exit "${PIPESTATUS[0]}") || code=$?
n="one ok line with coverage, nothing else"
if [ "$code" -eq 0 ] && [ "$(wc -l <<<"$log" | tr -d ' ')" = 1 ] \
  && grep -qE "^ok  	$MOD/listed	.*coverage: 100.0% of statements$" <<<"$log"; then
  pass "$n"
else
  fail "$n: exit $code"; sed 's/^/        /' <<<"$log"
fi

echo
echo "the log filter alone:"
n="a line that is not JSON (go's stderr, a build error) is passed through"
out=$(printf '%s\n' 'go: downloading example.com/x v1.0.0' '{"Action":"build-output","ImportPath":"p","Output":"p/x.go:1:1: undefined: y\n"}' \
  | jq -nrRj -f "$LOG_JQ")
has "$n" "go: downloading example.com/x v1.0.0" "$out" && has "$n" "undefined: y" "$out" && pass "$n"
n="a test that never finished is printed when its package fails (a timeout's stack dump)"
out=$(printf '%s\n' \
  '{"Action":"run","Package":"p","Test":"TestHang"}' \
  '{"Action":"output","Package":"p","Test":"TestHang","Output":"=== RUN   TestHang\n"}' \
  '{"Action":"output","Package":"p","Test":"TestHang","Output":"panic: test timed out after 1s\n"}' \
  '{"Action":"output","Package":"p","Output":"FAIL\tp\t1.0s\n"}' \
  '{"Action":"fail","Package":"p"}' | jq -nrRj -f "$LOG_JQ")
has "$n" "panic: test timed out after 1s" "$out" && has "$n" "FAIL	p" "$out" && lacks "$n" "=== RUN" "$out" && pass "$n"
n="a skipped package (no test files) keeps its line"
out=$(printf '%s\n' \
  '{"Action":"output","Package":"p","Output":"?   \tp\t[no test files]\n"}' \
  '{"Action":"skip","Package":"p"}' | jq -nrRj -f "$LOG_JQ")
has "$n" "[no test files]" "$out" && pass "$n"

echo
if [ "$failures" -gt 0 ]; then
  echo "$failures case(s) failed"
  exit 1
fi
echo "all cases passed"
