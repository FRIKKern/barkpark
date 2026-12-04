// Highlighted rows: how the check reads a row of a list that the pointer or the keys have reached (UI SDK marks it
// data-highlighted). docs/PARTS.md "Highlighted rows" says it in words. Node only; boundary.mjs reads them in the
// page, given as ROWS.

/** The roles a highlighted row has. */
export const ROW_ROLES = ['option', 'menuitem', 'menuitemcheckbox', 'menuitemradio']

/** The row slots whose highlight the keys move while focus stays in a text box: the row is only the box's
    aria-activedescendant, so no focus ring marks it, and it must stand at 3:1 by its 2px ink bar. The owner's
    choice (2026-12-02). The check also finds these rows by driving the keys (proofs.mjs keyFails) and fails a
    part whose drive finds a slot this list does not name, or names a slot the drive never finds there. A test holds
    this list as an exact set. */
export const BAR_ROWS = ['autocomplete-item', 'combobox-item', 'command-item', 'trigger-menu-item']

/** A step a person sees, as the sheet defines it (design/emit/barkui-states.mjs STEP and STEP_L; a test holds the
    two equal): a quiet highlight's fill stands at least this far off its list, in contrast and in OKLCH lightness. */
export const STEP = 1.12
export const STEP_L = 0.03

/** What boundary.mjs is given in the page. */
export const ROWS = { bars: BAR_ROWS, step: STEP, stepL: STEP_L, roles: ROW_ROLES }

/** Whether a part's example holds a row a highlight can land on: only then are the keys driven (proofs.mjs keyFails). */
export const holdsRows = (example) => new RegExp(`role="(${ROW_ROLES.join('|')})"`).test(example)

/** What the keys' drive found in one part, as fails: `seen` lists each row the keys moved the highlight to
    (boundary.mjs keyLook); `slots` the row slots the stage holds. */
export function keyVerdict(seen, slots, bars = BAR_ROWS) {
  const fails = []
  const driven = new Set()
  for (const r of seen) {
    if (r.onRow) continue
    if (r.driven) driven.add(r.slot)
    else fails.push(`keys move the highlight to ${r.at} while focus stays in ${r.focus}, which does not name its list in aria-controls and point at it with aria-activedescendant: the row needs the ink bar`)
  }
  for (const slot of driven) if (!bars.includes(slot)) fails.push(`the keys move the highlight of ${slot} rows while focus stays in a text box: they need the ink bar, and BAR_ROWS (check/highlight.mjs) does not name them`)
  for (const slot of bars) if (slots.includes(slot) && !driven.has(slot)) fails.push(`BAR_ROWS (check/highlight.mjs) names ${slot}, but the keys never moved its highlight while focus stayed in a text box that names its list`)
  return fails
}
