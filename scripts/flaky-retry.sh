#!/usr/bin/env bash
#
# Flaky retry: run a failed Go test once more, alone, when the repository
# lists it as a known flake.
#
#   flaky-retry.sh --json FILE --list FILE [-- GO_TEST_FLAGS...]
#
# For go-service-ci's Test step (knkCS/agent-control-plane#1845): the step runs
# `go test -json`, and when that fails it hands this script the JSON it wrote
# (--json), the caller's `.github/flaky-tests.txt` (--list; a missing file is
# fine: it lists nothing) and the flags it ran `go test` with (after `--`). Run
# it in the directory the step ran `go test` in: the retry runs there.
#
# Why: a known flake used to cost a full rerun of the caller's suite (15-20
# minutes for acp, knkCS/agent-control-plane#1828). Retrying the flaky test
# alone costs seconds. But a retry is also a way to turn a real failure green,
# so it is narrow on purpose, and every doubt ends in a red step:
#
# - Only when EVERY failed test is listed. One unlisted failure and nothing is
#   retried: a new failure must never ride along with a known flake.
# - Only when the failure IS failed tests. No failed test at all (a build
#   failure, a vet failure, a JSON file go never wrote to) is no retry. Neither
#   is a package that failed in a way that may have kept other tests from
#   running: a panic or a timeout (both print `panic: `) kills the test binary,
#   so the tests after the failed one never ran, and retrying the failed one
#   alone would pass a package whose other tests nobody saw. A package that
#   failed without a failed test (TestMain, a race reported after the tests,
#   os.Exit in a test) and a test that started but never finished are the same
#   doubt.
# - Exactly once, exactly those tests: `go test FLAGS -run '^(A|B)$' PKG` per
#   package, with the step's own flags (-race, -timeout ...), so the retry
#   tests the same thing under the same conditions.
#
# A subtest's failure fails its parent too; the list names the top-level test
# and the retry runs it whole, because `-run '^(A)$'` selects top-level tests
# and every subtest of one depends on what the parent set up.
#
# Output: on a passed retry, a `::warning::` per retried test naming it and the
# issue its line gives, so flakes stay visible on the run; exit 0. On anything
# else, the failed tests' output (what the step printed before it ran with
# -json) and an `::error::` saying why there was no retry, or the retry's own
# output when it failed; exit 1. A usage error or a malformed list exits 2.
#
# The flags are passed to the retry as they are, so they must be flags that
# mean the same for a narrower run: -race, -cover, -timeout, -tags. Not -json
# (the retry's output is for people), -run (the retry's own -run comes last
# and wins, but the step's would have been ignored), -count, or an output file
# such as -coverprofile (the retry would overwrite the step's).
#
# The list's format is documented in docs/flaky-tests.md. Requires: bash, go,
# jq (preinstalled on the runners; no new tool). Written for bash 3.2 as well,
# so the fixture tests run on a Mac: no mapfile, no associative arrays.
set -euo pipefail

usage() {
  echo "usage: flaky-retry.sh --json FILE --list FILE [-- GO_TEST_FLAGS...]" >&2
  exit 2
}

json_file="" list_file="" list_given=false
while [ $# -gt 0 ]; do
  case $1 in
    --json) [ $# -ge 2 ] || usage; json_file=$2; shift 2 ;;
    --list) [ $# -ge 2 ] || usage; list_file=$2; list_given=true; shift 2 ;;
    --) shift; break ;;
    *) usage ;;
  esac
done
# What is left are the go test flags, kept as an array so a flag's value with
# a space survives. Bash 3.2 (and `set -u`) treat an empty array as unset, so
# the expansion below is guarded with ${go_flags[@]+...}.
go_flags=("$@")
[ -n "$json_file" ] || usage
$list_given || usage
# A JSON file that is missing is a step that failed before go wrote it: a
# failure with no failed test in it, so the step stays red (1), as it would
# for an empty file, not a usage error (2).
if [ ! -r "$json_file" ]; then
  echo "::error::flaky retry: not retried: no go test output at $json_file"
  exit 1
fi

# ---------------------------------------------------------------------------
# The list: `<package> <TestName> <owner/name#number>` per line.
#
# Parsed before anything else, so a malformed line is an error even on a run
# the list would not have saved: a typo must not wait for the day it matters.
# Each field is checked, not just counted, because the test name goes into a
# -run regexp and the issue into a warning: a name with a `|` or a `/` would
# widen or change what the retry selects.
# ---------------------------------------------------------------------------
listed=""   # "<package> <TestName> <issue>" lines, validated
# Regexps in variables: bash 3.2 and 5 then agree on how `=~` reads them.
re_pkg='^[^#[:space:]]+$' re_test='^[A-Za-z_][A-Za-z0-9_]*$'
re_issue='^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#[0-9]+$'
if [ -f "$list_file" ]; then
  n=0 bad=0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line=${line%$'\r'}
    # `read` splits on blanks and drops the leading and trailing ones; `rest`
    # catches a fourth field. Builtins only, no grep or sed per line: the list
    # is read on every failed Test step.
    pkg="" test="" issue="" rest=""
    read -r pkg test issue rest <<<"$line" || true
    # Blank lines and whole-line `#` comments. A trailing comment is not
    # allowed: the issue field itself holds a `#`.
    case $pkg in ''|'#'*) continue ;; esac
    if [ -z "$rest" ] && [[ $pkg =~ $re_pkg ]] && [[ $test =~ $re_test ]] && [[ $issue =~ $re_issue ]]; then
      listed="$listed$pkg $test $issue"$'\n'
    else
      echo "::error file=$list_file,line=$n::flaky retry: malformed line $n of $list_file: '$pkg${test:+ $test}${issue:+ $issue}${rest:+ $rest}' (want '<package> <TestName> <owner/name#number>')"
      bad=$((bad + 1))
    fi
  done <"$list_file"
  [ "$bad" -eq 0 ] || exit 2
fi

# ---------------------------------------------------------------------------
# What failed, from the JSON.
#
# `fromjson?` skips lines that are not JSON: the step may hand over go's
# stderr with its stdout ("go: downloading ..."). Skipping them is safe,
# because what they would add is a failure, and a JSON file without one is
# never retried.
#
# Two answers, one line each:
#   test <package> <TopLevelTest>   a failed test (subtests folded into their
#                                   top-level test, de-duplicated)
#   block <reason>                  a failure that rules a retry out
# ---------------------------------------------------------------------------
verdict=$(jq -nrR '
  [inputs | fromjson? | select(type == "object")] as $ev
  | ($ev | map(select(.Action == "fail" and (.Test // "") != ""))
         | map({p: .Package, t: (.Test | split("/")[0])}) | unique) as $tests
  | ($ev | map(select(.Action == "fail" and (.Test // "") == "") | .Package)
         | unique) as $pkgs
  | [ $tests[] | "test \(.p) \(.t)" ],
    [ $ev[] | select(.Action == "build-fail")
      | "block \(.ImportPath // "a package") failed to build" ],
    [ $pkgs[] as $p
      | if ($tests | map(select(.p == $p)) | length) == 0
        then "block \($p) failed without a failed test" else empty end ],
    [ $pkgs[] as $p
      | if any($ev[]; .Package == $p and (.Output // "" | test("(^|\n)panic: ")))
        then "block \($p) panicked or timed out, so its later tests never ran"
        else empty end ],
    [ $ev | map(select((.Test // "") != "")) | group_by([.Package, .Test])[]
      | select(any(.[]; .Action == "run")
               and (any(.[]; .Action == "pass" or .Action == "fail" or .Action == "skip") | not))
      | "block \(.[0].Package) \(.[0].Test) started but never finished" ]
  | .[]
' "$json_file") || { echo "::error::flaky retry: could not read $json_file"; exit 1; }

failed=$(printf '%s\n' "$verdict" | sed -n 's/^test //p')
blocks=$(printf '%s\n' "$verdict" | sed -n 's/^block //p')

# The failed tests' own output, as go test printed it before the step ran with
# -json: in a failed package, the lines of every test that did not pass or skip
# (a failed one, and one that never finished: a timeout's stack dump is
# attributed to the test that was running) and the lines outside any test
# (`FAIL pkg`), plus build errors, in the order go wrote them. Printed whenever
# the step stays red, so no failure goes unexplained.
print_failures() {
  jq -nrR '
    [inputs | fromjson? | select(type == "object")] as $ev
    | ($ev | map(select(.Action == "pass" or .Action == "skip")
                 | select((.Test // "") != "") | "\(.Package) \(.Test)")) as $ok
    | ($ev | map(select(.Action == "fail" and (.Test // "") == "") | .Package)) as $fp
    | $ev[]
    | select(
        (.Action == "build-output")
        or (.Action == "output"
            and (.Package as $p | any($fp[]; . == $p))
            and ((.Test // "") == ""
                 or ("\(.Package) \(.Test)" as $k | any($ok[]; . == $k) | not))))
    | .Output // empty
  ' "$json_file" || true
  if [ -n "$failed" ]; then
    echo "failed tests:"
    printf '%s\n' "$failed" | sed 's/^/  /'
  fi
}

no_retry() {
  print_failures
  echo "::error::flaky retry: not retried: $1"
  exit 1
}

if [ -n "$blocks" ]; then
  # Every reason, not just the first: whoever reads the log should not fix one
  # and meet the next on the following run.
  print_failures
  while IFS= read -r reason; do
    echo "::error::flaky retry: not retried: $reason"
  done <<<"$blocks"
  exit 1
fi
[ -n "$failed" ] || no_retry "no failed test in the go test output (a build failure, a timeout, or no JSON)"
[ -n "$listed" ] || no_retry "no test is listed in ${list_file} (it is missing or lists none)"

# Every failed test must be listed; collect the ones that are not, all of them.
unlisted=""
while IFS=' ' read -r pkg test; do
  if ! printf '%s' "$listed" | awk -v p="$pkg" -v t="$test" '$1 == p && $2 == t { f = 1 } END { exit !f }'; then
    unlisted="$unlisted, $pkg $test"
  fi
done <<<"$failed"
[ -z "$unlisted" ] || no_retry "not listed in ${list_file}: ${unlisted#, }"

# ---------------------------------------------------------------------------
# The retry: once, per package, exactly the failed tests. Every package is
# retried even after one fails, so the log shows the whole picture at once.
# ---------------------------------------------------------------------------
retry_failed=false
# A `while read` over the packages rather than `for pkg in $(...)`, so an
# import path is never word-split or globbed. go's stdin is /dev/null: it must
# not read the package list this loop is reading.
while IFS= read -r pkg; do
  names=$(printf '%s\n' "$failed" | awk -v p="$pkg" '$1 == p { print $2 }' | paste -sd'|' -)
  pattern="^($names)\$"
  echo "flaky retry: go test ${go_flags[*]+${go_flags[*]} }-run '$pattern' $pkg"
  if ! go test ${go_flags[@]+"${go_flags[@]}"} -run "$pattern" "$pkg" </dev/null; then
    retry_failed=true
  fi
done < <(printf '%s\n' "$failed" | awk '!seen[$1]++ { print $1 }')

if $retry_failed; then
  echo "::error::flaky retry: a listed test failed its retry too; not a flake this time, see the output above"
  exit 1
fi

while IFS=' ' read -r pkg test; do
  issue=$(printf '%s' "$listed" | awk -v p="$pkg" -v t="$test" '$1 == p && $2 == t { print $3; exit }')
  echo "::warning::flaky retry: $pkg $test failed and passed on its retry; known flake, see $issue"
done <<<"$failed"
