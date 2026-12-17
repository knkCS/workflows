# knkcs/workflows

Public home for the knk organizations' **reusable GitHub Actions workflows** and
**composite actions**, shared across the `knkcs` and `knkcms` orgs. Public so that
repos in either org can reference them on the GitHub free tier (private
cross-org reuse requires Enterprise).

These workflows contain **no secrets** — callers pass tokens (e.g. `CI_TOKEN`)
via `secrets:` at call time.

**Adopting this repo?** Start with the adoption guide,
[`docs/adopting.md`](docs/adopting.md): copy the caller templates for your
publish model from [`templates/`](templates/), set up `CI_TOKEN`, and audit
the repo against its anti-pattern checklist. It also holds the adoption status
of every caller in both orgs.

## Caller templates (`templates/`)

Ready-to-copy caller workflows, one wiring per publish model — triggers,
concurrency, which reusable workflows to call and in what order. Not run in
this repo; linted and checked by its self-test.

| Template | Copy to | What it wires |
|---|---|---|
| `pr.yml` | `.github/workflows/ci.yml` | The PR suite (both publish models), its conventional-commit lint included |
| `commitlint.yml` | `.github/workflows/commitlint.yml` | Conventional-commit linting, for a repo **without** a PR suite |
| `release/main.yml` | `.github/workflows/main.yml` | Release model: merge check → release-please → `publish-image-chart` / `publish-ui` |
| `staging-image/main.yml` | `.github/workflows/main.yml` | Staging image model: merge check → `staging-image.yml` on every push to `main` |

## Reusable workflows (`.github/workflows/`)

| Workflow | Purpose |
|---|---|
| `go-service-ci.yml` | Go service CI (vet, test, lint, conventional-commit lint) |
| `commitlint.yml` | Conventional-commit linting, for a repo without a `go-service-ci` PR suite |
| `release-please.yml` | release-please PR + release automation |
| `publish-image-chart.yml` | Build+push image and Helm chart to GHCR |
| `staging-image.yml` | Publish a **staging image** (commit SHA + `latest`) and chart, and point the deploy repo's staging values at it |
| `publish-ui.yml` | Publish a UI npm package to a configurable registry (public npm or GitHub Packages) |
| `argocd-rendering-check.yml` | Render a deploy repo's ArgoCD Applications with their real value files and schema-validate the output |

`self-test.yml` is not reusable: it is this repo's own CI. On every PR that
touches a workflow, a caller template, a script or a test it runs actionlint
over every workflow and every caller template under `templates/` (configured by
`.github/actionlint.yaml`), `tests/caller-templates/run.sh` (every template
pins `@v1`, passes only inputs and secrets the called workflow declares,
grants every permission the called workflow asks for, cancels on PRs only,
and gates `main` on the merge check),
`tests/workflow-timeouts/run.sh` (every job declares the agreed timeout), and
each engine script's fixture
self-test (`tests/rendering-check/run.sh`, `tests/change-areas/run.sh`,
`tests/commit-lint/run.sh`, `tests/staging-tag/run.sh`, and the flaky
retry's `tests/flaky-retry/run.sh` in the `flaky-retry` job). The
`flaky-retry-fixture` job runs the flaky retry end to end with the real `go`
on the fixture module in `tests/flaky-retry-fixture/` (`run.sh`). It
also calls `go-service-ci.yml` from the PR's own commit with five fixed change
sets — docs-only, Go-only (in both test modes), UI-only and image-only — against the
fixtures in `tests/go-service-ci/`, and checks that each ran exactly the jobs
its change areas need. Three more calls run the merge check: green on clean
fixtures with no test run, no service container and no image build, and failing on a
Go compile error and on a UI type error (read back from the workflow's
`*-outcome` outputs, with the test-only `test-soft-fail` keeping the run
green). Every PR-suite call lints the PR's own commit messages, which must
pass, and one more lints a fixed bad commit (test-only `test-commits`), which
must fail. Two more calls run that fixture module's flaky test, which fails
on its first run in a job and passes on its second, through the Test step
with a fixture list (test-only `test-flaky-list`):
`flaky-listed-suite`, where it is listed, must pass with the retry's warning,
and `flaky-unlisted-suite`, where it is not, must fail its Test step (soft,
with `test-soft-fail`). Two calls of `publish-ui.yml`, with the test-only `dry-run`, prove
`npm-github-packages` hands `CI_TOKEN` to `npm ci` and never to `npm publish`,
and that a caller without it is unchanged. The root
`package.json` exists only for the UI fixtures and the `publish-ui` probes.

### Job timeouts

Every job in every shared workflow declares `timeout-minutes`, so a hang costs
minutes rather than GitHub's 6-hour job limit (in September 2026 seven hung
image builds burned ~2,500 minutes that way). Defaults are 40 minutes for Go
tests, 30 per image build leg, 15 for UI, and 10 for everything else. Where a
slow but healthy run is plausible, a caller can raise the timeout with a
`number` input; the other jobs are fixed at 10:

| Workflow | Input | Default | Jobs it bounds |
|---|---|---|---|
| `go-service-ci.yml` | `test-timeout-minutes` | `40` | `go` (also as the merge check) |
| `go-service-ci.yml` | `ui-timeout-minutes` | `15` | `ui` |
| `go-service-ci.yml` | `image-timeout-minutes` | `30` | `image` |
| `publish-image-chart.yml` | `build-timeout-minutes` | `30` | each `build` leg (amd64, arm64) |
| `staging-image.yml` | `build-timeout-minutes` | `30` | each `build` leg of its `publish` call (amd64, arm64) |
| `publish-ui.yml` | `ui-timeout-minutes` | `15` | `publish` |
| `argocd-rendering-check.yml` | `render-timeout-minutes` | `10` | `render` |

Fixed at 10: `go-service-ci`'s `changes` and `ci-ok`, `publish-image-chart`'s
`merge` (also as `staging-image`'s), `staging-image`'s `update-staging`,
`commitlint`, `release-please`. In `go-service-ci`, the `go` job's
40 minutes sits above the 30m `test-timeout` so that `go test`'s own timeout,
with its stack dump, fires first — raise the two together.

### `go-service-ci.yml`: change areas and the suite verdict

Every run starts with a `changes` job that classifies the pull request's changed
files into **change areas** — docs, Go, UI, image — and ends with `ci-ok`, the
**suite verdict**.

- **Each PR runs only the jobs its change areas need.** The `go` job runs
  when the Go area changed, the `ui` job when the UI area did (and a
  `ui-package` is set), the `image` job when the image area did (and
  `image-check` is on). So a UI-only PR skips the Go suite, a Go-only PR skips
  `npm ci`, the UI build and the image build, an image-only PR builds only the
  image, and a docs-only PR runs only `changes` and `ci-ok`, green. (Without
  `image-check`, an image-only PR runs no check but `ci-ok`.)
- **One Go job.** `go` runs every Go check on one runner — ent drift, gofmt,
  vet and helm lint first, so they fail within about a minute, then the
  tests — so Go setup and the module download happen once. Both test modes
  are this job: in `services` mode it also starts the Postgres and Redis
  service containers, in `testcontainers` mode it starts none. (It replaces
  the former `backend`, `test-testcontainers`, `test-services` and `helm`
  jobs.) Your own Go checks run in it too, through `go-extra-checks`
  ([below](#your-own-checks-go-extra-checks-and-repo-checks)).
- **`ci-ok` is the one check to require** in branch protection (where the plan
  allows it — see ADR 0002). It always runs, is red if any job that ran failed
  or was cancelled, and is green when jobs were skipped by change detection. In
  the checks list it appears under the caller's job name, e.g. `ci / ci-ok`.
  Do not require the individual jobs instead: GitHub reports a skipped job to
  branch protection as passing, whether change detection skipped it or a
  failure upstream did, so only `ci-ok` knows which skip was legitimate.
- **The file list comes from the API**, not a checkout, so no deep fetch. A
  renamed file counts under both its old and its new path. A non-PR event
  (push, `workflow_dispatch`) means every area.
- **`changes` lints the commit messages too.** In `pr-suite` mode its last
  step checks every commit of the PR against
  `@commitlint/config-conventional` (commitlint 19, the rule set
  `commitlint.yml` applies; merge commits are ignored, warnings do not fail),
  so a non-conventional message fails `changes` and turns `ci-ok` red — and
  skips the `go`, `ui` and `image` jobs, since the commits must be reworded
  and force-pushed anyway. The commits come from the same compare API as the
  files, so the suite still needs only `contents: read`; should the API ever
  list fewer commits than the PR has, the lint fails rather than check part
  of it. A caller with a PR suite
  therefore has **no `commitlint.yml`** — it would bill a second runner minute
  per PR run for the same lint. The merge check lints nothing (its commits
  were linted on their PR). The lint is `scripts/commit-lint.sh`.
- **Your layout counts.** Everything under `working-directory` and
  `helm-chart` is Go, and everything under `ui-package` is UI — Markdown,
  Dockerfiles and `*.go` files excepted, which keep their own area. So a Go
  module in `go/`, a chart change or a UI package outside `packages/` does not
  run every job.
- **When in doubt, every area.** A file in no known area — a Makefile, a
  workflow, a chart that is not `helm-chart`, anything under `.claude/` —
  turns on every area, as does
  an empty or truncated (300+ files) change set. Change detection can only ever
  run too much, never too little.

What counts as **docs**: `**/*.md`, `docs/**`, `.scratch/**`, licence files (`LICENSE`, `LICENSE.txt`, `LICENSE-MIT`, …), issue
and PR templates under `.github/`, and `.release-please-manifest.json`. Never
docs, whatever the extension: `**/testdata/**`, `**/fixtures/**`,
`**/__fixtures__/**`, and anything matching the `docs-exclude` input — a
whitespace- or newline-separated list of shell globs over the whole path, where
`*` crosses `/`. Use it for Markdown that is really an input to code:

```yaml
    with:
      docs-exclude: |
        prompts/*
        internal/templates/*.md
```

The full rules (Go, UI, image) are in the header of `scripts/change-areas.sh`,
the classifier; its fixture self-test is `tests/change-areas/run.sh`.

### `go-service-ci.yml`: the merge check

`mode: merge-check` turns the workflow into the **merge check** — the light,
compile-level check a caller runs on every `push: main`, instead of the full
PR suite. It exists to catch two individually green PRs that do not compile
together, and it is what a release gates on (see ADR 0002: on knkCS it is the
only safety net).

- **One job, no tests.** The `go` job runs as the merge check, and is the
  only job that runs — no `changes` before it, no `ci-ok` after it (each
  shows as skipped, which is not billed). In the checks list it appears under
  your job's name, e.g. `merge-check / go`, doing ent drift,
  gofmt (each when enabled), vet and helm lint (with `helm-chart`), then, with
  a `ui-package`, `npm ci`, the package build (and `web`'s with
  `frontend-build`) and `tsc --noEmit`. No Test step runs and no service
  container starts, whatever `test-mode` says; neither the `ui` job nor the
  `image` job runs (even with `image-check` on), and
  `ui-lint`/`ui-test` and `go-extra-checks` are PR-suite gates only. The typecheck is its own step
  because a Vite build does not typecheck.
- **Every area, always.** Change areas do not apply: the merge check checks the
  whole tree on every event, so no change set can skip the release gate
  (`docs-exclude` has no effect here).
- **One result, no suite verdict.** A failed step fails the `go` job, which
  fails the call. A caller gates the next job on the call itself —
  `needs: <the merge check job>` runs only if it passed — and must not add a
  status function (`always()`, `!cancelled()`, `failure()`) to that job's
  `if:`, which would run it after a failed merge check:

```yaml
on:
  push:
    branches: [main]
jobs:
  merge-check:
    uses: knkcs/workflows/.github/workflows/go-service-ci.yml@v1
    with:
      mode: merge-check
      # the same layout inputs as the PR suite: ui-package, helm-chart, ...
    secrets:
      CI_TOKEN: ${{ secrets.CI_TOKEN }}
  release-please:
    needs: merge-check
    uses: knkcs/workflows/.github/workflows/release-please.yml@v1
```

- **It warms every PR's caches.** Actions caches are scoped to a branch, and a
  pull request can restore its own branch's caches and its base branch's —
  never another PR's. Run on `main`, the merge check's `setup-go` (Go module
  and build cache, keyed on the module's `go.sum`) and `setup-node` (npm
  cache, keyed on `package-lock.json`) save their cache under the `main` scope
  whenever the key is new there, so a PR's `go` and `ui` jobs start from it
  instead of cold. Pass the same `go-version-file`, `working-directory` and
  runner OS as the PR suite, or the keys will not match. A cache is only saved
  by a green job, and a key that exists is never overwritten — a new `go.sum`
  or lockfile makes a new one.

Outputs: `vet-outcome`, `typecheck-outcome` (the merge check's UI typecheck),
`test-outcome` and `go-extra-checks-outcome` report what the `go` job's Vet,
Typecheck, Test and Go extra checks steps did, and `commitlint-outcome` what
the `changes` job's commit lint did — `success`, `failure` or `skipped`, empty
when the job did not run. A caller rarely needs them; this repo's self-test
reads them.

### `go-service-ci.yml` inputs

| Input | Type | Default | Effect |
|---|---|---|---|
| `mode` | string | `pr-suite` | `pr-suite` (the full PR suite) or `merge-check` (see [the merge check](#go-service-ciyml-the-merge-check)); anything else fails the `changes` job |
| `go-version-file` | string | `go.mod` | File `setup-go` reads the toolchain version from |
| `test-mode` | string | `testcontainers` | `testcontainers` (Docker-in-job) or `services` (Postgres + Redis service containers) |
| `test-timeout` | string | `30m` | `go test -timeout`. Explicit because Go's default is 600s **per package** |
| `test-cover` | boolean | `true` | Pass `-cover` to `go test`. Turn it off when nothing reads the coverage: it slows the race-enabled tests |
| `go-cache` | boolean | `true` | Restore and save the Go module and build cache through GitHub's cache in the `go` job. Turn it off on a self-hosted runner whose caches persist on disk, where moving them costs more than it saves |
| `embed-frontend` | boolean | `false` | Write a `web/dist/index.html` stub (under `working-directory`) so a `go:embed` compiles in the `go` job |
| `frontend-build` | boolean | `false` | Build the `web` workspace in the `ui` job — and, with `ui-lint`, lint it too |
| `ui-package` | string | `""` | Workspace to build and typecheck. **Empty means the `ui` job does not run at all** |
| `ui-lint` | boolean | `false` | Run `ui-package`'s own `lint` script — and `web`'s when `frontend-build` is on |
| `ui-test` | boolean | `false` | Run `ui-package`'s own `test` script |
| `helm-chart` | string | `""` | Chart path to `helm lint` in the `go` job, relative to the repo root. Empty means no helm lint |
| `node-ci-flags` | string | `""` | Extra flags for `npm ci` (e.g. `--legacy-peer-deps`) |
| `npm-github-packages` | boolean | `false` | Authenticate `npm ci` to `npm.pkg.github.com` with `CI_TOKEN` in the `ui` job |
| `check-ent-drift` | boolean | `true` | Regenerate `internal/ent` and fail if `internal/ent/db` drifts |
| `check-gofmt` | boolean | `false` | Fail the `go` job if any **tracked** Go file under `working-directory` is not gofmt-clean |
| `runs-on` | string | `""` (by visibility) | Runner label for the `go` job (the other jobs follow `aux-runs-on`). `services` mode needs a Linux runner with Docker |
| `aux-runs-on` | string | `""` (by visibility) | Runner label for every other job: `changes`, `ui`, `image`, `ci-ok`. Set it and `runs-on` to a self-hosted runner's label to run the whole suite there (see [Self-hosted runners](#self-hosted-runners)) |
| `working-directory` | string | `.` | Where the Go module lives, relative to the repo root (e.g. `go`). Every command of the `go` job runs there; `go-version-file` and `helm-chart` stay root-relative, so pass e.g. `go-version-file: go/go.mod` too |
| `go-private-extra` | string | `""` | Extra `GOPRIVATE` patterns (comma-, space- or newline-separated), added to the `github.com/knkcs/*,github.com/knkcms/*` default — only for private modules outside both orgs (see [private Go modules](#private-go-modules)) |
| `image-check` | boolean | `false` | Build the image in the `image` job when the image change area changed: amd64 only, GHA-cached, never pushed, `CI_TOKEN` as the BuildKit secret `ci_token` (see below) |
| `image-context` | string | `.` | Build context for `image-check`, relative to the repo root; the Dockerfile is `<image-context>/Dockerfile` |
| `test-timeout-minutes` | number | `40` | Job timeout for the `go` job; keep it above `test-timeout` (see [Job timeouts](#job-timeouts)) |
| `ui-timeout-minutes` | number | `15` | Job timeout for the `ui` job |
| `image-timeout-minutes` | number | `30` | Job timeout for the `image` job |
| `docs-exclude` | string | `""` | Extra paths that are never docs (see [change areas](#go-service-ciyml-change-areas-and-the-suite-verdict)) |
| `go-extra-checks` | string | `""` | Your own Go checks: a multi-line bash script the `go` job runs as its **Go extra checks** step, in `working-directory`, after vet and before the tests. PR suite only. Empty means no step (see [below](#your-own-checks-go-extra-checks-and-repo-checks)) |
| `test-changed-files` | string | `""` | **Test-only**, for this repo's self-test: replaces the PR's changed-file list. Callers never set it |
| `test-commits` | string | `""` | **Test-only**, for this repo's self-test: replaces the PR's commits (a JSON array of messages or `{sha, message}`) for the commit lint. Callers never set it |
| `test-flaky-list` | string | `""` | **Test-only**, for this repo's self-test: the flaky-test list the Test step reads, relative to the repo root, instead of `.github/flaky-tests.txt`. Callers never set it |
| `test-soft-fail` | boolean | `false` | **Test-only**, for this repo's self-test: a failing Vet, UI typecheck, Go extra checks, Test or commit lint step does not fail its job, so a failure can be asserted while the run stays green. Callers never set it |

**Known flaky tests.** A caller with a `.github/flaky-tests.txt` (read at the
repository root, whatever `working-directory` is) gets a failed test it lists
retried once, alone, in the same Test step by `scripts/flaky-retry.sh`,
fetched from the commit the workflow was resolved from: only when every failed
test is listed, and the job passes only if the retry does, with a warning
naming each retried test and its issue. A caller without the file gets the
plain `go test` it always had. The list's format and the rules (what is never
retried) are in [docs/flaky-tests.md](docs/flaky-tests.md).

`check-gofmt`, `ui-lint`, `ui-test`, `npm-github-packages` and `image-check`
are opt-in and default to off, so enabling them is always a deliberate change
to a caller's CI. Five things to know before turning them on:

- **`check-gofmt` checks tracked files and fails on an unparseable one.** It lists
  them with `git ls-files`, so `node_modules/` and any other worktrees in the
  checkout are not reported as this tree's drift, and it fails on a non-zero exit
  rather than only on a non-empty list. Nothing is excluded, generated code
  included — if it fires on generated output, regenerate rather than hand-format.
- **The two UI gates cover different workspaces.** `ui-lint` covers `ui-package`
  and, when `frontend-build` is on, `web`; `ui-test` covers `ui-package` alone,
  because an embedded `web` host is a thin shell — run its suite in your
  `repo-checks` job ([below](#your-own-checks-go-extra-checks-and-repo-checks))
  if you want one. Each covered workspace **must
  declare the script**: `npm run -w <workspace> <script>` fails on a missing one
  rather than skipping it.
- **`ui-lint` and `ui-test` require `ui-package`.** The `ui` job runs only when one is set, so
  setting either without it is refused loudly in the `changes` job — on every
  run, whatever the PR touches — instead of being silently ignored.
- **`npm-github-packages` writes only the credential.** Before `npm ci`, the
  `ui` job appends `//npm.pkg.github.com/:_authToken=<CI_TOKEN>` to the runner's
  `~/.npmrc` — GitHub Packages rejects installs without a token, even for public
  packages. The scope→registry mapping (e.g.
  `@knkcms:registry=https://npm.pkg.github.com`) belongs in the **caller's
  committed `.npmrc`**; without it the token is never consulted, and with it but
  without this input, `npm ci` fails with a 401. `CI_TOKEN` must carry
  `read:packages` for the scopes the lockfile pulls. Without `ui-package` the
  input is inert — no job runs `npm ci` — and unlike the gates above it is not
  refused: an unused credential misleads no one, where a skipped gate lies.
- **`image-check` builds only what a PR can break, only when it can break it.**
  The `image` job runs when the image area changed — `Dockerfile*`,
  `.dockerignore`, `docker/**`, or a file in no area — not on a Go- or UI-only
  change, which the `go` and `ui` jobs already check. It builds for
  `linux/amd64` only, natively ([ADR 0001](docs/adr/0001-arm64-is-a-developer-platform-built-natively.md));
  arm64 is left to `publish-image-chart`'s native leg. Nothing is pushed and no
  registry login happens. `CI_TOKEN` is passed as the BuildKit secret
  `ci_token` — never a build-arg — so the Dockerfile must mount it as
  `RUN --mount=type=secret,id=ci_token …`, exactly as `publish-image-chart`
  requires. The GHA build cache shares `publish-image-chart`'s `amd64` scope:
  a PR starts warm from the last publish on `main`, and its own cache entries
  stay under the PR's ref, where no release can read them.

### Self-hosted runners

Every workflow here picks its runner by the calling repo's visibility: a
private repo runs on the org's self-hosted runners (label `knkcs`, Linux
ARM64), as its GitHub-hosted minutes are unavailable; a public repo keeps
`ubuntu-latest`, which GitHub runs free (and which the self-hosted runners,
privileged with Docker's socket, must never take a fork's PR on). ADR 0004.
`go-service-ci.yml` also takes its runners as inputs. `runs-on` picks the `go` job's runner (in the merge check, the
only job) and `aux-runs-on` the runner of `changes`, `ui`, `image` and
`ci-ok`. A caller that cannot use GitHub-hosted minutes passes its runner's
label to both — a single custom label such as `acp-hans` selects that runner:

```yaml
    with:
      runs-on: acp-hans
      aux-runs-on: acp-hans
```

Both inputs are strings, so each takes one label. Empty (the default) picks by visibility, as above. Keep `runs-on`
identical in the PR suite and the merge check (it is part of the Go cache
key); `aux-runs-on` has no effect on the merge check, which runs only the `go`
job.

No step uses `sudo` or `apt`; the setup actions (`setup-go`, `setup-node`,
`setup-helm`, `setup-buildx`) download their tools into the runner's tool
cache. What they cannot download, a self-hosted runner must already have:

| Needed by | What |
|---|---|
| every job | Linux (ARM64 or x64), `bash`, `git` 2.32 or later (for `GIT_CONFIG_GLOBAL`), `curl`, `tar` |
| `changes` | `gh` and `jq` (the compare API and the classifier), `node` and `npm` on `PATH` (the commit lint installs commitlint with them; the job has no `setup-node`) |
| `go` | a C compiler (`gcc`): `go test -race` needs cgo. `jq`, for a caller with a `.github/flaky-tests.txt` (docs/flaky-tests.md). Docker, usable by the runner's user without `sudo`, for `testcontainers` mode and for `services` mode's service containers — which publish ports 5432 and 6379 on the host, so nothing else on it may listen there |
| `ui` with `ui-test` | the system libraries of the browser the caller's tests drive. A caller's `pretest` should run `playwright install chromium` without `--with-deps`: `--with-deps` installs those libraries with `apt` as root, which a self-hosted runner must have done once already (`sudo npx playwright install-deps chromium`) |
| `image` | Docker, as for `go`; `setup-buildx` creates its builder in it |

Two things are different on a runner that outlives its job, and the workflow
handles both: the `go` job writes `CI_TOKEN` into a job-scoped global git
config (`GIT_CONFIG_GLOBAL` in `RUNNER_TEMP`, seeded with the user's
`~/.gitconfig`) rather than the user's own, and `npm-github-packages` writes
it into a job-scoped npm user config (`NPM_CONFIG_USERCONFIG`, seeded with the
user's `~/.npmrc`). Neither token outlives the job. What does outlive it — the
tool cache, `~/.cache` (Playwright's browsers, Go's build cache) and Docker's
images — is a cache, not state. One runner takes one job at a time, so the
suite's jobs queue behind each other on a single self-hosted runner.

### Your own checks: `go-extra-checks` and `repo-checks`

A check the inputs above cannot express goes in one of two places, never in a
job of its own per check: every job repeats checkout and setup, and GitHub
bills each one at least a minute, however few seconds it runs.

- **A Go check goes in `go-extra-checks`** — an entscope / workspace scope
  check, a build of a second (gen) module, a collisions check,
  verify-generated. The script runs in the `go` job, so it reuses that job's
  Go, module cache and private-module credential, and it runs only when the Go
  change area changed. It runs under `bash -eo pipefail` in
  `working-directory` (`cd "$GITHUB_WORKSPACE"` for a repo-root check), after
  vet and helm lint and before the tests. The first failing command fails the
  **Go extra checks** step, and so `ci / go` and `ci / ci-ok`. It is the
  caller's own workflow text, interpolated as any `run:` is: never put
  PR-controlled data such as a title or branch name in it. It does not run in
  the merge check.

  ```yaml
      with:
        go-extra-checks: |
          make scope-check
          (cd gen && go build ./...)
  ```

- **Everything else goes in one `repo-checks` job** in the caller's `ci.yml`,
  beside the `ci` job — buf lint and generate drift, the `web` frontend suite,
  anything that needs tooling other than Go. One job for all of them, with
  its own `timeout-minutes`, each check a named step.

### `argocd-rendering-check.yml` inputs

For GitOps deploy repos (knkcms/deploy is the canonical layout). On every PR it
expands each ApplicationSet's generators, renders every generated Application
with `helm template` over its declared sources — service-repo git charts,
upstream Helm/OCI charts, and charts held in the deploy repo — feeding in the
real value files (`$ref/...` entries resolve through the PR's checkout), then
schema-validates the rendered manifests with kubeconform. A values typo, a
missing value file, or a render that breaks the Kubernetes schema fails the
check before ArgoCD ever sees the commit.

| Input | Type | Default | Effect |
|---|---|---|---|
| `argocd-dir` | string | `argocd` | Directory scanned (recursively) for Application/ApplicationSet documents |
| `skip-environments` | string | `""` | Comma/space-separated `environment` generator params to skip — the knob for environments declared unwired |
| `kubernetes-version` | string | `1.31.0` | Passed to `helm template --kube-version` and `kubeconform -kubernetes-version` |
| `kubeconform-flags` | string | `-strict -ignore-missing-schemas` | Extra kubeconform flags (e.g. add a CRD schema location) |
| `kubeconform-version` | string | `0.6.7` | kubeconform release installed (static binary, no leading `v`) |
| `render-timeout-minutes` | number | `10` | Job timeout; raise for a deploy repo with many Applications |

`CI_TOKEN` must carry read access to every private service repo the
ApplicationSets pull charts from. A thin caller:

```yaml
jobs:
  rendering-check:
    uses: knkcs/workflows/.github/workflows/argocd-rendering-check.yml@v1
    secrets:
      CI_TOKEN: ${{ secrets.CI_TOKEN }}
```

The engine is `scripts/argocd-rendering-check.py`; its module comment is the
reference for the exact source shapes and semantics. Its fixture self-test
(`tests/rendering-check/run.sh`, run by `self-test.yml`) proves the check green
on a correct layout and red on a missing value file and on a schema-breaking
values typo.

### `staging-image.yml`: the staging image publish model

The knkcms publish model: staging follows `main`, so every push to `main`
publishes a **staging image** and points staging at it — no release, no
version. It replaces the hand-rolled `release.yaml` + `update-staging` jobs of
knkcms/layout and knkcms/template. Run it after the merge check, as the caller
template [`templates/staging-image/main.yml`](templates/staging-image/main.yml)
does:

```yaml
on:
  push:
    branches: [main]
concurrency:
  group: ${{ github.workflow }}-${{ github.event.pull_request.number || github.ref }}
  cancel-in-progress: ${{ github.event_name == 'pull_request' }}  # main queues
permissions:
  contents: read
  packages: write
jobs:
  merge-check:
    uses: knkcs/workflows/.github/workflows/go-service-ci.yml@v1
    with:
      mode: merge-check
    secrets:
      CI_TOKEN: ${{ secrets.CI_TOKEN }}
  staging-image:
    needs: merge-check
    uses: knkcs/workflows/.github/workflows/staging-image.yml@v1
    with:
      chart-path: charts/layout
      chart-name: layout
      staging-values-path: environments/staging/services/layout-values.yaml
    secrets:
      CI_TOKEN: ${{ secrets.CI_TOKEN }}
```

1. **Image and chart.** Its `publish` job calls `publish-image-chart.yml` from
   the same commit with `version` set to the commit SHA, so the build is the
   release model's: for a private repo both architectures on the org's ARM64
   runners, arm64 natively and amd64 under QEMU; for a public one each on its
   native GitHub-hosted runner
   ([ADR 0004](docs/adr/0004-every-job-on-the-orgs-arm64-runners-amd64-under-qemu.md)),
   GHA-cached per architecture, pushed by digest and merged into one manifest
   tagged `<sha>` and `latest`. `CI_TOKEN` reaches the build only as the
   BuildKit secret `ci_token`, so the Dockerfile must mount it
   (`RUN --mount=type=secret,id=ci_token …`) instead of reading a `GH_TOKEN`
   build-arg. The chart is pushed at the version its `Chart.yaml` declares
   (`keep-chart-version`), and tagged `latest`.
2. **Deploy repo.** `update-staging` checks out `deploy-repo` with `CI_TOKEN`,
   writes the SHA into the top-level `image.tag` of `staging-values-path` —
   no other `tag:` line in the file — and commits it as `github-actions[bot]`
   with `chore: update <chart-name> image to <sha>`. Already at the SHA, it
   commits nothing. When another service's update wins the push race, it
   fetches the new tip, applies the edit again on top of it and retries (up to
   5 attempts). A values file without `image.tag` fails the run. The script is
   `scripts/update-staging-tag.sh`; its self-test is `tests/staging-tag/run.sh`.

| Input | Type | Default | Effect |
|---|---|---|---|
| `chart-path` | string | — (required) | Chart directory, e.g. `charts/layout` |
| `chart-name` | string | — (required) | Chart name, e.g. `layout`; also names the service in the deploy commit |
| `staging-values-path` | string | — (required) | Values file in the deploy repo whose `image.tag` is set, e.g. `environments/staging/services/layout-values.yaml` |
| `deploy-repo` | string | `knkcms/deploy` | Deploy repo to update, on its default branch |
| `build-timeout-minutes` | number | `30` | Job timeout per native build leg |

`CI_TOKEN` needs read access to the private modules the image build fetches
and `contents: write` on `deploy-repo`. Keep `main`'s concurrency from ever
cancelling (the template's rule): a cancelled run can leave the image pushed
and staging not pointed at it.

### `publish-image-chart.yml` inputs

| Input | Type | Default | Effect |
|---|---|---|---|
| `chart-path` | string | — (required) | Chart directory |
| `chart-name` | string | — (required) | Chart name |
| `version` | string | — (required) | Image tag (beside `latest`), and the chart's version and appVersion (no leading `v`) |
| `ref` | string | `""` | Git ref to build from, e.g. `v1.2.3`; empty means the triggering commit. The release template passes the release tag |
| `build-timeout-minutes` | number | `30` | Job timeout per native build leg |
| `keep-chart-version` | boolean | `false` | Package the chart at its own `Chart.yaml` version and appVersion instead of `version`; `staging-image.yml` sets it, since a SHA is no chart version |

The image's `COMMIT` build-arg is the commit actually checked out — `ref`'s
when set — not `github.sha`.

### `publish-ui.yml` inputs

| Input | Type | Default | Effect |
|---|---|---|---|
| `package-dir` | string | — (required) | npm workspace package to publish, e.g. `packages/<name>-ui` |
| `tag-name` | string | — (required) | The release tag, e.g. `<name>-ui-v1.2.3`; the package's `package.json` version must equal it minus `tag-prefix` |
| `tag-prefix` | string | — (required) | The tag's prefix before the version, e.g. `<name>-ui-v` |
| `ref` | string | `""` | Git ref to build and publish from, e.g. the release tag; empty means the triggering commit. The release template passes the release tag |
| `build-script` | string | `build:ui` | npm script that builds the package |
| `test-script` | string | `test:ui` | npm script run before publishing |
| `node-ci-flags` | string | `""` | Extra flags for `npm ci` |
| `registry-url` | string | `https://registry.npmjs.org` | Registry to publish to; `https://npm.pkg.github.com` for GitHub Packages (pass no `NPM_TOKEN` then) |
| `ui-timeout-minutes` | number | `15` | Job timeout: install, build, test and publish |
| `npm-github-packages` | boolean | `false` | Authenticate `npm ci` to `npm.pkg.github.com` with `CI_TOKEN`, for a lockfile that installs packages from GitHub Packages (e.g. `@knkcms`) |
| `dry-run` | boolean | `false` | **Test-only**, for this repo's self-test: `npm publish --dry-run`, so the whole job runs and nothing is published. Callers never set it |

Secret `NPM_TOKEN` (optional): auth for `npm publish`; without it the
workflow's GitHub token is used, which only GitHub Packages accepts.

Secret `CI_TOKEN` (optional): `read:packages` on GitHub Packages, used only
with `npm-github-packages` — which refuses to run without it.

**`npm-github-packages` keeps `CI_TOKEN` away from the publish.** setup-node's
`registry-url` writes an npmrc of its own and points `NPM_CONFIG_USERCONFIG`
at it, after which npm never reads `~/.npmrc`. So with the input on, the first
setup-node runs **without** `registry-url`, the job appends only
`//npm.pkg.github.com/:_authToken=<CI_TOKEN>` to `~/.npmrc` (as go-service-ci's
`ui` job does) and `npm ci` reads it. After build and test, that line is
removed and a second setup-node writes the publish registry's npmrc, so
`npm publish` sees `NPM_TOKEN` (or the GitHub token) and never `CI_TOKEN`. As
with go-service-ci, the scope→registry mapping
(`@knkcms:registry=https://npm.pkg.github.com`) belongs in the caller's
committed `.npmrc`, credential-free — a committed
`//npm.pkg.github.com/:_authToken=${NPM_TOKEN}` line would shadow the
credential. Without the input the job is unchanged. The self-test's
`publish-ui-*` jobs run both variants with `dry-run` and probe the npm
config `npm ci` and `npm publish` each see (`tests/publish-ui/`).

## Composite actions (`actions/`)

| Action | Purpose |
|---|---|
| `configure-private-modules` | GOPRIVATE + git insteadOf for private module fetch (see below) |
| `setup-go-node` | setup-go (+ optional setup-node) with caching |

### Private Go modules

`configure-private-modules` — run by `go-service-ci`'s `go` job in both modes —
sets `GOPRIVATE=github.com/knkcs/*,github.com/knkcms/*`, so a module of
**either org** is fetched straight from git, never through the public proxy or
checksum database (`GONOPROXY` and `GONOSUMDB` default to `GOPRIVATE`). Go
matches these patterns case-sensitively, and both orgs' module paths are
lowercase (`github.com/knkcs/…`, `github.com/knkcms/…`) — the GitHub spelling
`knkCS` is not a module path. One git `url.insteadOf` puts `ci-token` into
every `https://github.com/` URL, whatever the org, so what can be fetched is
decided by the token alone: it must read **every** private repo in the module
graph (fieldkit's `CI_TOKEN`, for one, must read `knkcms/knkeditor`).

To add private modules outside both orgs, pass `go-private-extra` to
`go-service-ci` (or `extra-patterns` to the action): comma-, space- or
newline-separated `GOPRIVATE` patterns appended to the default, which is never
replaced. A host other than github.com also needs its own credentials, which
the action does not set up. `tests/private-modules/run.sh` proves all of this
hermetically.

## Versioning

Pin `@v1` — never a SHA or `@main` ([ADR 0003](docs/adr/0003-callers-pin-v1-only.md)).
`v1` is a **moving major-version tag** — it advances on backward-compatible
changes; breaking changes will introduce `v2`.

## Usage

Copy the caller templates in [`templates/`](templates/) and follow
[`docs/adopting.md`](docs/adopting.md); the release model's
[`templates/release/main.yml`](templates/release/main.yml) shows how
`publish-image-chart` and `publish-ui` are gated on release-please's outputs.
