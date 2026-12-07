<!-- doc-tier: human | canonical-for: barkui-decision-seam | budget: 600tok -->
# 0005 UI SDK sits behind a seam, at a pinned version

Date: 2026-11-18 · Status: accepted

Keeping UI SDK imports behind BarkUI lets apps keep using BarkUI's names between SDK releases.
Revisit the exact pin when UI SDK promises compatible minor versions.

BarkUI parts list local behavior names in `part.json`. The `sdk/` modules for action, form, navigation,
and overlay map those names to registrations. The asset reader owns SDK CSS and source paths.
The `&ui-sdk` catalog entry in [pnpm-workspace.yaml](../../../../pnpm-workspace.yaml) holds the exact
version both SDK packages use. The lockfile records the resolved versions.

The BarkUI CI plan runs `node js/packages/barkui/check/sdk-imports.mjs` on every PR and main push.
It rejects literal SDK package references in tracked and new unignored source files outside the named
seams. Markdown and the package-manager pin and lockfile can cite the SDK. Imports from computed
strings are outside this static check.

## Upgrade drill

1. In a clean branch, change only the `&ui-sdk` version in the workspace catalog. From `js/`, run
   `pnpm install --lockfile-only --no-frozen-lockfile` and `pnpm install --frozen-lockfile`.
   Check that the lockfile resolves both SDK packages to the candidate version.
2. From the repo root, run `node js/packages/tui-kit/gen.mjs` and
   `node js/packages/barkui/build/status.mjs`. The showroom proof goes stale when the installed
   version changes.
3. From `js/`, run `pnpm --filter @barkpark/barkui test` and
   `pnpm --filter @barkpark/barkui run build`. Run the Chromium showroom check on the candidate.
   Update the affected seam for changes in upstream module paths. Treat failed keyboard, paint,
   or layout proofs as upgrade blockers. Retake stale showroom pictures with
   `node build/pictures.mjs` from `js/packages/barkui/` after the browser proof passes, then repeat the tests.
4. For a rehearsal, restore the catalog, lockfile, generated TUI data, README and showroom pictures. Run
   `pnpm install --frozen-lockfile` and repeat the fast tests and TUI drift check on the original pin.

On 2026-12-07, the drill moved both packages from `0.1.0-beta.10` to `0.1.0-beta.12`. The old
proof went stale. The build, Chromium button proof and fast tests with retaken pictures passed.
Restored `0.1.0-beta.10`.
