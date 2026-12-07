// React owns the markup. The same UI SDK custom elements own its behavior.
import { createElement } from 'react'

const components = new Map()

function part(name, tag) {
  function Component(props) {
    return createElement(tag, props)
  }
  Component.displayName = name
  components.set(tag, Component)
  return Component
}

export const Button = part('Button', 'ui-button')
export const TextField = part('TextField', 'ui-field')
export const TextFieldInput = part('TextFieldInput', 'ui-input')
export const TextFieldLabel = part('TextFieldLabel', 'ui-field-label')
export const TextFieldDescription = part('TextFieldDescription', 'ui-field-description')
export const TextFieldError = part('TextFieldError', 'ui-field-error')
export const Select = part('Select', 'ui-select')
export const SelectTrigger = part('SelectTrigger', 'ui-select-trigger')
export const SelectValue = part('SelectValue', 'ui-select-value')
export const SelectContent = part('SelectContent', 'ui-select-content')
export const SelectItem = part('SelectItem', 'ui-select-item')
export const SelectItemIndicator = part('SelectItemIndicator', 'ui-select-item-indicator')
export const Dialog = part('Dialog', 'ui-dialog')
export const DialogTrigger = part('DialogTrigger', 'ui-dialog-trigger')
export const DialogContent = part('DialogContent', 'ui-dialog-content')
export const DialogTitle = part('DialogTitle', 'ui-dialog-title')
export const DialogDescription = part('DialogDescription', 'ui-dialog-description')
export const DialogClose = part('DialogClose', 'ui-dialog-close')
export const Menu = part('Menu', 'ui-menu')
export const MenuTrigger = part('MenuTrigger', 'ui-menu-trigger')
export const MenuContent = part('MenuContent', 'ui-menu-content')
export const MenuItem = part('MenuItem', 'ui-menu-item')
export const Tabs = part('Tabs', 'ui-tabs')
export const TabsList = part('TabsList', 'ui-tabs-list')
export const TabsTab = part('TabsTab', 'ui-tabs-tab')
export const TabsPanel = part('TabsPanel', 'ui-tabs-panel')
export const TabsIndicator = part('TabsIndicator', 'ui-tabs-indicator')

export const componentForTag = (tag) => components.get(tag)
