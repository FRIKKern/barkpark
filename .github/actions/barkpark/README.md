<!-- doc-tier: human | canonical-for: barkpark-in-ci | budget: 700tok -->
# Barkpark in CI

One step gives a GitHub job a real Barkpark to test against. **For tests only.** It listens on the runner itself, its database is thrown away with the job, and nothing in it is set up for real use. To run Barkpark, see [SELF-HOST.md](../../../docs/setup/SELF-HOST.md).

```yaml
runs-on: ubuntu-latest
steps:
  - id: barkpark
    uses: FRIKKern/barkpark/.github/actions/barkpark@<full commit SHA>
    with:
      commit: <the Barkpark commit to test against>
  - run: npm test
    env:
      BARKPARK_API: ${{ steps.barkpark.outputs.api-url }}
      EDITOR_KEY: ${{ steps.barkpark.outputs.editor-key }}
      PUBLISHER_KEY: ${{ steps.barkpark.outputs.publisher-key }}
```

- **Pages**, all published, no drafts: `home` and `about` (type `page`), and `live-home` (type `livePage`, `liveEdit`: a save is public at once). Dataset `production`.
- **Keys**, made for this job and masked in the log: `editor-key` saves drafts and gets 403 on publish, `publisher-key` may publish, after [a review](../../../docs/contracts/publish-approval.md). Pass them inside the job only.
- **Commit**: a full SHA, from 6 October 2026 or later (older ones cannot be kept to 127.0.0.1, so the step refuses them). Leave `commit` out for the newest commit with a ready-made build. It is ready in about half a minute. Main keeps the newest 15 builds. For any other commit the step says so and builds it, which takes two to four minutes; after that your repository's cache has it.
- **Check the SHA is ours.** GitHub also finds commits from forks under this repository's name, so a full SHA alone does not prove we wrote it. Look for it on `main` before you change it.
- **No real secrets in the job's `env`.** Barkpark and its packages can read everything there.
- **The SHA in `uses:` does not lock the ready-made build.** That comes from this repository's releases, which can be changed. Its checksum only catches a broken download.
- **Older versions** differ in two ways: `editor-key` may publish as well (200, not 403), and there is no review step (`publish-review` answers 404).
- Other outputs: `url`, `workspace`, `project`, `dataset`, `commit`, `seconds`. The server log is `$RUNNER_TEMP/barkpark-run/barkpark.log`.
