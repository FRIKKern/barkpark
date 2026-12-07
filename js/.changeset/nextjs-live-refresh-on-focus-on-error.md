---
'@barkpark/nextjs': minor
---

`BarkparkLive`, `BarkparkLiveProvider` and `startLiveSubscription` take `refreshOnFocus` and `onError`, as `SanityLive` does. `refreshOnFocus` (default `true`) runs the debounced `router.refresh()` when the tab regains focus or becomes visible, so a page that slept through events catches up; teardown removes the listeners. `onError(err)` receives the error that ended the listen stream. Before, a dead stream only warned in development and live updates stopped silently in production.
