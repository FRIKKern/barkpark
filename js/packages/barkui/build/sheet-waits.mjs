// Contrast the tokens sheet does not deliver yet. Each wait is bound to one
// place: a skin, a scheme, a surface, and the pair of tokens a text is drawn in
// there (its fill and its ground), with the ratio the check measured for it.
//
// The lights are proved on every surface. A drawn text under 4.5:1 is let
// through only where a wait names its skin, scheme and surface and the text's
// fill and ground resolve to the wait's two tokens, and only while it measures
// no worse than `measured`. Any other text under 4.5:1, any control boundary
// under 3:1, and any label gone, cut or not drawn as itself, on any surface,
// turns the lights off. The showroom prints each wait as "waiting on the sheet"
// while it measures under `needs`, saying in `until` what ends it; `task` is the
// sheet's work that ends it. The id stays in the data and on the line's element,
// never in its text: a page or a picture that prints it goes false when the task closes.
//
// Today none wait: the sheet delivers every pair. A wait has these keys, as
// tests/page.test.mjs plants one: { skin, scheme, surface, text, ground,
// measured, needs, until, task }.
export const SHEET_WAITS = []

/** The waits of one view, from `waits` (the sheet's own by default). */
export const waitsFor = (skin, scheme, surface, waits = SHEET_WAITS) => waits.filter((w) => w.skin === skin && w.scheme === scheme && w.surface === surface)

/** The line the showroom prints for a wait, with what the last run measured there. */
export const waitLine = (w, now) =>
  `waiting on the sheet: ${w.text} on ${w.ground}, ${w.skin} ${w.scheme} on ${w.surface}, ${now.toFixed(2)}:1, needs ${w.needs}:1, until ${w.until}`
