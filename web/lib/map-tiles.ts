/**
 * The basemap-tile configuration, read in ONE place.
 *
 * Two modules must agree on it exactly: `components/listings-map.tsx` builds
 * each tile request from `NEXT_PUBLIC_MAP_TILE_URL`, and `lib/csp.ts` builds
 * the `img-src` directive that allows those requests. Both read the constants
 * and predicates below, so the tile host fetched and the host allowed cannot
 * drift apart (when they did, the CSP blocked every tile).
 *
 * Every value is read at CALL time, never captured at module load: the CSP is
 * built per request in the edge proxy, and the tests flip these vars between
 * cases.
 */

/** The tile server used when `NEXT_PUBLIC_MAP_TILE_URL` is unset. */
export const DEFAULT_TILE_URL = "https://tile.openstreetmap.org/{z}/{x}/{y}.png";

/**
 * The subdomains `{s}` cycles through, character by character. A template like
 * `https://{s}.tile.example.com/{z}/{x}/{y}.png` therefore requests three
 * origins, and the policy must name all three. `listings-map.tsx` indexes this
 * same constant (`"abc"[(x + y) % 3]`).
 */
export const TILE_SUBDOMAINS = "abc";

/** The configured tile template, or the OSM default. */
export function tileUrlTemplate(): string {
  return process.env.NEXT_PUBLIC_MAP_TILE_URL || DEFAULT_TILE_URL;
}

/** Tiles are drawn unless explicitly switched off (`NEXT_PUBLIC_MAP_TILES=off`). */
export function tilesEnabled(): boolean {
  return process.env.NEXT_PUBLIC_MAP_TILES !== "off";
}

/**
 * Is the map landing the one mounted at "/"? `app/(finder)/page.tsx` renders
 * `<MapLanding>` only for the exact value `"map"`; anything else (including
 * unset) gets the graph landing and never mounts the map at all.
 *
 * The CSP allows the tile host only when this is true: an `img-src` entry is
 * an exfiltration channel, so it stays as narrow as the feature. If the map
 * mounts anywhere else, widen this predicate; `listings-map.tsx` warns at
 * runtime when the policy would block it.
 */
export function mapLandingActive(): boolean {
  return process.env.NEXT_PUBLIC_FINDER_LANDING === "map";
}

/**
 * Will the CSP permit the tile requests this configuration actually produces?
 *
 * This is NOT the same question `csp.ts` gates its directive on, and collapsing
 * the two would make the map cry wolf. The policy asks "must I widen `img-src`
 * for an external host?"; this asks "will anything I request be refused?" —
 * and three configurations request nothing external, so nothing can be blocked:
 *
 *   - tiles switched off: no request is made at all;
 *   - a template naming no external host (same-origin `/tiles/…`, or one that
 *     does not parse): `'self'` already covers the former and the latter was
 *     never going to load.
 *
 * Only a template that resolves to a real external origin needs the landing
 * gate, which is the one condition `csp.ts` widens under.
 */
export function tilesAllowedByCsp(): boolean {
  if (!tilesEnabled()) return true;
  if (tileOrigins().length === 0) return true;
  return mapLandingActive();
}

/**
 * Every ORIGIN (scheme + host + port, never a path) the tile template can
 * resolve to, deduped and in `{s}` order.
 *
 * Empty when nothing external is fetched, and the caller must then add nothing
 * to the policy:
 *   - a SAME-ORIGIN template (`/tiles/{z}/{x}/{y}.png`) is not an absolute URL,
 *     so it does not parse — and `'self'` already covers it;
 *   - an unparseable/garbage template contributes nothing rather than a
 *     fabricated host;
 *   - an opaque-origin scheme (`data:`) yields the literal string "null", which
 *     is never a usable source expression.
 *
 * The `{z}/{x}/{y}` placeholders are left in the path deliberately: the WHATWG
 * parser percent-encodes them and `origin` discards the path anyway.
 */
export function tileOrigins(): string[] {
  const template = tileUrlTemplate();
  const candidates = template.includes("{s}")
    ? Array.from(TILE_SUBDOMAINS, (s) => template.split("{s}").join(s))
    : [template];

  const origins: string[] = [];
  for (const candidate of candidates) {
    let origin: string;
    try {
      origin = new URL(candidate).origin;
    } catch {
      continue; // relative or malformed — contributes no host
    }
    if (origin === "null" || origin === "") continue; // opaque origin
    if (!origins.includes(origin)) origins.push(origin);
  }
  return origins;
}
