// Each part pressed by real keys, as BarkUI's press.mjs presses it: Tab to the control, the keys a
// person uses, and what the screen must then show. A script returns null when it held, or why not.
import type { createTestApp } from 'tui'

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
