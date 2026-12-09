// The overlap check and the capacity passage read the same threshold. The job planner reads the passage's
// inputs without loading the showroom.
/** How far a channel may move, of 255, before a pixel counts as painted over. Removing the other stages' paint
    moves the part's own anti-aliased edges by 1 to 3 of 255, measured across the showroom on macOS. The design's
    faintest shadow moves pixels under a surface by about 10 to 25 of 255. */
export const TOLERANCE = 8
