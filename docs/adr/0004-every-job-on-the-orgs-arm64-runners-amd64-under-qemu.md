# Every job on the org's ARM64 runners; amd64 built under QEMU

In December 2026 GitHub stopped starting the org's jobs on GitHub-hosted runners ("recent account payments have failed or your spending limit needs to be increased"), so `release-please` and every other hosted job failed before it began. Every workflow here now runs a **private** repo's jobs on the org's self-hosted runners, selected by the label `knkcs` (`go-service-ci`'s empty `runs-on` and `aux-runs-on` do the same). A **public** repo (this one, anker, fieldkit) keeps `ubuntu-latest`: GitHub runs public repos free, so the billing stop does not reach them, and the runner group admits no public repo, rightly, since its runners are privileged with Docker's socket and a fork's pull request must never reach them. Those runners are Linux ARM64 only, so for a private repo `publish-image-chart` builds the arm64 leg natively and the **amd64 leg under QEMU** (`docker/setup-qemu-action`), on the same runners. This reverses half of [ADR 0001](0001-arm64-is-a-developer-platform-built-natively.md): there it was arm64 that QEMU could not be trusted with; now it is amd64, the architecture AKS deploys, that is emulated.

What 0001 learned still holds, with the roles swapped: an emulated `RUN npm ci` can hang. A Dockerfile that cross-compiles (`FROM --platform=$BUILDPLATFORM`, `GOOS`/`GOARCH` from `TARGETPLATFORM`) emulates nothing but its final stage and is unaffected; one that compiles or installs inside the amd64 stage pays the emulation and is bounded by `build-timeout-minutes`. `go-service-ci`'s PR image check builds for the runner's own architecture instead, as it only proves the Dockerfile builds.

## Considered Options

- **An own amd64 runner** — native amd64 again, but needs a machine outside the Apple Silicon fleet; the Operator chose QEMU (2026-12-16).
- **arm64-only images** — impossible: AKS's node pool is amd64-only.
- **Wait for billing** — every release, including the Import Check's pinned services, stalls until then.
