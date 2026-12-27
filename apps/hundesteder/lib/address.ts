/**
 * The address block on the detail page, as an ordered list of lines.
 *
 * It is a module, not a helper in `app/sted/[slug]/page.tsx`, so that the tests
 * run the shipped code: `node --test` cannot load the page (JSX, and
 * `server-only` through the data layer).
 *
 * It returns lines, not named slots, so the page cannot parse a field and
 * forget to draw it, or draw a label over an empty value.
 *
 * `country` is drawn even though every place is Norwegian. Hiding it would need
 * a list of spellings of "Norway" that could drop real data; an editor who does
 * not want the line leaves the field empty.
 */

/** The address as it appears on `Place` — structurally what `normalize.ts`
 * builds, restated here so this module imports nothing. */
export interface PlaceAddress {
  street?: string;
  postalCode?: string;
  country?: string;
}

/** Just the parts of a Place this module reads. */
export interface AddressablePlace {
  address?: PlaceAddress;
  city?: string;
}

/** A non-empty, non-blank string, or undefined. */
function line(v: string | undefined): string | undefined {
  if (typeof v !== "string") return undefined;
  const t = v.trim();
  return t.length > 0 ? t : undefined;
}

/**
 * The lines of the "Adresse" block, in reading order:
 *   street
 *   postalCode + city
 *   country
 *
 * Returns `null` when there is nothing to draw, so the page can skip the
 * "Adresse" label. A blank field counts as absent: a place whose city is only
 * whitespace, with no other line to draw, also gives `null`. That is the only
 * case that reaches the page's `place.city` fallback.
 */
export function addressLines(place: AddressablePlace | null | undefined): string[] | null {
  if (!place) return null;
  const a = place.address ?? {};
  const cityLine = [line(a.postalCode), line(place.city)].filter(Boolean).join(" ");
  const lines = [line(a.street), cityLine.length > 0 ? cityLine : undefined, line(a.country)].filter(
    (l): l is string => l !== undefined,
  );
  return lines.length > 0 ? lines : null;
}
