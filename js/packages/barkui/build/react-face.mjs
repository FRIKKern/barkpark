// Project the authored stage into React before UI SDK upgrades either face.
// Keep example.html as the source for the Web face and the no-script print.
import { createElement } from 'react'
import { flushSync } from 'react-dom'
import { createRoot } from 'react-dom/client'
import { componentForTag } from '../react/components.mjs'

const NAMES = {
  checked: 'defaultChecked', class: 'className', for: 'htmlFor', popovertarget: 'popoverTarget', popovertargetaction: 'popoverTargetAction',
  readonly: 'readOnly', 'stroke-linecap': 'strokeLinecap', 'stroke-width': 'strokeWidth', tabindex: 'tabIndex',
}
const BOOLEAN = new Set(['defaultChecked', 'disabled', 'hidden', 'inert', 'readOnly', 'required'])

function renderNode(node, key) {
  if (node.nodeType === Node.TEXT_NODE) return node.data
  if (node.nodeType === Node.COMMENT_NODE) return null
  const tag = node.localName
  const props = { key }
  for (const { name, value } of node.attributes) {
    if (tag.includes('-')) {
      props[name] = name === 'hidden' && value === '' ? true : value
    } else {
      const prop = tag === 'input' && name === 'value' ? 'defaultValue' : NAMES[name] ?? name
      props[prop] = BOOLEAN.has(prop) ? true : value
    }
  }
  return createElement(componentForTag(tag) ?? tag, props, ...Array.from(node.childNodes, renderNode))
}

function withoutComments(stage) {
  const copy = stage.cloneNode(true)
  const comments = document.createTreeWalker(copy, NodeFilter.SHOW_COMMENT)
  const remove = []
  while (comments.nextNode()) remove.push(comments.currentNode)
  for (const comment of remove) comment.remove()
  return copy
}

export function mountReactFaces() {
  const face = new URLSearchParams(location.search).get('face') === 'web' ? 'web' : 'react'
  for (const stage of document.querySelectorAll('[data-react-face]')) {
    if (face === 'react') {
      const authored = withoutComments(stage)
      const root = createRoot(stage)
      flushSync(() => root.render(Array.from(authored.childNodes, renderNode)))
      if (!authored.isEqualNode(stage)) throw new Error(`React markup differs from the web markup for ${stage.dataset.part}`)
    }
    stage.dataset.reactFace = face
  }
}
