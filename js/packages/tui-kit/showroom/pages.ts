// Each part's stage, row for row as its example.html: the live controls where the web page has them,
// and the pinned rows (data-pin, inert) with the states held for viewing, in the example's own words.
// One file per part in showroom/pages/, as BarkUI keeps one folder per part.
import type { DemoRow } from './layout.ts'
import { page as autocomplete } from './pages/autocomplete.ts'
import { page as button } from './pages/button.ts'
import { page as checkbox } from './pages/checkbox.ts'
import { page as combobox } from './pages/combobox.ts'
import { page as command } from './pages/command.ts'
import { page as dialog } from './pages/dialog.ts'
import { page as emptyState } from './pages/empty-state.ts'
import { page as listRow } from './pages/list-row.ts'
import { page as menu } from './pages/menu.ts'
import { page as menubar } from './pages/menubar.ts'
import { page as messageBox } from './pages/message-box.ts'
import { page as numberInput } from './pages/number-input.ts'
import { page as passwordInput } from './pages/password-input.ts'
import { page as popover } from './pages/popover.ts'
import { page as radio } from './pages/radio.ts'
import { page as segmentedControl } from './pages/segmented-control.ts'
import { page as select } from './pages/select.ts'
import { page as slider } from './pages/slider.ts'
import { page as statusBadge } from './pages/status-badge.ts'
import { page as switchPage } from './pages/switch.ts'
import { page as tabs } from './pages/tabs.ts'
import { page as textField } from './pages/text-field.ts'
import { page as textarea } from './pages/textarea.ts'
import { page as toggle } from './pages/toggle.ts'
import { page as toolbar } from './pages/toolbar.ts'
import { page as tooltip } from './pages/tooltip.ts'
import { page as triggerMenu } from './pages/trigger-menu.ts'

export { get, resetStore, set, store } from './store.ts'

export const PAGES: Record<string, () => DemoRow[]> = {
  autocomplete: autocomplete,
  button: button,
  checkbox: checkbox,
  combobox: combobox,
  command: command,
  dialog: dialog,
  'empty-state': emptyState,
  'list-row': listRow,
  menu: menu,
  menubar: menubar,
  'message-box': messageBox,
  'number-input': numberInput,
  'password-input': passwordInput,
  popover: popover,
  radio: radio,
  'segmented-control': segmentedControl,
  select: select,
  slider: slider,
  'status-badge': statusBadge,
  switch: switchPage,
  tabs: tabs,
  'text-field': textField,
  textarea: textarea,
  toggle: toggle,
  toolbar: toolbar,
  tooltip: tooltip,
  'trigger-menu': triggerMenu,
}
