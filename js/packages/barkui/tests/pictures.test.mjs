import { appendFileSync, cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import { partsDir } from '../build/parts.mjs'
import { PICTURE_PAGES, PICTURED, pendingNote, pictureStamp, readPending, stampedFiles, stampPath } from '../build/picture-stamp.mjs'
import { root } from '../build/showroom.mjs'

/** 'ok', or what is wrong: `taken` is the stamp beside the pictures, `pending` the pending retake or null, `now` the code's stamp. */
function verdict(taken, pending, now) {
  if (!pending) return taken === now ? 'ok' : `the pictures are stamped ${taken}, the code is ${now}, and no retake is pending`
  if (taken === now) return 'the pictures are fresh, so docs/images/pictures.pending must go'
  if (pending.lines !== 2) return `docs/images/pictures.pending holds ${pending.lines} lines; it holds exactly two, the stamp and then the task`
  if (pending.stamp !== now) return `the pending retake names ${pending.stamp}, the code is ${now}: write the code's stamp into docs/images/pictures.pending on purpose`
  if (!/^task-[0-9a-f]{16}$/.test(pending.task)) return `the pending retake names no task (${JSON.stringify(pending.task)})`
  return 'ok'
}

/** A scratch parts folder holding the pictured part, and whatever `more` adds to it. */
function scratch(more = () => {}) {
  const dir = mkdtempSync(join(tmpdir(), 'barkui-pictures-'))
  cpSync(join(partsDir, PICTURED), join(dir, PICTURED), { recursive: true })
  more(dir)
  return dir
}

describe('the pictures in docs/images', () => {
  it('match the code that draws what they show, or a pending retake names exactly that code (retake with node build/pictures.mjs after build and check when this fails)', () => {
    expect(verdict(readFileSync(stampPath, 'utf8').trim(), readPending(), pictureStamp())).toBe('ok')
  })

  it('say on every page that shows them when a retake is pending, and only then', () => {
    const pending = readPending()
    for (const page of PICTURE_PAGES) {
      const text = readFileSync(join(root, page), 'utf8')
      if (pending) expect(text, page).toContain(pendingNote(pending.task))
      else expect(text, page).not.toContain('pending a retake')
    }
  })

  it('are red when the pending stamp is not the code\'s, or when a fresh stamp sits beside a pending one', () => {
    const now = pictureStamp(), task = 'task-febe238c54179a9d'
    expect(verdict('0000000000000000', null, now)).not.toBe('ok')
    expect(verdict('0000000000000000', { stamp: now, task, lines: 2 }, now)).toBe('ok')
    expect(verdict('0000000000000000', { stamp: '1111111111111111', task, lines: 2 }, now)).not.toBe('ok')
    expect(verdict(now, { stamp: now, task, lines: 2 }, now)).not.toBe('ok')
    expect(verdict('0000000000000000', { stamp: now, task: '', lines: 2 }, now)).not.toBe('ok')
    expect(verdict('0000000000000000', { stamp: now, task, lines: 3 }, now)).not.toBe('ok')
    expect(verdict(now, null, now)).toBe('ok')
  })

  it('read docs/images/pictures.pending as exactly two lines, the stamp and then the task, and are red on any other line', () => {
    const now = pictureStamp(), task = 'task-febe238c54179a9d'
    const dir = mkdtempSync(join(tmpdir(), 'barkui-pending-'))
    const read = (text) => {
      writeFileSync(join(dir, 'pictures.pending'), text)
      return verdict('0000000000000000', readPending(join(dir, 'pictures.pending')), now)
    }
    try {
      expect(read(`${now}\n${task}\n`)).toBe('ok')
      expect(read(`${now}\n${task}`)).toBe('ok')
      expect(read(`${now}\n${task}\nmore words\n`)).not.toBe('ok')
      expect(read(`${now}\n${task}\n\n`)).not.toBe('ok')
      expect(read(`\n${now}\n${task}\n`)).not.toBe('ok')
      expect(read(`${now} \n${task}\n`)).not.toBe('ok')
      expect(read(`${now}\n`)).not.toBe('ok')
    } finally {
      rmSync(dir, { recursive: true, force: true })
    }
  })

  it('stay true when another part is added', () => {
    const one = scratch()
    const two = scratch((dir) => cpSync(join(partsDir, PICTURED), join(dir, 'copy'), { recursive: true }))
    try {
      expect(pictureStamp({ partsDir: two })).toBe(pictureStamp({ partsDir: one }))
      expect(stampedFiles(two).filter(([name]) => name.startsWith('parts/') && !name.startsWith(`parts/${PICTURED}/`))).toEqual([])
    } finally {
      for (const d of [one, two]) rmSync(d, { recursive: true, force: true })
    }
  })

  it('go stale when the pictured part or the UI SDK version changes', () => {
    const one = scratch()
    const changed = scratch((dir) => appendFileSync(join(dir, PICTURED, 'part.css'), '\n/* a change */\n'))
    try {
      expect(pictureStamp({ partsDir: changed })).not.toBe(pictureStamp({ partsDir: one }))
      expect(pictureStamp({ partsDir: one, version: '0.0.0' })).not.toBe(pictureStamp({ partsDir: one }))
    } finally {
      for (const d of [one, changed]) rmSync(d, { recursive: true, force: true })
    }
  })
})
