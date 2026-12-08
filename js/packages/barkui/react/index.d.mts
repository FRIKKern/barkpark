import type { ComponentType, HTMLAttributes, RefAttributes } from 'react'

type PartProps = HTMLAttributes<HTMLElement> & RefAttributes<HTMLElement> & {
  disabled?: boolean
  required?: boolean
  invalid?: boolean
  readonly?: boolean
  pending?: boolean
  for?: string
  placeholder?: string
  orientation?: 'horizontal' | 'vertical'
  value?: string
  'default-value'?: string
  'pending-announcement'?: string
  onaction?: (event: CustomEvent<{ value?: string; waitUntil: (work: PromiseLike<unknown>) => void }>) => void
  [attribute: `data-${string}`]: string | number | boolean | undefined
}

type Part = ComponentType<PartProps>

export const Button: Part
export const TextField: Part
export const TextFieldInput: Part
export const TextFieldLabel: Part
export const TextFieldDescription: Part
export const TextFieldError: Part
export const Select: Part
export const SelectTrigger: Part
export const SelectValue: Part
export const SelectContent: Part
export const SelectItem: Part
export const SelectItemIndicator: Part
export const Dialog: Part
export const DialogTrigger: Part
export const DialogContent: Part
export const DialogTitle: Part
export const DialogDescription: Part
export const DialogClose: Part
export const Menu: Part
export const MenuTrigger: Part
export const MenuContent: Part
export const MenuItem: Part
export const Tabs: Part
export const TabsList: Part
export const TabsTab: Part
export const TabsPanel: Part
export const TabsIndicator: Part
