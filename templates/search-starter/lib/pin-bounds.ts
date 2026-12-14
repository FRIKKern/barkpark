/**
 * Bounds on the caller-controlled geometry `components/listings-map.tsx` feeds
 * into Canvas2D: the pin label text and the pin radius.
 *
 * Ported from `web/components/listings-map.tsx` (#14519), where the same two
 * functions live inline. They live in their own module here so the starter's
 * dep-free `lib/**\/*.test.ts` suite (no `npm ci`, node's native type
 * stripping only) can import them without transpiling the JSX component. The
 * starter stays standalone: nothing here imports from `web/`.
 */

/** Longest label a pin will paint, in GRAPHEMES. See `pinLabelText`. */
export const PIN_LABEL_MAX_GRAPHEMES = 64;

/** How many UTF-16 code units to slice off a title before segmenting it.
 *
 * `Intl.Segmenter.segment()` is not lazy enough to lean on: measured in
 * Chromium (web, #14519), taking the first 64 graphemes of a 1,000,000-character
 * string costs 1.27ms warm, while taking the first 64 of that string's leading
 * 1024 characters costs 0.004ms. So the slice comes first, and the segmenter
 * only ever sees a short head. 16 code units per grapheme clears even the
 * longest ZWJ emoji sequences. */
const PIN_LABEL_SLICE = PIN_LABEL_MAX_GRAPHEMES * 16;

function* graphemesOf(s: string): Generator<string> {
  // Intl.Segmenter is Baseline-wide but not universal (Safari < 16.4); fall
  // back to code points, which at least never splits a surrogate pair.
  if (typeof Intl.Segmenter !== "function") {
    yield* s;
    return;
  }
  const seg = new Intl.Segmenter(undefined, { granularity: "grapheme" });
  for (const { segment } of seg.segment(s)) yield segment;
}

/**
 * The text a pin's canvas label actually paints: the title, elided to a
 * bounded number of graphemes.
 *
 * A listing `title` is CMS-authored and arrives with no upper bound, while
 * `drawLabel` re-measures and repaints its text on every animation frame a pin
 * is hovered or its popover is open. Measured in Chromium at the map's 12px
 * label font (web, #14519), a 1,000,000-character title produced a
 * 6,744,155px-wide label box at 10.25ms per label draw, against a 53px box at
 * 0.01ms for "Mocca".
 *
 * It is ELIDED, never dropped, and cut on grapheme boundaries so an emoji or a
 * combining sequence never ends up half-painted.
 */
export function pinLabelText(title: string): string {
  if (typeof title !== "string") return "";
  // ≤N code units can never be more than N graphemes, so short titles skip the
  // segmenter entirely and pass through byte-identical.
  if (title.length <= PIN_LABEL_MAX_GRAPHEMES) return title;

  const head = title.slice(0, PIN_LABEL_SLICE);
  const units: string[] = [];
  for (const g of graphemesOf(head)) {
    units.push(g);
    if (units.length > PIN_LABEL_MAX_GRAPHEMES) break;
  }
  // A long-but-few-graphemes title (combining marks, emoji) still fits.
  if (units.length <= PIN_LABEL_MAX_GRAPHEMES && head.length === title.length) {
    return title;
  }
  return `${units.slice(0, PIN_LABEL_MAX_GRAPHEMES).join("")}…`;
}

/** Smallest radius a pin is ever drawn at, in CSS px. See `pinRadius`. */
const PIN_MIN_RADIUS = 1;

/**
 * A pin's canvas radius, in CSS px, from its dim state and its finder weight.
 *
 * `weight` comes from the `matches` prop, which is caller-controlled, and lands
 * in `ctx.arc`, which THROWS on a negative radius (`w = -10` gives `r = -19.5`
 * and an `IndexSizeError` out of the middle of `drawPins`, losing every pin
 * after it for the frame). `NaN` and `Infinity` do not throw but paint nothing;
 * both land on the floor here. On the range the finder actually sends
 * (w in [0.2, 1.0]) the floor never fires and radii are unchanged.
 */
export function pinRadius(dim: boolean, weight: number | undefined): number {
  const r = dim ? 4.5 : 5.5 + (weight ? weight * 2.5 : 0);
  return Number.isFinite(r) ? Math.max(PIN_MIN_RADIUS, r) : PIN_MIN_RADIUS;
}
