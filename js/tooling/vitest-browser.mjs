// Vitest browser mode starts Chromium itself, through the provider's
// providerFactory, so the no-browser guard sits there. Vitest calls the factory
// only for a browser project that is about to run, and before any browser
// exists; node projects never call it, so they still run on a marked machine.
// The caller passes its own `playwright()` so this file imports nothing from
// vitest and each package keeps its own copy of the provider.
import { assertBrowserAllowed } from './no-browser.mjs'

// markerPath: as in assertBrowserAllowed; tests pass a temp path.
export function guardBrowserProvider(provider, markerPath) {
  return {
    ...provider,
    providerFactory(project) {
      assertBrowserAllowed(markerPath)
      return provider.providerFactory(project)
    },
  }
}
