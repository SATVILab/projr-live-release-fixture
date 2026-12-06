# projr-live-release-fixture

Dedicated GitHub Releases integration fixture for [SATVILab/projr](https://github.com/SATVILab/projr).

## Purpose

Ordinary `projr` package checks mock GitHub API calls offline. This repository hosts a minimal, isolated workflow (`.github/workflows/live-release.yaml`) that exercises `projr`'s live GitHub Releases transport against real GitHub Releases using this repository's scoped `GITHUB_TOKEN`:

1. Generates a fresh per-invocation UUID and creates two isolated prereleases (`projr-test-<UUID>-a` and `projr-test-<UUID>-b`) pointing at `GITHUB_SHA`.
2. Uploads distinct binary payloads under the same asset name (`payload.bin`) with `overwrite = FALSE`, then lists and downloads both via `projr`'s internal release helpers and verifies name, size, and SHA-256 digest.
3. Deletes release/tag `A`, confirms absence, and re-lists/re-downloads `B` into a clean directory to verify isolation.
4. Always cleans up every release ID and tag ref recorded for the invocation and verifies absence.

The workflow runs on `workflow_dispatch` and on a weekly schedule, restricted to the default branch (`main`).

## Updating the pinned `projr` revision

The workflow pins `SATVILab/projr` to a full commit SHA in `.github/workflows/live-release.yaml` (both `env.PROJR_COMMIT_SHA` and the `packages:` entry in `r-lib/actions/setup-r-dependencies`).

To test a newer `projr` revision:

1. Resolve the target commit SHA:
   ```sh
   git ls-remote https://github.com/SATVILab/projr main
   ```
2. Update both SHA references in `.github/workflows/live-release.yaml` to the new full 40-character SHA.
3. Review and merge the change to `main`, then dispatch **live-release** from the Actions tab (or `gh workflow run live-release.yaml -R SATVILab/projr-live-release-fixture`).
