// Part metadata names BarkUI behaviors. Keep the component imports in order so
// the same custom elements are defined before the showroom runs the demos.
import action from './action.mjs'
import form from './form.mjs'
import navigation from './navigation.mjs'
import overlay from './overlay.mjs'

const behaviors = { ...action, ...form, ...navigation, ...overlay }

export const hasBehavior = (name) => typeof name === 'string' && Object.hasOwn(behaviors, name)

export function registrationImports(parts) {
  const specifiers = parts.flatMap((part) => part.json.imports.map((name) => behaviors[name]))
  return [...new Set(specifiers)].map((specifier) => `import ${JSON.stringify(specifier)}`)
}
