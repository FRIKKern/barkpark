// Types for vitest-browser.mjs: the provider comes back with the same type it went in with.
export declare function guardBrowserProvider<P extends { providerFactory: (...args: never[]) => unknown }>(
  provider: P,
  markerPath?: string | readonly string[],
): P
