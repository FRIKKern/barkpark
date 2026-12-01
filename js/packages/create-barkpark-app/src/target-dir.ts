import { promises as fs } from 'node:fs'
import path from 'node:path'

/**
 * What `ensureTargetEmpty` observed about the target path BEFORE the scaffold
 * touched the filesystem. `cleanupPartialScaffold` needs this to know what it
 * is allowed to delete: only bytes this run wrote, never a path the user owned.
 */
export interface TargetDirState {
  /** Absolute path the scaffold writes into. */
  targetDir: string
  /** True when the path did not exist at guard time — this run creates it. */
  createdByRun: boolean
  /**
   * Entries the guard found and allowed (see `ALLOWED_EXISTING_ENTRIES`), e.g.
   * the `.git` of `git init my-site`. They belong to the user: cleanup skips them.
   */
  keep: string[]
}

/**
 * Entries a target folder may already hold. Same idea as create-next-app: a
 * fresh `git init`, editor folders, OS litter and a licence do not make a
 * folder a project. No template writes any of these names at its top level
 * (pinned by tests/target-dir.test.ts), so the user's copy is always kept.
 */
export const ALLOWED_EXISTING_ENTRIES: readonly string[] = [
  '.git',
  '.DS_Store',
  'Thumbs.db',
  '.idea',
  '.vscode',
  '.gitattributes',
  'LICENSE',
]

/**
 * Refuse to scaffold into a directory that holds anything beyond
 * `ALLOWED_EXISTING_ENTRIES`.
 *
 * Runs BEFORE any mkdir/copy, so a pre-existing user project aborts the run
 * untouched. Returns the state the cleanup path needs.
 */
export async function ensureTargetEmpty(targetDir: string): Promise<TargetDirState> {
  try {
    const entries = await fs.readdir(targetDir)
    if (entries.some((entry) => !ALLOWED_EXISTING_ENTRIES.includes(entry))) {
      throw new Error(`Target directory "${targetDir}" is not empty.`)
    }
    return { targetDir, createdByRun: false, keep: entries }
  } catch (err) {
    const code = (err as NodeJS.ErrnoException).code
    if (code === 'ENOENT') return { targetDir, createdByRun: true, keep: [] }
    if (code === 'ENOTDIR')
      throw new Error(`Target path "${targetDir}" exists and is not a directory.`)
    throw err
  }
}

/**
 * Remove what a failed scaffold left behind, so the immediate retry is not
 * blocked by `ensureTargetEmpty` seeing a half-copied tree.
 *
 * Deletes the path itself ONLY when this run created it and it is a real
 * directory. A path the user made (or a symlink to one) keeps existing — only
 * its entries go — because the guard above already proved it held nothing but
 * the `keep` entries, which stay; everything else inside was written by this run.
 * And if a symlink now stands where the guard saw NOTHING, this touches
 * nothing at all: that link is not something this run created.
 */
export async function cleanupPartialScaffold(state: TargetDirState): Promise<void> {
  const { targetDir, createdByRun, keep } = state

  let isSymlink = false
  try {
    isSymlink = (await fs.lstat(targetDir)).isSymbolicLink()
  } catch (err) {
    if ((err as NodeJS.ErrnoException).code === 'ENOENT') return
    throw err
  }

  if (createdByRun) {
    // This run only ever `mkdir`s the target, so a SYMLINK standing where the
    // guard saw nothing was put there by something else between the guard and
    // now. Whatever it points at is not ours to empty — back off entirely and
    // let the retry's not-empty guard speak instead.
    if (isSymlink) return
    await fs.rm(targetDir, { recursive: true, force: true })
    return
  }

  let entries: string[]
  try {
    entries = await fs.readdir(targetDir)
  } catch (err) {
    // A dangling symlink has nothing inside it to clean.
    if ((err as NodeJS.ErrnoException).code === 'ENOENT') return
    throw err
  }
  for (const entry of entries) {
    if (keep.includes(entry)) continue
    await fs.rm(path.join(targetDir, entry), { recursive: true, force: true })
  }
}
