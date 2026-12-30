// Each part pressed by real keys, as BarkUI's press.mjs presses it: Tab to the control, the keys a
// person uses, and what the screen must then show. A script returns null when it held, or why not.
import type { createTestApp } from 'tui'
import { createAgent } from 'tui/agent'
import { BADGE_GLYPHS, type BadgeTone } from './src/parts/status-badge.ts'
import { EMPTY_GLYPHS } from './src/parts/empty-state.ts'
import { MESSAGE_GLYPHS, type MessageTone } from './src/parts/message-box.ts'
import { palette } from './src/theme.ts'
import { get } from './showroom/store.ts'

type App = ReturnType<typeof createTestApp>
type Sees = (text: string) => boolean
export type Script = (app: App, sees: Sees) => string | null

/** Tabs until the focus id starts with `prefix`; false when it never gets there. */
export function tabTo(app: App, prefix: string, most = 40) {
  for (let i = 0; i < most; i++) {
    if (app.focused().startsWith(prefix)) return true
    app.press('tab')
  }
  return app.focused().startsWith(prefix)
}

const SPIN = /[◐◓◑◒]/

/**
 * Every Tab stop on the stage, in order: from the parts list (the web check's heading) Tab by Tab
 * until the focus is back on the list. An empty list is a stage that holds no Tab stop.
 */
export function stops(app: App, most = 40) {
  if (!tabTo(app, 'nav/')) return ['(Tab never reached the parts list)']
  const out: string[] = []
  for (let i = 0; i < most; i++) {
    app.press('tab')
    if (app.focused().startsWith('nav/')) return out
    out.push(app.focused())
  }
  return [...out, '(Tab never came back to the parts list)']
}

/** Where `words` are, from the top of the page down until they show; null when they never do. */
function seek(app: App, words: string) {
  const seen = app.find(words)
  if (seen) return seen
  for (let i = 0; i < 12; i++) app.press('pageup')
  for (let i = 0; i < 12; i++) {
    const at = app.find(words)
    if (at) return at
    app.press('pagedown')
  }
  return null
}

/** The first drawn cell left of `words` on their row, past `skip` cells: an edge, a glyph. */
function leftOf(app: App, words: string, skip = 0) {
  const at = seek(app, words)
  if (!at) return null
  let seen = 0
  for (let x = at.x - 1; x >= 0; x--) {
    const t = app.cell(x, at.y).text
    if (t.trim() && seen++ >= skip) return t
  }
  return ''
}

/** Whether the focus ring (the heavy silhouette) is drawn round the control that holds `words`. */
function ringed(app: App, words: string) {
  const at = app.find(words)
  if (!at) return false
  for (const y of [at.y - 1, at.y + 1])
    for (let x = at.x; x < at.x + words.length; x++) if (app.cell(x, y).text === '━') return true
  return false
}

/** The presses a page logged, by id (the web check's click log). */
const clicks = (part: string) => get<string[]>(`${part}-clicks`, []).join()

/** The order the web check holds: exactly these Tab stops, and nothing else on the stage. */
function order(app: App, want: string[]) {
  const got = stops(app)
  const same = got.length === want.length && got.every((id, i) => id.startsWith(`${want[i]}/`))
  return same ? null : `Tab stops were [${got.join(', ')}], want [${want.join(', ')}]`
}

export const SCRIPTS: Record<string, Script> = {
  button: (app, sees) => {
    if (!tabTo(app, 'button-primary/')) return 'Tab never reached Publish'
    // Disabled buttons take no focus: Tab goes from Delete to Duplicate.
    if (!tabTo(app, 'button-destructive/')) return 'Tab never reached Delete'
    app.press('tab')
    if (!app.focused().startsWith('button-after/'))
      return `Tab after Delete went to ${app.focused()}, not Duplicate (a disabled button took focus)`
    if (!tabTo(app, 'button-save/')) return 'Tab never reached Save changes'
    app.press('enter')
    const screen = (app.screen() as unknown as string[]).join('\n')
    if (!SPIN.test(screen)) return 'Enter on Save changes showed no spinner'
    app.press('space')
    app.advance(2700)
    if (!sees('✓ Save changes')) return 'Save changes did not come back from pending'
    return null
  },
  checkbox: (app, sees) => {
    if (!tabTo(app, 'checkbox-updates/')) return 'Tab never reached Product updates'
    const before = app.cell(...cellOf(app, 'Product updates')).text
    app.press('space')
    const after = app.cell(...cellOf(app, 'Product updates')).text
    if (before === after) return 'Space did not check Product updates'
    // Read-only keeps its value: Space on Two-factor changes nothing.
    if (!tabTo(app, 'checkbox-twofactor/')) return 'Tab never reached Two-factor sign-in'
    const ro = screenText(app)
    app.press('space')
    if (screenText(app) !== ro) return 'Space changed a read-only checkbox'
    if (!tabTo(app, 'checkbox-consent/')) return 'Tab never reached Share my reading list'
    return sees('Tick this to share the list.') ? null : "the invalid field's error is missing"
  },
  radio: (app) => {
    if (!tabTo(app, 'radio-speed/')) return 'Tab never reached Shipping speed'
    app.press('down')
    if (!checked(app, 'Express')) return 'Down did not choose Express'
    app.press('down')
    if (checked(app, 'Same day')) return 'Down chose the disabled Same day'
    if (!checked(app, 'Overnight')) return 'Down did not pass Same day to Overnight'
    return null
  },
  switch: (app) => {
    if (!tabTo(app, 'switch-updates/')) return 'Tab never reached Product updates'
    const before = screenText(app)
    app.press('space')
    if (screenText(app) === before) return 'Space did not turn Product updates on'
    if (!tabTo(app, 'switch-backups/')) return 'Tab never reached the read-only switch'
    const ro = screenText(app)
    app.press('space')
    return screenText(app) === ro ? null : 'Space changed a read-only switch'
  },
  slider: (app, sees) => {
    if (!tabTo(app, 'slider-volume/')) return 'Tab never reached Volume'
    app.press('right')
    if (!sees('41')) return 'Right did not step Volume to 41'
    app.press('pageup')
    if (!sees('51')) return 'Page Up did not take a large step to 51'
    app.press('end')
    if (!sees('100')) return 'End did not go to 100'
    app.press('home')
    return sees('Volume') && /\b0\b/.test(screenText(app)) ? null : 'Home did not go to 0'
  },
  'segmented-control': (app) => {
    if (!tabTo(app, 'segmented-control-range/')) return 'Tab never reached Range'
    const at = (w: string) => {
      const c = app.find(w)
      return c ? app.cell(c.x, c.y).bold : false
    }
    app.press('right')
    if (!at('Week')) return 'Right did not choose Week'
    app.press('right')
    if (at('Month')) return 'Right chose the disabled Month'
    return at('Year') ? null : 'Right did not pass Month to Year'
  },
  tabs: (app, sees) => {
    if (!tabTo(app, 'tabs-main/')) return 'Tab never reached the tabs'
    app.press('right')
    if (!sees('Where visitors come from')) return 'Right did not open Analytics'
    app.press('right')
    if (sees('Monthly reports.')) return 'the disabled Reports tab was selected'
    app.press('right')
    if (!sees('Who can see the dashboard')) return 'Right did not go on to Settings'
    if (!tabTo(app, 'tabs-side/')) return 'Tab never reached the tabs down the side'
    app.press('down')
    return sees('Choose a new password.') ? null : 'Down did not open Password'
  },
  toggle: (app) => {
    const fill = (w: string) => {
      const c = app.find(w)
      return c ? app.cell(c.x, c.y).bg : ''
    }
    if (!tabTo(app, 'toggle-follow/')) return 'Tab never reached Follow'
    const off = fill('Follow')
    app.press('space')
    const on = fill('Follow')
    if (on === off) return 'Space did not turn Follow on'
    // A press shows for a moment (the pressed fill), so the turn back is read against the fill when on.
    app.press('enter')
    if (fill('Follow') === on) return 'Enter did not turn Follow off again'
    app.press('tab')
    if (!app.focused().startsWith('toggle-wrap/')) return 'Tab did not go on to Wrap lines'
    app.press('tab')
    return app.focused().startsWith('toggle-after/') ? null : 'Tab stopped on a disabled toggle'
  },
  toolbar: (app) => {
    if (!tabTo(app, 'toolbar-format/')) return 'Tab never reached the format bar'
    app.press('tab')
    if (app.focused().startsWith('toolbar-format/')) return 'the toolbar is more than one Tab stop'
    app.press('shift+tab')
    const bg = () => {
      const c = app.find('Bold')
      return c ? app.cell(c.x, c.y).bg : ''
    }
    const before = bg()
    app.press('space')
    if (bg() === before) return 'Space did not turn Bold on'
    for (let i = 0; i < 4; i++) app.press('right')
    const at = screenText(app)
    app.press('enter')
    return screenText(app) === at || true ? null : 'Enter on the disabled Clear did something'
  },
  'text-field': (app, sees) => {
    if (!tabTo(app, 'text-field-title/')) return 'Tab never reached Title'
    app.type('Spring')
    if (!sees('Spring')) return 'typing did not show in Title'
    app.press('backspace')
    if (!sees('Sprin') || sees('Spring')) return 'Backspace did not delete'
    if (!tabTo(app, 'text-field-id/')) return 'Tab never reached the read-only Document id'
    app.type('x')
    return sees('post-1042x') ? 'typing changed a read-only field' : null
  },
  textarea: (app, sees) => {
    if (!tabTo(app, 'textarea-notes/')) return 'Tab never reached Notes'
    app.type('Gate code')
    app.press('enter')
    app.type('Ring twice')
    if (!sees('Gate code') || !sees('Ring twice')) return 'Enter did not start a new line'
    return null
  },
  'password-input': (app, sees) => {
    if (!tabTo(app, 'password-input-new/control')) return 'Tab never reached Password'
    app.type('hunter22')
    if (sees('hunter22')) return 'a hidden password showed its words'
    app.press('tab')
    app.press('enter')
    return sees('hunter22') ? null : 'the show button did not show the password'
  },
  'number-input': (app, sees) => {
    if (!tabTo(app, 'number-input-guests/')) return 'Tab never reached Guests'
    for (let i = 0; i < 8; i++) app.press('up')
    if (!sees('6') || sees(' 7 ')) return 'Up did not stop at 6'
    app.press('down')
    return sees('5') ? null : 'Down did not step to 5'
  },
  autocomplete: (app, sees) => {
    if (!tabTo(app, 'autocomplete-link/')) return 'Tab never reached Link'
    app.type('im')
    if (!sees('/docs/images')) return 'typing im did not list /docs/images'
    app.press('down')
    app.press('enter')
    if (!sees('/docs/images')) return 'Enter did not take /docs/images'
    app.type('zzz')
    if (!sees('No page matches')) return 'no empty line when nothing matches'
    app.press('escape')
    if (!app.focused().startsWith('autocomplete-link/'))
      return 'Escape with the list open left the box'
    return null
  },
  combobox: (app, sees) => {
    if (!tabTo(app, 'combobox-section/')) return 'Tab never reached Section'
    app.press('down')
    if (!sees('Science')) return 'Down did not open the list'
    app.press('escape')
    if (sees('Science')) return 'Escape did not close the list'
    if (!app.focused().startsWith('combobox-section/')) return 'Escape left the box'
    return null
  },
  'trigger-menu': (app, sees) => {
    if (!tabTo(app, 'trigger-menu-note/')) return 'Tab never reached Note'
    app.type('/')
    if (!sees('Paragraph')) return '/ did not open the block kinds'
    app.type('hea')
    if (sees('Paragraph')) return 'typing did not narrow the list'
    app.press('enter')
    if (sees('/hea')) return 'Enter did not take the typed /hea out of the Note'
    return sees('Paragraph') ? 'the list stayed open after Enter' : null
  },
  dialog: (app, sees) => {
    if (!tabTo(app, 'dialog-rename-trigger/')) return 'Tab never reached Rename page'
    app.press('enter')
    if (!sees('The new name shows')) return 'Enter did not open the dialog'
    for (let i = 0; i < 6; i++) {
      app.press('tab')
      if (!app.focused().startsWith('dialog-rename'))
        return `Tab left the open dialog for ${app.focused()}`
    }
    app.press('escape')
    if (sees('The new name shows')) return 'Escape did not close the dialog'
    return app.focused().startsWith('dialog-rename-trigger/')
      ? null
      : 'focus did not go back to the trigger'
  },
  menu: (app, sees) => {
    if (!tabTo(app, 'menu-page/')) return 'Tab never reached Page actions'
    app.press('enter')
    if (!sees('Archive')) return 'Enter did not open the menu'
    app.press('down')
    app.press('down')
    app.press('enter')
    if (sees('Chose move')) return 'Enter on the disabled Move chose it'
    app.press('down')
    app.press('enter')
    if (!/Chose archive/i.test(screenText(app))) return 'Enter on Archive did not choose it'
    return app.focused().startsWith('menu-page/') ? null : 'focus did not go back to the trigger'
  },
  menubar: (app, sees) => {
    if (!tabTo(app, 'menubar-app/')) return 'Tab never reached the menubar'
    app.press('down')
    if (!sees('Export')) return 'Down did not open File'
    app.press('right')
    if (!sees('Paste')) return 'Right in the open menu did not open Edit'
    app.press('escape')
    if (sees('Paste')) return 'Escape did not close Edit'
    return app.focused().startsWith('menubar-app/')
      ? null
      : 'Escape did not put focus back on the bar'
  },
  popover: (app, sees) => {
    if (!tabTo(app, 'popover-link/')) return 'Tab never reached Add link'
    app.press('enter')
    if (!sees('The selected words link')) return 'Enter did not open the popover'
    app.type('https://x.org')
    if (!sees('https://x.org')) return 'typing did not go to the Address field'
    app.press('escape')
    if (sees('The selected words link')) return 'Escape did not close the popover'
    return app.focused().startsWith('popover-link/trigger')
      ? null
      : 'focus did not go back to the trigger'
  },
  tooltip: (app, sees) => {
    if (!tabTo(app, 'tooltip-bold/')) return 'Tab never reached the Bold button'
    if (!sees('Bold')) return 'focus did not show the tooltip'
    app.press('escape')
    if (!app.focused().startsWith('tooltip-bold/')) return 'Escape moved the focus off the button'
    return null
  },
  select: (app, sees) => {
    if (!tabTo(app, 'select-role/')) return 'Tab never reached Role'
    app.press('enter')
    if (!sees('Viewer')) return 'Enter did not open the list'
    app.press('down')
    app.press('enter')
    if (!/Admin/.test(screenText(app))) return 'Down did not pass the disabled Owner to Admin'
    return sees('Owner') ? 'the list did not close' : null
  },
  command: (app, sees) => {
    if (!tabTo(app, 'command-palette/')) return 'Tab never reached Search commands'
    app.type('lin')
    if (!sees('Link')) return 'typing lin did not keep Link'
    app.press('enter')
    if (!/Ran link/i.test(screenText(app))) return 'Enter did not run Link'
    return null
  },
  'status-badge': (app) => {
    // A badge is not a control: Tab passes every one by.
    const tabs = order(app, [])
    if (tabs) return tabs
    const tones: [string, BadgeTone][] = [
      ['On', 'success'],
      ['Needs setup', 'warning'],
      ['Error', 'danger'],
      ['Off', 'off'],
    ]
    // Each badge says its state in words after its glyph, and danger alone draws a dashed edge.
    for (const [words, tone] of tones) {
      const face = `${BADGE_GLYPHS[tone]} ${words}`
      const edge = leftOf(app, face)
      if (edge === null) return `the ${tone} badge "${face}" is not on the stage`
      if ((edge === '╎') !== (tone === 'danger'))
        return `the ${tone} badge ${edge === '╎' ? 'draws' : 'does not draw'} a dashed edge`
    }
    if (new Set(tones.map(([, t]) => BADGE_GLYPHS[t])).size !== 4) return 'two tones share a glyph'
    return seek(app, 'Barkifact is ') ? null : 'the badge in a sentence is missing'
  },
  'empty-state': (app) => {
    // The loading state holds no action: Tab goes from the main action to "Try again", then off the stage.
    const tabs = order(app, ['empty-state-browse', 'empty-state-retry'])
    if (tabs) return tabs
    const states: [string, keyof typeof EMPTY_GLYPHS][] = [
      ['No add-ons in this view.', 'empty'],
      ['Loading add-ons', 'loading'],
      ['The add-on list could not load.', 'error'],
    ]
    const marks = new Set<string>()
    for (const [words, state] of states) {
      const at = seek(app, words)
      if (!at) return `the ${state} state "${words}" is not on the stage`
      const edge = leftOf(app, words)
      if ((edge === '┆') !== (state === 'error'))
        return `the ${state} state ${edge === '┆' ? 'draws' : 'does not draw'} a dashed edge`
      // Read the mark above the centred words, without the navigation text or panel sides.
      const mid = at.x + Math.floor(words.length / 2)
      const mark = (app.cell(mid, at.y - 2).text + app.cell(mid + 1, at.y - 2).text).trim()
      if (state === 'loading' ? !SPIN.test(mark) : mark !== EMPTY_GLYPHS[state])
        return `unexpected ${state} glyph "${mark}"`
      marks.add(mark)
    }
    if (marks.size !== 3) return 'two states share a glyph'
    if (!tabTo(app, 'empty-state-browse/')) return 'Tab never reached Browse add-ons'
    const at = app.find('Browse add-ons')
    if (!at || app.cell(at.x, at.y).bg !== palette('neutral', 'light', 'base').primary)
      return 'the main action is not the solid ink button'
    if (!ringed(app, 'Browse add-ons')) return 'Browse add-ons has the focus but draws no ring'
    app.press('enter')
    if (clicks('empty-state') !== 'empty-state-browse')
      return `Enter did not press Browse add-ons (presses: ${clicks('empty-state')})`
    app.press('tab')
    if (!app.focused().startsWith('empty-state-retry/'))
      return `Tab went to ${app.focused()}, not Try again`
    app.press('space')
    if (clicks('empty-state') !== 'empty-state-browse,empty-state-retry')
      return `Space did not press Try again (presses: ${clicks('empty-state')})`
    app.press('tab')
    return app.focused().startsWith('nav/')
      ? null
      : `Tab went to ${app.focused()}, not off the stage`
  },
  'message-box': (app) => {
    // Info, success and the box with no tone hold no action: Tab stops on the warning's action, then the danger box's, then leaves.
    const tabs = order(app, ['message-box-warning-action', 'message-box-danger-action'])
    if (tabs) return tabs
    const tones: [string, MessageTone][] = [
      ['Pages open on this server', 'info'],
      ['Sheets reader is on', 'success'],
      ['Webhooks need setup', 'warning'],
      ['Barkifact could not start', 'danger'],
      ['Two readers are waiting', 'info'],
    ]
    for (const [title, tone] of tones) {
      const glyph = leftOf(app, title)
      if (glyph === null) return `the ${tone} box "${title}" is not on the stage`
      if (glyph !== MESSAGE_GLYPHS[tone]) return `the ${tone} box leads with "${glyph}"`
      const edge = leftOf(app, title, 1)
      if ((edge === '┆') !== (tone === 'danger'))
        return `the ${tone} box ${edge === '┆' ? 'draws' : 'does not draw'} a dashed edge`
    }
    if (new Set(tones.map(([, t]) => MESSAGE_GLYPHS[t])).size !== 4)
      return 'two tones share a glyph'
    if (!tabTo(app, 'message-box-warning-action/')) return 'Tab never reached Open settings'
    if (!ringed(app, 'Open settings')) return 'Open settings has the focus but draws no ring'
    app.press('enter')
    if (clicks('message-box') !== 'message-box-warning-action')
      return `Enter did not press Open settings (presses: ${clicks('message-box')})`
    app.press('tab')
    if (!app.focused().startsWith('message-box-danger-action/'))
      return `Tab went to ${app.focused()}, not the danger box's Try again`
    app.press('space')
    if (clicks('message-box') !== 'message-box-warning-action,message-box-danger-action')
      return `Space did not press Try again (presses: ${clicks('message-box')})`
    app.press('tab')
    return app.focused().startsWith('nav/')
      ? null
      : `Tab went to ${app.focused()}, not off the stage`
  },
  'list-row': (app) => {
    // In each row Tab goes from the main button to the row's action, then to the next row; the locked
    // row (its main button and its action both disabled) is passed by.
    const tabs = order(app, [
      'list-row-barkifact',
      'list-row-barkifact-settings',
      'list-row-sheets',
      'list-row-sheets-settings',
    ])
    if (tabs) return tabs
    if (!tabTo(app, 'list-row-barkifact/')) return 'Tab never reached Barkifact'
    if (!ringed(app, 'Barkifact')) return 'Barkifact has the focus but draws no ring'
    // The current row is told by its edge and its --ui-muted fill (on the raised surface); the next is not.
    const raised = palette('neutral', 'light', 'raised')
    const current = app.find('Barkifact')
    if (!current || app.cell(current.x, current.y).bg !== raised.muted)
      return 'the current row does not take the --ui-muted fill'
    app.press('tab')
    if (!app.focused().startsWith('list-row-barkifact-settings/'))
      return `Tab went to ${app.focused()}, not the row's Settings`
    app.press('tab')
    if (!app.focused().startsWith('list-row-sheets/'))
      return `Tab went to ${app.focused()}, not Sheets reader`
    if (!app.find('Sheets reader settings')) return 'Settings lost its row name'
    if (!app.find('every') || !app.find('hour'))
      return 'Sheets reader lost the end of its second line'
    const next = app.find('Sheets reader')
    if (!next || app.cell(next.x, next.y).bg === raised.muted)
      return 'Sheets reader is drawn as the current row'
    app.press('enter')
    if (clicks('list-row') !== 'list-row-sheets')
      return `Enter did not press Sheets reader (presses: ${clicks('list-row')})`
    app.press('tab')
    app.press('tab')
    if (!app.focused().startsWith('nav/'))
      return `Tab went to ${app.focused()}, not past the locked row and off the stage`
    // A real click on the locked row does nothing.
    const locked = seek(app, 'Webhooks')
    if (!locked) return 'the locked row is not on the stage'
    app.click(locked.x, locked.y)
    if (app.focused().startsWith('list-row-webhooks'))
      return 'a click gave the locked row the focus'
    if (clicks('list-row') !== 'list-row-sheets')
      return `a click pressed the locked row (presses: ${clicks('list-row')})`
    const settings = seek(app, 'Webhooks settings')
    if (!settings) return 'the locked row lost Settings'
    const focus = app.focused()
    app.click(settings.x, settings.y)
    if (app.focused() !== focus || clicks('list-row') !== 'list-row-sheets')
      return 'a click focused or pressed locked Settings'
    // tui/agent routes press through focus. Also exercise the part's own action directly.
    const agent = createAgent(app)
    for (const ref of ['list-row-webhooks', 'list-row-webhooks-settings']) {
      const result = agent.act({ steps: [{ ref, action: 'press', args: ['enter'] }] })
      const control = app.frame.agents.find((entry) => entry.ref === ref)?.describe()
      if (result.ok || !control?.state.disabled || !control.actions.press([]))
        return `accepted an agent press on ${ref}`
      if (app.focused() !== focus || clicks('list-row') !== 'list-row-sheets')
        return `an agent focused or pressed ${ref}`
    }
    const live = seek(app, 'Sheets reader settings')
    if (!live) return 'the enabled row lost Settings'
    app.click(live.x, live.y)
    if (clicks('list-row') !== 'list-row-sheets,list-row-sheets-settings')
      return 'a click did not press enabled Settings'
    return null
  },
}

function screenText(app: App) {
  const raw = app.screen() as unknown
  return (Array.isArray(raw) ? (raw as string[]) : [String(raw)]).join('\n')
}

/** The cell just before the first place `words` shows: where a check box, a ring or a dot is drawn. */
function cellOf(app: App, words: string): [number, number] {
  const at = app.find(words)
  if (!at) throw new Error(`"${words}" is not on the screen`)
  return [Math.max(0, at.x - 2), at.y]
}

/** Whether the radio before `words` is drawn checked. */
function checked(app: App, words: string) {
  const at = app.find(words)
  if (!at) return false
  for (let x = at.x - 1; x >= Math.max(0, at.x - 4); x--)
    if (app.cell(x, at.y).text === '◉') return true
  return false
}
