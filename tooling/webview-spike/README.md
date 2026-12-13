# webview-spike: one test fixture left

Only `assets/capstone.json` here is live. It is a snapshot of the paper
`barkpark-tasks-mobile-capstone` (104 blocks), and
`apps/mobile/__tests__/paperRenderer.test.tsx` reads it.

It moves into `apps/mobile` in the pull request that lifts the hold on
`apps/mobile`, and this folder is deleted then. Until that pull request,
delete nothing else here.

The rest of the July 2026 WebView spike (charter D11, #6032) was removed
earlier; read it in git history at `4fa2cb815` and later.
