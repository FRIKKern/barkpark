import type { ReactTestInstance, ReactTestRenderer, ReactTestRendererJSON } from 'react-test-renderer'

// Only descend through children. Mounted instances also point to their parents.
function leaves(node: unknown, out: string[]): void {
  if (typeof node === 'string' || typeof node === 'number') {
    out.push(String(node))
  } else if (Array.isArray(node)) {
    for (const child of node) leaves(child, out)
  } else if (node && typeof node === 'object' && 'children' in node) {
    leaves(node.children, out)
  }
}

function words(node: unknown): string {
  const out: string[] = []
  leaves(node, out)
  return out.join(' ')
}

export function treeText(tree: ReactTestRenderer): string {
  return words(tree.toJSON())
}

export function textOfInstance(instance: ReactTestInstance): string {
  return words(instance)
}

// Chat assertions need adjacent text runs joined without inserted spaces.
export function instanceText(node: ReactTestInstance | string): string {
  if (typeof node === 'string') return node
  return node.children.map(instanceText).join('')
}

type Host = ReactTestRendererJSON | ReactTestRendererJSON[] | string | null

// Conformance keeps a separator for every sibling, even empty hosts.
export function hostText(node: Host): string {
  if (node === null) return ''
  if (typeof node === 'string') return node
  const children = Array.isArray(node) ? node : node.children ?? []
  return children.map(hostText).join(' ')
}
