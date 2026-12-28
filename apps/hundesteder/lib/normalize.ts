/**
 * Turns a raw upstream `place` document into a `Place`.
 *
 * Nothing here may import `server-only`, `next/*` or anything that reaches the
 * network: that is what lets `node --test` run the shipped code. Fetching, env
 * reading, caching and the page walk stay in `places.ts`.
 */

import { paperTags, type PaperTag } from "./paper-tags.ts";

/** A normalised, renderable place. */
export interface Place {
  id: string;
  slug: string;
  title: string;
  description?: string;
  category?: string;
  city?: string;
  /** Latitude, parsed from the upstream string. */
  lat: number;
  /** Longitude, parsed from the upstream string. */
  lng: number;
  address?: {
    street?: string;
    postalCode?: string;
    country?: string;
  };
  websiteUrl?: string;
  priceRange?: string;
  tags: string[];
}

/** A non-empty string, or undefined. Empty strings are absent, not present. */
export function str(v: unknown): string | undefined {
  return typeof v === "string" && v.length > 0 ? v : undefined;
}

/** A COMPLETE numeric literal, and nothing else. Optional sign, digits with an
 * optional fractional part (or a bare fraction), optional exponent. */
const NUMERIC_LITERAL = /^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$/;

/** Coerce a coordinate that arrives as a numeric string (or, defensively, a
 * number). Returns undefined when the value can't be read as a finite number.
 *
 * The whole string must be a number, or it is refused. `parseFloat` would read
 * the start and ignore the rest: "59,9139" (a Norwegian decimal comma, and
 * `geo.latitude` is free text) becomes 59, about 100 km too far south, on a page
 * that looks normal. A wrong coordinate is worse than an absent one, because the
 * reader acts on it. `Number()` alone would not do either: it reads "0x10" as 16
 * and "" as 0. */
export function coord(v: unknown): number | undefined {
  if (typeof v === "number" && Number.isFinite(v)) return v;
  if (typeof v !== "string") return undefined;
  const t = v.trim();
  if (!NUMERIC_LITERAL.test(t)) return undefined;
  const n = Number(t);
  return Number.isFinite(n) ? n : undefined; // "1e999" is a literal, but Infinity
}

/** Web-Mercator's domain — the honest limit of "somewhere we can put on a map".
 *
 * OUT OF RANGE IS THE SAME CLASS AS (0,0): not a real coordinate, and drawing it
 * anyway is worse than dropping it. `components/places-map.tsx` CLAMPS latitude
 * to +/-85.05 before projecting (`clampLat`, called inside `latToWorldY`), so a
 * latitude of 599 does not fail — it silently becomes a pin in the Arctic. And
 * `fitToPlaces()` takes min/max over EVERY place before choosing the zoom, so
 * that single row drags the bounding box to the pole and collapses the landing
 * map towards MIN_ZOOM: one malformed document, and every other pin on the
 * shared surface becomes an unreadable dot. */
const LAT_LIMIT = 90;
const LNG_LIMIT = 180;

/** Normalise one raw upstream `place` document into a `Place`, or null if it
 * lacks a usable coordinate (the map can only show what it can place, and the
 * detail page centres on the pin). */
export function normalizePlace(raw: unknown): Place | null {
  if (!raw || typeof raw !== "object") return null;
  const r = raw as Record<string, unknown>;

  const geo = (r.geo && typeof r.geo === "object" ? r.geo : {}) as Record<
    string,
    unknown
  >;
  const lat = coord(geo.latitude);
  const lng = coord(geo.longitude);
  if (lat === undefined || lng === undefined) return null;
  // A literal (0,0) is an unset default, not a real place — drop it.
  if (lat === 0 && lng === 0) return null;
  // Outside the projection's domain: also not a real place. See LAT_LIMIT.
  if (Math.abs(lat) > LAT_LIMIT || Math.abs(lng) > LNG_LIMIT) return null;

  const id = str(r._id) ?? str(r.id) ?? str(r.slug);
  if (!id) return null;

  const slug = str(r.slug) ?? id;

  const addrRaw = (
    r.address && typeof r.address === "object" ? r.address : {}
  ) as Record<string, unknown>;
  const address = {
    street: str(addrRaw.street),
    postalCode: str(addrRaw.postal_code),
    country: str(addrRaw.country),
  };
  const hasAddress = address.street || address.postalCode || address.country;

  // Tags can be strings or weighted objects; paperTags reads both.
  const tags = paperTags(r.tags as PaperTag[] | undefined);

  return {
    id,
    slug,
    title: str(r.title) ?? id,
    description: str(r.description),
    category: str(r.category),
    city: str(r.city),
    lat,
    lng,
    address: hasAddress ? address : undefined,
    websiteUrl: str(r.website_url),
    priceRange: str(r.price_range),
    tags,
  };
}

/** Sort: group by city (alphabetical), then by title within a city. Gives the
 * landing grid and the index a stable, scannable order. Norwegian collation, so
 * æ/ø/å sort after z rather than by code point. */
export function sortPlaces(a: Place, b: Place): number {
  const c = (a.city ?? "").localeCompare(b.city ?? "", "nb");
  if (c !== 0) return c;
  return a.title.localeCompare(b.title, "nb");
}
