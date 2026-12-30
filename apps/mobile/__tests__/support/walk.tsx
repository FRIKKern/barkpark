// Inspect the pure renderers' element trees without mounting a native host.
import type { ReactElement, ReactNode } from 'react'

type Props = Record<string, unknown>

export interface Walk {
  text: string
  styles: Props[]
  /** All elements in tree order, including opaque leaves. */
  elements: { type: unknown; props: Props }[]
  readonly types: unknown[]
  readonly opaque: number
  opaqueProps: Props[]
  presses: (() => void)[]
  labels: string[]
  /** Deepest nesting of horizontal scrollers on any one path. */
  scrollDepth: number
}

export function isElement(node: unknown): node is ReactElement {
  return !!node && typeof node === 'object' && 'props' in node && '$$typeof' in node
}

export function flattenStyle(raw: unknown): Props {
  const parts = Array.isArray(raw) ? raw : [raw]
  return Object.assign({}, ...parts.filter(Boolean)) as Props
}

/** Stateful leaves such as MermaidIsland count, but their children and
 * styles belong to the component, outside the pure renderer's output. */
export type Opaque = readonly unknown[]

export function walk(node: ReactNode, opaque: Opaque = [], accepts = isElement): Walk {
  const acc: Walk = {
    text: '',
    styles: [],
    elements: [],
    get types() { return this.elements.map((el) => el.type) },
    opaqueProps: [],
    get opaque() { return this.opaqueProps.length },
    presses: [],
    labels: [],
    scrollDepth: 0,
  }

  function walkNode(child: ReactNode, depth: number): void {
    if (typeof child === 'string' || typeof child === 'number') {
      acc.text += String(child)
      return
    }
    if (Array.isArray(child)) {
      for (const item of child) walkNode(item, depth)
      return
    }
    if (!accepts(child)) return
    const props = child.props as Props
    acc.elements.push({ type: child.type, props })
    if (opaque.includes(child.type)) {
      acc.opaqueProps.push(props)
      return
    }
    if (props.style !== undefined) acc.styles.push(flattenStyle(props.style))
    if (typeof props.onPress === 'function') acc.presses.push(props.onPress as () => void)
    if (typeof props.accessibilityLabel === 'string') acc.labels.push(props.accessibilityLabel)
    const here = props.horizontal === true ? depth + 1 : depth
    acc.scrollDepth = Math.max(acc.scrollDepth, here)
    walkNode(props.children as ReactNode, here)
  }

  walkNode(node, 0)
  return acc
}

/** The style census as a comparable value: the flattened style list with keys
 * sorted so key ORDER never counts as a difference. Two renders with the same
 * census are byte-identical in everything that paints. */
export function styleCensus(w: Walk): string {
  return JSON.stringify(
    w.styles.map((s) =>
      Object.keys(s)
        .sort()
        .map((k) => [k, s[k]]),
    ),
  )
}
