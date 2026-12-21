// The stamp of what the pictures in docs/images/ show. build/pictures.mjs
// writes it beside them when it retakes them; a fast test computes it again
// from the checkout and fails when the two differ, so a picture that no longer
// matches the code is red by name.
//
// The pictures show one part's section of the showroom (PICTURED), never the
// whole page, so the stamp covers only what draws that section: the part's own
// folder, the sheet, the base styles, the faces, the page code that lays a section out,
// the page's controls, the button registration, the UI SDK version, and the picture script itself with the
// pressed soft swatches it also takes. Another part's folder is
// not in it, so adding a part leaves the pictures true. The check's own code is
// not in it either: the pictures show the lights of the run they were taken
// after, and the showroom says when a light rests on code that changed.
import { createHash } from 'node:crypto'
import { existsSync, readdirSync, readFileSync } from 'node:fs'
import { join, relative } from 'node:path'
import { partsDir as defaultParts } from './parts.mjs'
import { root, tokensPath, uiSdkVersion } from './showroom.mjs'

export const PICTURED = 'button'
export const stampPath = join(root, 'docs', 'images', 'pictures.stamp')
// A retake that waits on purpose. While a run of sheet changes is under way the
// pictures are retaken once, after the last of them: pictures.pending holds
// exactly two lines, the stamp the code has now and then the task of that
// retake, and nothing else. It
// answers for the code only while its stamp is exactly the code's, so every
// change that moves the stamp writes it again on purpose; build/pictures.mjs
// deletes it when it retakes the pictures.
export const pendingPath = join(root, 'docs', 'images', 'pictures.pending')
// The pages that show the pictures; while a retake is pending each says so.
export const PICTURE_PAGES = ['README.md', 'QUALITY.md', 'docs/decisions/0006-one-focus-ring.md']
export const pendingNote = (task) => `pending a retake (${task})`

/** The pending retake as { stamp, task, lines }, or null when there is none. Lines are read as written, untrimmed;
    `lines` counts them (a last newline ends the last line), so a file of any other shape is red by its count. */
export function readPending(path = pendingPath) {
  if (!existsSync(path)) return null
  const lines = readFileSync(path, 'utf8').replace(/\n$/, '').split('\n')
  const [stamp = '', task = ''] = lines
  return { stamp, task, lines: lines.length }
}

const SHARED = [
  'css/base.css', 'build/page.mjs', 'build/showroom.mjs', 'build/showroom.css',
  'build/controls.mjs', 'build/react-face.mjs', 'react/components.mjs', 'build/sheet-waits.mjs', 'build/pictures.mjs',
  'build/pressed-soft.mjs', 'sdk/action/button.mjs', 'sdk/assets.mjs', 'sdk/registrations.mjs',
]

/** Every file the stamp reads, as [name, path]: the pictured part's folder, then the shared files and the sheet. */
export function stampedFiles(partsDir = defaultParts) {
  const dir = join(partsDir, PICTURED)
  const own = readdirSync(dir).filter((f) => !f.startsWith('.')).sort().map((f) => [`parts/${PICTURED}/${f}`, join(dir, f)])
  const fonts = readdirSync(join(root, 'fonts')).filter((f) => !f.startsWith('.')).sort().map((f) => [`fonts/${f}`, join(root, 'fonts', f)])
  return [...own, ...SHARED.map((f) => [f, join(root, f)]), ...fonts, [relative(root, tokensPath), tokensPath]]
}

export function pictureStamp({ partsDir = defaultParts, version = uiSdkVersion } = {}) {
  const h = createHash('sha256').update(`ui-sdk ${version}\n`)
  for (const [name, path] of stampedFiles(partsDir)) h.update(`${name}\n`).update(readFileSync(path)).update('\n')
  return h.digest('hex').slice(0, 16)
}
