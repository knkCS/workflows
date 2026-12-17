# go-test-log.jq: render `go test -json` as plain `go test` would have
# printed it, for go-service-ci's Test step (docs/flaky-tests.md).
#
#   go test -json FLAGS ./... | tee go-test.json | jq -nrRj -f go-test-log.jq
#
# Why: a caller with a `.github/flaky-tests.txt` has its Test step run
# `go test -json`, because the flaky retry (scripts/flaky-retry.sh) needs to
# know which tests failed. But -json implies -v: every test's `=== RUN`, its
# logs and its `--- PASS` would land in the log, thousands of lines for a
# real suite, and the failure would be hard to find. This filter gives the log
# back its old shape:
#
# - a passed or skipped test prints nothing; a failed test prints its output
#   when it ends, without the `=== RUN/PAUSE/CONT/NAME` framing lines;
# - a package prints its own lines when it ends: a passed one only its
#   `ok  pkg  0.1s  coverage: ...` (or `?  pkg  [no test files]`) line, a
#   failed one all of them (`FAIL`, `coverage:`, `FAIL pkg`), and first the
#   output of every test of it that never ended, since that is where a
#   timeout's or a panic's stack dump is;
# - build errors (`build-output`) and lines that are not JSON (go's stderr,
#   should it be piped in) are printed as they come.
#
# Output is buffered per test and per package because packages run in
# parallel and their events interleave; at its end a package's lines come out
# together, as `go test` prints them. Plain jq (-n -R: one raw line at a
# time, so a non-JSON line is not an error), no new tool. The buffers hold
# only the output of tests still running and of packages not yet done.

def framing: test("^=== (RUN|PAUSE|CONT|NAME) ");

# A package's own lines worth printing once it passed: what plain `go test`
# prints for it, without `-json`'s extra `PASS` and bare `coverage:` lines.
def passed_lines: map(select((test("^PASS\n?$") or test("^coverage: ")) | not));

foreach (inputs
         | . as $line
         | ((fromjson? | select(type == "object")) // {Raw: $line})) as $e (
  {tests: {}, pkgs: {}, out: []};
  .out = []
  | ($e.Package // "") as $p
  | ($e.Test // "") as $t
  | if $e.Raw != null then
      .out = [$e.Raw + "\n"]
    elif $e.Action == "build-output" then
      .out = [$e.Output // ""]
    elif $e.Action == "output" and $t != "" then
      .tests[$p][$t] += [$e.Output // ""]
    elif $e.Action == "output" then
      .pkgs[$p] += [$e.Output // ""]
    elif ($e.Action == "pass" or $e.Action == "skip") and $t != "" then
      del(.tests[$p][$t])
    elif $e.Action == "fail" and $t != "" then
      .out = ((.tests[$p][$t] // []) | map(select(framing | not)))
      | del(.tests[$p][$t])
    elif $e.Action == "pass" or $e.Action == "skip" then
      .out = ((.pkgs[$p] // []) | passed_lines)
      | del(.tests[$p]) | del(.pkgs[$p])
    elif $e.Action == "fail" then
      .out = ([(.tests[$p] // {})[][]] + (.pkgs[$p] // []) | map(select(framing | not)))
      | del(.tests[$p]) | del(.pkgs[$p])
    else . end;
  .out[]
)
