// Highlighted rows: how the check reads a row of a list that the pointer or the keys have reached (UI SDK marks it
// data-highlighted). docs/PARTS.md "Highlighted rows" says it in words. Node only; boundary.mjs reads them in the
// page, given as ROWS.

/** The roles a highlighted row has. */
export const ROW_ROLES = ['option', 'menuitem', 'menuitemcheckbox', 'menuitemradio']

/** A step a person sees, as the sheet defines it (design/emit/barkui-states.mjs STEP and STEP_L; a test holds the
    two equal): a quiet highlight's fill stands at least this far off its list, in contrast and in OKLCH lightness. */
export const STEP = 1.12
export const STEP_L = 0.03

/** What boundary.mjs is given in the page. */
export const ROWS = { step: STEP, stepL: STEP_L, roles: ROW_ROLES }

/** Whether a part's example holds a row a highlight can land on: only then are the keys driven (proofs.mjs keyFails). */
export const holdsRows = (example) => new RegExp(`role="(${ROW_ROLES.join('|')})"`).test(example)

/** What the keys' drive found in one part, as fails: `seen` lists each row the keys moved the highlight to
    (boundary.mjs keyLook). A row passes with focus on it, or with focus in a text box that names its list in
    aria-controls and points at it with aria-activedescendant, so a screen reader reads where the keys are. */
export function keyVerdict(seen) {
  const fails = []
  for (const r of seen)
    if (!r.onRow && !r.driven) fails.push(`keys move the highlight to ${r.at} while focus stays in ${r.focus}, which does not name its list in aria-controls and point at it with aria-activedescendant: a screen reader is not told where the keys are`)
  return fails
}
