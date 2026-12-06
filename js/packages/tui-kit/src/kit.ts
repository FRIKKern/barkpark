// Today's provider: withKit scopes a skin, scheme, surface and corner to the parts drawn in its body,
// then draws the overlays they opened (lists, dialogs, tooltips) on top. Kit.Root (API.md) is planned
// to take its place. K, the module state it sets, is internal: the public entry does not export it.
import type { Frame } from 'tui'
import { K } from './paint.ts'
import { type Corner, palette, type Scheme, type Surface } from './theme.ts'

export interface KitView {
  skin: string
  scheme: Scheme
  surface?: Surface
  corner?: Corner
}

export function withKit(frame: Frame, view: KitView, body: () => void) {
  const saved = {
    frame: K.frame,
    p: K.p,
    corner: K.corner,
    clip: K.clip,
    layers: K.layers,
    pointer: K.pointer,
  }
  K.frame = frame
  K.p = palette(view.skin, view.scheme, view.surface ?? 'base')
  K.corner = view.corner ?? 'soft'
  K.clip = frame.rect
  K.layers = []
  K.pointer = frame.pointer
  try {
    body()
    K.clip = frame.rect
    for (const layer of K.layers) layer()
  } finally {
    Object.assign(K, saved)
  }
}
