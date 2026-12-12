# webview-spike: one test fixture left

The July 2026 WebView spike (charter D11, #6032) is gone. Its harness, scripts
and measurement fixtures were removed in the Rydding tooling clean-up; read them
in git history at `4fa2cb815` and later.

What stays is `assets/capstone.json`: a snapshot of the paper
`barkpark-tasks-mobile-capstone` (104 blocks). `apps/mobile/__tests__/paperRenderer.test.tsx`
loads it. Move it next to that test when someone next works in `apps/mobile`,
then delete this folder.
