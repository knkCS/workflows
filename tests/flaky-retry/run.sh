#!/usr/bin/env bash
#
# Fixture self-test for scripts/flaky-retry.sh, the retry of known flaky Go
# tests for go-service-ci's Test step (docs/flaky-tests.md).
#
# A retry that is too eager does not fail loudly: it turns a real failure
# green. So every way the script must NOT retry is pinned here by a case (no
# list, an unlisted failure, a mix, a build failure, a panic or timeout, a
# package that failed outside its tests), beside the one way it must: every
# failed test listed, retried once, alone, with the step's flags.
#
# Hermetic and fast: `go` is a stub on PATH that records each call and fails
# for the packages named in GO_FAIL_PKGS, so a case states what the retry
# would do instead of needing a test that is really flaky. The JSON fixtures
# under fixtures/ have the shape `go test -json` writes (cut to the events the
# script reads); the panic and timeout ones follow the `panic: ` lines go
# prints for them.
#
# Requires: bash, jq.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
RETRY="$REPO_ROOT/scripts/flaky-retry.sh"
FX="$HERE/fixtures"

command -v jq >/dev/null || { echo "FATAL: jq not on PATH" >&2; exit 2; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/flaky-retry.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin"
cat >"$WORK/bin/go" <<'EOF'
#!/usr/bin/env bash
# Stub go: one line per call in $GO_LOG, each argument quoted as the shell
# would need it; exit 1 when the last argument (the package) is in
# $GO_FAIL_PKGS.
printf '%q ' go "$@" | sed 's/ $//' >>"$GO_LOG"; echo >>"$GO_LOG"
echo "stub go: $*"
for p in ${GO_FAIL_PKGS:-}; do
  if [ "${!#}" = "$p" ]; then echo "--- FAIL: retried test failed again"; exit 1; fi
done
exit 0
EOF
chmod +x "$WORK/bin/go"
export PATH="$WORK/bin:$PATH"

A=example.com/svc/internal/a
B=example.com/svc/internal/b

failures=0
pass() { printf '  ok    %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }

# retry NAME WANT_EXIT WANT_CALLS JSON LIST [CHECKS...] [-- GO_TEST_FLAGS...]
# Runs the script on fixtures/JSON and fixtures/LIST (a missing name is a
# missing file) and checks its exit code and the go calls it made: WANT_CALLS
# is the stub's log, one call per line ("" = no retry at all). Each CHECK is
# `+TEXT` (the output must contain TEXT) or `-TEXT` (it must not).
retry() {
  local name=$1 want=$2 calls=$3 json=$4 list=$5 out code=0 got
  shift 5
  local checks=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do checks+=("$1"); shift; done
  [ $# -gt 0 ] && shift
  export GO_LOG="$WORK/go.log"
  : >"$GO_LOG"
  out=$(bash "$RETRY" --json "$FX/$json" --list "$FX/$list" -- "$@" 2>&1) || code=$?
  got=$(cat "$GO_LOG")
  if [ "$code" != "$want" ]; then
    fail "$name: want exit $want, got $code"; printf '%s\n' "$out" | sed 's/^/        /'; return
  fi
  if [ "$got" != "$calls" ]; then
    fail "$name: go calls differ"
    printf '        want: %s\n' "${calls:-<none>}"; printf '        got:  %s\n' "${got:-<none>}"
    return
  fi
  local c
  for c in ${checks[@]+"${checks[@]}"}; do
    case $c in
      +*) grep -qF -- "${c#+}" <<<"$out" || { fail "$name: output lacks '${c#+}'"; printf '%s\n' "$out" | sed 's/^/        /'; return; } ;;
      -*) ! grep -qF -- "${c#-}" <<<"$out" || { fail "$name: output has '${c#-}'"; printf '%s\n' "$out" | sed 's/^/        /'; return; } ;;
    esac
  done
  pass "$name -> exit $code"
}

FLAGS=(-race -cover -timeout 30m)

echo "retried:"
GO_FAIL_PKGS="" retry "listed failure passes its retry" 0 \
  "go test -race -cover -timeout 30m -run \\^\\(TestFlaky\\)\\$ $A" \
  listed.json list.txt \
  "+::warning::flaky retry: $A TestFlaky failed and passed on its retry; known flake, see knkCS/agent-control-plane#1826" \
  -- "${FLAGS[@]}"
GO_FAIL_PKGS="" retry "two packages: -run '^(A|B)\$' per package, original flags" 0 \
  "go test -race -cover -timeout 30m -run \\^\\(TestFlaky\\|TestOther\\)\\$ $A
go test -race -cover -timeout 30m -run \\^\\(TestRace\\)\\$ $B" \
  two-packages.json list.txt \
  "+go test -race -cover -timeout 30m -run '^(TestFlaky|TestOther)\$' $A" \
  "+::warning::flaky retry: $A TestOther failed and passed on its retry; known flake, see knkCS/svc#12" \
  "+::warning::flaky retry: $B TestRace failed and passed on its retry; known flake, see knkCS/svc#13" \
  -- "${FLAGS[@]}"
GO_FAIL_PKGS="" retry "no flags" 0 "go test -run \\^\\(TestFlaky\\)\\$ $A" listed.json list.txt
GO_FAIL_PKGS="" retry "non-JSON lines in the output are skipped" 0 \
  "go test -run \\^\\(TestFlaky\\)\\$ $A" listed-with-noise.json list.txt
GO_FAIL_PKGS="" retry "CRLF list" 0 "go test -run \\^\\(TestFlaky\\)\\$ $A" listed.json list-crlf.txt

echo
echo "retried, failed again:"
GO_FAIL_PKGS="$A" retry "listed failure fails its retry" 1 \
  "go test -race -cover -timeout 30m -run \\^\\(TestFlaky\\)\\$ $A" \
  listed.json list.txt "+retried test failed again" "+failed its retry too" "-::warning::" \
  -- "${FLAGS[@]}"
GO_FAIL_PKGS="$A" retry "one of two packages fails its retry: both still retried" 1 \
  "go test -run \\^\\(TestFlaky\\|TestOther\\)\\$ $A
go test -run \\^\\(TestRace\\)\\$ $B" \
  two-packages.json list.txt "-::warning::"

echo
echo "not retried:"
retry "no list file" 1 "" listed.json no-such-list.txt \
  "+--- FAIL: TestFlaky" "+not retried: no test is listed"
retry "list with comments only" 1 "" listed.json list-empty.txt "+no test is listed"
retry "unlisted failure" 1 "" unlisted.json list.txt \
  "+a real failure" "+not listed in $FX/list.txt: $A TestNew" "+  $A TestNew"
retry "mix of listed and unlisted" 1 "" mix.json list.txt \
  "+not listed in $FX/list.txt: $A TestNew" "-, $A TestFlaky" "-TestNew, " "-::warning::"
retry "build failure, no failed test" 1 "" build-failure.json list.txt \
  "+undefined: x" "+failed to build" "+failed without a failed test"
retry "timeout: a test that never finished" 1 "" timeout.json list.txt \
  "+panic: test timed out after 30m0s" "+panicked or timed out" "+started but never finished"
retry "panic in a listed test" 1 "" panic.json list.txt "+panicked or timed out"
retry "a paused test that never finished" 1 "" unfinished.json list.txt \
  "+$A TestParallel started but never finished"
retry "package failed outside its tests" 1 "" package-only.json list.txt \
  "+failed without a failed test" "+DATA RACE"
retry "empty JSON" 1 "" empty.json list.txt "+no failed test"
retry "no JSON file" 1 "" no-such.json list.txt "+no go test output"

echo
echo "malformed list:"
retry "malformed lines are errors, each named" 2 "" listed.json list-malformed.txt \
  "+malformed line 3 of $FX/list-malformed.txt: '$A TestOther'" \
  "+malformed line 4 of $FX/list-malformed.txt: '$A TestRace/sub knkCS/svc#13'" \
  "-malformed line 2"

echo
if [ "$failures" -gt 0 ]; then
  echo "FAIL: $failures case(s)"
  exit 1
fi
echo "PASS: flaky retry"
