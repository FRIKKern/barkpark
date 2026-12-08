// design/marks/charts.mjs — the dog family, as data. The one source of every Barkpark mark: emit.mjs draws the files
// in out/ from it, and check.mjs proves it. Plain data, no dependency.
//
// A chart is 16 rows of 16 stitches, facing right: "." bare, "#" ink, "+" the tongue. Each product has its own pose,
// and every pose carries the mascot's head stitch for stitch (HEAD below) and one stitch of colour, its tongue,
// hanging below the jaw. Everything else is ink. The charts came from the knitted-mark study (round six of the look
// contest); this file is their home now, and a change to a dog is a change here.

export const GRID = 16

// The tongue: the mark's one colour, its own token, the same rose in light and dark.
export const TONGUE = '#e5577a'

// The head every pose shares: an 8 by 6 block of the sitting dog, from its stitch (8, 0). check.mjs finds it in each pose.
export const HEAD = { from: 'barkpark', x: 8, y: 0, w: 8, h: 6 }

// One pose per product. `slug` names the folder in out/; `says` is what the pose does. Barkpark Studio points the way
// (it took the place of an earlier standing dog), and minmacs peeks over the menu bar.
export const FAMILY = [
  { slug: 'barkpark', name: 'Barkpark', says: 'sits', rows: [
    '.........#.#....', '.........###....', '........#####...', '........##.###..', '........#######.', '........######..',
    '.......#####.+..', '..###.######....', '.#...#######....', '.#..########....', '..##########....', '..##########....',
    '..#######.##....', '..#######.##....', '..#######.##....', '.########.###...'] },
  { slug: 'barkpark-studio', name: 'Barkpark Studio', says: 'points the way', rows: [
    '................', '.........#.#....', '.........###....', '........#####...', '........##.###..', '........#######.',
    '........######..', '.......#####.+..', '##.....#####....', '..##..######....', '....#########...', '...##########...',
    '...##########...', '...#.#.....###..', '...#.#.....#.#..', '..##.##...##....'] },
  { slug: 'barkbot', name: 'BarkBot', says: 'barks', rows: [
    '................', '................', '....#.#.........', '....###.........', '...#####......#.', '...##.###...#..#',
    '...#######...#.#', '...######....#.#', '..#####.+....#.#', '..######....#..#', '..#######.....#.', '..########......',
    '..########......', '..########......', '..########......', '..########......'] },
  { slug: 'fluid-editor', name: 'Fluid Editor', says: 'leaps', rows: [
    '................', '................', '.........#.#....', '.........###....', '........#####...', '........##.###..',
    '.###....#######.', '#...#...######..', '#..#.#.#####.+..', '.##..#######....', '...##########...', '..###########...',
    '.##..........##.', '##............##', '................', '................'] },
  { slug: 'portable-doc', name: 'Portable Doc', says: 'runs with a page', rows: [
    '................', '.........#.#....', '.........###....', '........#####...', '........##.###..', '........#######.',
    '........######..', '...##..#####.+..', '..#..###########', '..#.########...#', '...#########.#.#', '...#########...#',
    '....#######.#.##', '....#.....#.####', '...#.......#....', '..#.........#...'] },
  { slug: 'barkdown', name: 'Barkdown', says: 'lies down', rows: [
    '................', '................', '................', '................', '................', '................',
    '.........#.#....', '.........###....', '........#####...', '........##.###..', '........#######.', '.###....######..',
    '#...#..#####.+..', '#..#.########...', '.##.########....', '...############.'] },
  { slug: 'barkever', name: 'Barkever', says: 'sits up to ask', rows: [
    '.........#.#....', '.........###....', '........#####...', '........##.###..', '........#######.', '........######..',
    '.......#####.+.#', '.......#######.#', '.......######...', '........####....', '........####....', '..##...#####....',
    '.#..#.######....', '.#.#.#######....', '..##.#######....', '.....#######....'] },
  { slug: 'minmacs', name: 'minmacs', says: 'peeks over the menu bar', rows: [
    '................', '................', '................', '................', '................', '................',
    '......#.#.......', '......###.......', '.....#####......', '.....##.###.....', '.....#######....', '.....######.....',
    '....#####.+.....', '...#########....', '..#####.#.#.....', '################'] },
]

// BARKPARK knitted in the loom's capitals, two bare stitches between letters. The one word ever knitted: only beside
// or under the dog, in a lockup (a README, a splash, a first window, the CLI banner), never as a page header.
export const WORDMARK = [
  '######.....###....######...##...##..######.....###....######...##...##',
  '##...##...##.##...##...##..##..##...##...##...##.##...##...##..##..##.',
  '##...##..##...##..##...##..##.##....##...##..##...##..##...##..##.##..',
  '##...##..##...##..##...##..####.....##...##..##...##..##...##..####...',
  '######...##...##..######...##.##....######...##...##..######...##.##..',
  '##...##..#######..##..##...##..##...##.......#######..##..##...##..##.',
  '##...##..##...##..##...##..##...##..##.......##...##..##...##..##...##',
  '##...##..##...##..##...##..##...##..##.......##...##..##...##..##...##',
  '######...##...##..##...##..##...##..##.......##...##..##...##..##...##',
]

// The lockups, in stitches: side by side the word stands on the dog's last row; stacked, it stands under the dog.
export const LOCKUP = { gap: 4, stackGap: 4 }

// The app icon: the dog knocked out of a tile of 24 stitches with the knit `full` corner, the tongue kept rose. The
// tile takes four fifths of the canvas, a whole px a stitch. One ink tile in light and dark; in dark the tile's
// outermost stitches turn the faint grey RING, so the tile still shows on a dark page.
// CORNER: how far each of the first rows (and columns) from a corner is drawn in, in stitches.
// Pairs of poses allowed closer than check.mjs's rule (a sixth of the grid), each at its exact distance and with its
// reason, so any further drift is red. Barkpark Studio's pointing dog was chosen as drawn on the decision page.
export const CLOSE_PAIRS = { 'barkpark-studio|portable-doc': { stitches: 40, why: 'the pointing pose was chosen as drawn; it and the running dog share the head and the trunk, and differ in the legs, the tail and the page' } }

export const TILE = { cells: 24, share: 0.8, corner: [4, 2, 1, 1] }
export const RING = '#6e6e6e'
export const DOG_ON_TILE = '#ffffff'
