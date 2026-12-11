// Owner rule 2026-12-11: no browser, screenshot, Playwright, simulator or window tests on a machine
// marked no-browser (the Studio). Enforced here instead of a line in every brief. The machine-wide
// marker comes first so CI runners that set their own HOME are covered too.
import { existsSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';

export const NO_BROWSER_MARKERS = Object.freeze([
  '/Users/Shared/fleet/no-browser',
  join(homedir(), '.config', 'fleet', 'no-browser'),
]);
export const NO_BROWSER_MARKER = NO_BROWSER_MARKERS[1];

export function noBrowserMessage(marker) {
  return (
    `Nettleseren startes ikke her: maskinen er merket med ${marker} (eierens arbeidsmaskin). ` +
    "Kjør skjermbilde-, nettleser-, Playwright-, simulator- og vindutester på Mac mini: zsh ~/rex-tailscale-setup/scripts/mac-run.sh mac-mini '<kommando>'. " +
    'Air er reserve.'
  );
}
export const NO_BROWSER_MESSAGE = noBrowserMessage('~/.config/fleet/no-browser');

// markerPath: one path or a list; tests pass a temp path. Default: both markers, machine-wide first.
export function assertBrowserAllowed(markerPath = NO_BROWSER_MARKERS) {
  const markers = Array.isArray(markerPath) ? markerPath : [markerPath];
  const hit = markers.find((m) => existsSync(m));
  if (hit) {
    const err = new Error(noBrowserMessage(hit === NO_BROWSER_MARKER ? '~/.config/fleet/no-browser' : hit));
    err.code = 'FLEET_NO_BROWSER';
    err.marker = hit;
    throw err;
  }
}
