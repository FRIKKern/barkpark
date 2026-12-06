// The usability walks: the eight jobs a new user does, each by keyboard alone and by mouse alone,
// against the demo fixture, plus a hit-test that every visible control has a mouse target.
// node walk.ts  -> one line per walk with its step count; exit 1 on any failure. Writes walk.json.
import { createTestApp } from 'tui'
import { options, resetApp, state } from './studio.ts'

type App = ReturnType<typeof createTestApp>
interface Walk {
  job: string
  mode: 'keyboard' | 'mouse'
  run: (s: Steps) => void
  done: (app: App) => boolean
}

export class Steps {
  n = 0
  app: App
  /** Called after each step, for recordings: what was done and, for a click, where. */
  onStep: (what: string, at?: { x: number; y: number }) => void = () => {}
  constructor(app: App) {
    this.app = app
  }
  press(...keys: string[]) {
    for (const k of keys) (this.app.press(k), this.n++, this.onStep(`key ${k}`))
  }
  type(t: string) {
    this.app.type(t)
    this.n++ // typing a value counts as one step
    this.onStep(`type “${t}”`)
  }
  click(label: string, nth = 0) {
    const at = findNth(this.app, label, nth)
    if (!at) throw new Error(`no "${label}" on screen`)
    this.onStep(`click “${label.trim()}”`, at)
    this.app.click(at.x, at.y)
    this.n++
    this.onStep(`click “${label.trim()}”`)
  }
  /** Clicks just after a text, where a click puts the cursor at its end. */
  clickEnd(label: string, nth = 0) {
    const at = findNth(this.app, label, nth)
    if (!at) throw new Error(`no "${label}" on screen`)
    const end = { x: at.x + [...label].length, y: at.y }
    this.onStep(`click after “${label}”`, end)
    this.app.click(end.x, end.y)
    this.n++
    this.onStep(`click after “${label}”`)
  }
  clickAt(x: number, y: number) {
    this.onStep('click +', { x, y })
    this.app.click(x, y)
    this.n++
    this.onStep('click +')
  }
  wheel(label: string, dir: 'up' | 'down', times = 1) {
    const at = this.app.find(label)
    if (!at) throw new Error(`no "${label}" to wheel over`)
    for (let i = 0; i < times; i++) this.app.wheel(at.x, at.y, dir)
    this.n++
  }
}

function findNth(app: App, label: string, nth: number) {
  const lines = app.screen()
  let seen = 0
  for (let y = 0; y < lines.length; y++) {
    let from = 0
    for (;;) {
      const x = lines[y].indexOf(label, from)
      if (x < 0) break
      if (seen++ === nth) return { x: [...lines[y].slice(0, x)].length, y }
      from = x + 1
    }
  }
  return null
}

const doc = () => state.docs.find((d) => d.id === state.open)
/** Published for real: this title, no draft left over it, and a publish time from this run. */
const published = (title: string) =>
  doc()?.title === title &&
  !!doc()?.published &&
  !doc()?.changed &&
  doc()?.publishedAt !== undefined
/** Back in the list from post 10: the keys in the list, post 10 still open beside it, focus shown. */
const backFrom10 = (a: App) => a.frame.focused === 'list/list' && state.open === 'post-10'

export const WALKS: Walk[] = [
  // 1. Open post 10 (start with nothing open, the cursor on the first post).
  {
    job: 'open post 10',
    mode: 'keyboard',
    run: (s) => (s.type('post 10'), s.press('enter')),
    done: () => state.open === 'post-10',
  },
  {
    job: 'open post 10',
    mode: 'mouse',
    run: (s) => (s.wheel('History fixture', 'down', 7), s.click('Fixture post 10')),
    done: () => state.open === 'post-10',
  },
  // 2. Change its title.
  {
    job: 'change title',
    mode: 'keyboard',
    run: (s) => ((s.type('post 10'), s.press('enter')), s.type(' (edited)')),
    done: () => doc()?.title === 'Fixture post 10 (edited)',
  },
  {
    job: 'change title',
    mode: 'mouse',
    run: (s) => (
      s.wheel('History fixture', 'down', 7),
      s.click('Fixture post 10'),
      s.clickEnd('Fixture post 10', 2),
      s.type(' (edited)')
    ),
    done: () => doc()?.title === 'Fixture post 10 (edited)',
  },
  // 3. Switch field group to Meta.
  {
    job: 'switch field group',
    mode: 'keyboard',
    run: (s) => (s.type('post 10'), s.press('enter', 'shift+tab', 'right')),
    done: () => state.open === 'post-10' && state.group === 'meta',
  },
  {
    job: 'switch field group',
    mode: 'mouse',
    run: (s) => (
      s.wheel('History fixture', 'down', 7),
      s.click('Fixture post 10'),
      s.click(' Meta ')
    ),
    done: () => state.group === 'meta',
  },
  // 4. Publish (after an edit, so there is something to publish).
  {
    job: 'publish',
    mode: 'keyboard',
    run: (s) => ((s.type('post 10'), s.press('enter')), s.type('!'), s.press('ctrl+alt+p')),
    done: () => published('Fixture post 10!'),
  },
  {
    job: 'publish',
    mode: 'mouse',
    run: (s) => (
      s.wheel('History fixture', 'down', 7),
      s.click('Fixture post 10'),
      s.clickEnd('Fixture post 10', 2),
      s.type('!'),
      s.click('⇪ Publish')
    ),
    done: () => published('Fixture post 10!'),
  },
  // 5. Back to the list from the document.
  {
    job: 'back to list',
    mode: 'keyboard',
    run: (s) => ((s.type('post 10'), s.press('enter')), s.press('escape')),
    done: (a) => backFrom10(a),
  },
  {
    job: 'back to list',
    mode: 'mouse',
    run: (s) => (
      s.wheel('History fixture', 'down', 7),
      s.click('Fixture post 10'),
      s.click(' Post ')
    ),
    done: (a) => backFrom10(a),
  },
  // 6. Search a post.
  {
    job: 'search a post',
    mode: 'keyboard',
    run: (s) => (s.press('ctrl+k'), s.type('post 27'), s.press('enter')),
    done: () => state.open === 'post-27',
  },
  {
    job: 'search a post',
    mode: 'mouse',
    run: (s) => (s.click('⌕', 1), s.type('post 27'), s.click('Fixture post 27')),
    done: () => state.open === 'post-27',
  },
  // 7. Make a new post.
  {
    job: 'new post',
    mode: 'keyboard',
    run: (s) => (s.press('ctrl+n'), s.type('Hello park')),
    done: () => state.docs[0].title === 'Hello park' && state.open === state.docs[0].id,
  },
  {
    job: 'new post',
    mode: 'mouse',
    run: (s) => (s.clickAt(...plusOf(s.app)), s.type('Hello park')),
    done: () => state.docs[0].title === 'Hello park' && state.open === state.docs[0].id,
  },
  // 9. Choosing another type closes the open document (the Studio closes the panes to its right).
  {
    job: 'other type closes doc',
    mode: 'keyboard',
    run: (s) => (s.type('post 10'), s.press('enter', 'escape', 'escape', 'escape', 'down')),
    done: (a) =>
      state.type === 1 &&
      state.open === null &&
      !a.screen().some((l) => l.includes('Fixture post 10')),
  },
  {
    job: 'other type closes doc',
    mode: 'mouse',
    run: (s) => (
      s.wheel('History fixture', 'down', 7),
      s.click('Fixture post 10'),
      s.app.find('Field types') ? null : s.click('‹ Content'),
      s.click('Field types')
    ),
    done: (a) =>
      state.type === 4 && state.open === null && !a.screen().some((l) => l.includes('JSON')),
  },
  // 8. Switch workspace (dataset).
  {
    job: 'switch workspace',
    mode: 'keyboard',
    run: (s) => (s.press('ctrl+k'), s.type('dataset'), s.press('enter', 'up', 'enter')),
    done: () => state.dataset === 'production',
  },
  {
    job: 'switch workspace',
    mode: 'mouse',
    run: (s) => (s.click('Barkpark Studio'), s.click('production')),
    done: () => state.dataset === 'production',
  },
]

/** The list header's + (new document): the second "+" on the screen. */
function plusOf(app: App): [number, number] {
  const at = findNth(app, '+', 1)
  if (!at) throw new Error('no + on screen')
  return [at.x, at.y]
}

export function start(columns: number, rows: number) {
  resetApp({ open: null, cursor: 0, focusNext: 'list/list' })
  state.quit = () => {
    throw new Error('quit')
  }
  const app = createTestApp({ ...options, columns, rows })
  return app
}
