'use client'

import { useEffect, useRef } from 'react'
import { renderPortableDocument, type Block } from '@barkpark/react'
import { hydratePortableDoc } from '@barkpark/react/client'
import { postText } from '../../../lib/post-text'

interface Props {
  /** The canonical, type-keyed PortableDocument block array (Barkpark grammar). */
  blocks?: Block[]
  /** Cloud text can be stored directly or bound to a Studio field block. */
  body?: unknown
  fieldBlocks?: unknown
  /** Extra class(es) appended to the `bp-paper-surface` root. */
  className?: string
}

/**
 * The one canonical PortableDocument surface for the blog.
 *
 * The body HTML is produced by `renderPortableDocument` — the same string
 * emitter that skins Phoenix's `/papers` reader and the Go TUI — so this runs
 * during SSR (a Server Component renders this island to HTML with zero client
 * work for the static blocks). It mounts inside `.bp-paper-surface`, whose
 * skin ships from `@barkpark/react/paper-surface.css` (imported once, in the
 * route's server page).
 *
 * The only client work is MEDIA hydration: `hydratePortableDoc(ref.current)`
 * turns the two inert mount points the renderer emits into live views —
 * `<pre class="mermaid">` → an SVG diagram, `<div class="bp-asciicast">` → a
 * terminal player. Images are static `<img>`; they need no hydration. The hook
 * is idempotent (it stamps `data-processed` / `data-asciicast-done`), so a
 * re-render or a draft-preview edit re-runs it safely.
 */
export function PortableDocSurface({ blocks, body, fieldBlocks, className }: Props) {
  const ref = useRef<HTMLDivElement>(null)

  useEffect(() => {
    if (ref.current) void hydratePortableDoc(ref.current).catch(() => {})
  }, [blocks])

  if (!Array.isArray(blocks) || blocks.length === 0) {
    const text = postText({ body, blocks: fieldBlocks }, 'body')
    return text ? <p className="whitespace-pre-wrap">{text}</p> : null
  }

  const cls = className ? `bp-paper-surface ${className}` : 'bp-paper-surface'
  return (
    <div
      ref={ref}
      className={cls}
      dangerouslySetInnerHTML={{ __html: renderPortableDocument(blocks) }}
    />
  )
}
