// The knit corners in cells: design/barkui-tui.json's glyph tables (shared with the Go kit), read from
// knit.json, which gen.mjs writes. Each row is [lead, run, tail]; the run repeats to fill the width.
// edged is a box with its own thin edge; filled is a box of fill whose caps are half rows.
import data from './knit.json' with { type: 'json' }

export type KnitRow = readonly [string, string, string]
export interface KnitShape {
  top: KnitRow
  side: readonly [string, string]
  bottom: KnitRow
}
export type CornerName = 'square' | 'stitch' | 'soft' | 'round'

export const KNIT = data as unknown as {
  edged: Record<CornerName, KnitShape>
  filled: Record<CornerName, KnitShape>
}
