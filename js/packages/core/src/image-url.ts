// Build URLs for original images, named renditions, and on-demand transforms.

import { isHttpUrl } from './util/guards'

/**
 * Server rendition presets (see `Barkpark.Media.Renditions.@presets`).
 *
 * Open union: editors still suggest the known preset names, but arbitrary
 * strings compile too, so a newly-added server preset isn't a false SDK
 * compile error (the SDK only interpolates the name into the URL path).
 */
export type RenditionPreset = 'thumb' | 'preview' | 'hero' | 'og' | (string & {})

/** Source dimensions in pixels, before applying crop or resize. */
type ImageDimensions = { width?: number | null; height?: number | null }
type ReferenceAsset = {
  _type?: string
  _ref?: string
  _id?: string
  _dataset?: string
  url?: string
  metadata?: { dimensions?: ImageDimensions | null } | null
}

/**
 * A stored image field: an unresolved reference (`{_ref}`), an expanded asset
 * (`{_id, url}`), the Studio media picker's value (`{url, assetId, …}`), the
 * reference shape (`{asset: {_ref}}`, docs/contracts/schema-v2.md; `asset` may
 * also be expanded to carry its `url`), or a bare URL string. Loose by design
 * so it accepts the core `MediaAsset`, the react `ImageAsset` and the Studio's
 * stored shapes without coupling.
 */
export type ImageRef =
  | string
  | (ImageDimensions & {
      _type?: string
      _ref?: string
      _id?: string
      assetId?: string
      url?: string
      asset?: ReferenceAsset | null
      crop?: { _type?: string; left: number; top: number; right: number; bottom: number } | null
      hotspot?: { _type?: string; x: number; y: number; width?: number; height?: number } | null
    })

export interface ImageUrlOptions {
  /** A named server rendition (`thumb`/`preview`/`hero`/`og`). Takes precedence over transforms. */
  preset?: RenditionPreset
  /** Output width in pixels, a positive integer. */
  width?: number
  /** Output height in pixels, a positive integer. */
  height?: number
  /** How to size the image within the requested dimensions. Defaults to `clip`. */
  fit?: 'clip' | 'crop' | 'fill' | 'fillmax' | 'max' | 'min' | 'scale'
  /** Output format. Omit to use the server's default for the source image. */
  format?: 'jpg' | 'jpeg' | 'pjpg' | 'png' | 'webp' | 'avif'
  /** Integer quality from 1 to 100. The server rounds it to a multiple of 5. */
  quality?: number
  /** Origin prepended to relative paths (e.g. the project URL). */
  baseUrl?: string
  /**
   * Workspace/project scope prefix, e.g. `/w/<ws>/p/<proj>`, prepended to the
   * built `/media/...` and `/images/...` paths; ignored when the asset carries
   * an inline url.
   */
  pathPrefix?: string
  /**
   * The dataset an image in the reference shape (`{asset: {_ref}}`) is served
   * from: `<pathPrefix>/images/barkpark/<dataset>/<sha1>-<w>x<h>.<ext>`. Without
   * it such an image has no URL. The client's `imageUrl` always sets its own.
   */
  dataset?: string
}

// A preset on a reference-shape image: the rendition route reads Barkpark file
// ids only, so the preset's bounds go to the Sanity route as transform params.
const PRESET_BOUNDS: Record<string, string> = {
  thumb: 'w=320&h=320&fit=max',
  preview: 'w=1600&h=1600&fit=max',
  hero: 'w=1920&h=1080&fit=max',
  og: 'w=1200&h=630&fit=crop',
}

function stringValue(value: unknown): string | undefined {
  return typeof value === 'string' ? value : undefined
}

/**
 * Build a URL for a stored image field.
 *
 * - With `preset` (and a resolvable id) → the rendition route
 *   `<baseUrl>/media/renditions/<id>/<preset>`.
 * - With transform options → query parameters on the original URL, using the
 *   stored crop and hotspot when available. Use distinct widths to build a `srcset`.
 * - Otherwise → the original: an inline `url` if the asset carries one, else
 *   `<baseUrl>/images/<id>`.
 * - The reference shape `{asset: {_ref}}` (no top-level id or url) → its
 *   expanded `asset.url`, else `<baseUrl><pathPrefix>/images/barkpark/<dataset>/
 *   <sha1>-<w>x<h>.<ext>` for `opts.dataset`, with a known `preset`'s bounds as
 *   `w`/`h`/`fit`. No `dataset`, a `_ref` that is not an image id, or a
 *   `_dataset` other than `opts.dataset` → `null`.
 *
 * Returns `null` when the asset is nullish, when no id/url can be resolved, or
 * when the stored url is not an absolute http(s) URL. That last case is a real
 * guard, not a claim: an image field is attacker-writable content, and the
 * inline branch used to return it verbatim — so `javascript:`, `data:`,
 * `vbscript:` and protocol-relative `//host` strings came straight back out of a
 * function whose whole job is to produce a URL for markup. It is a null here
 * rather than a throw because this is a synchronous render helper with a
 * documented `null` return; a bad field should blank the image, not crash the
 * page. Relative paths (a single leading `/`) are still ours and pass through.
 *
 * @example imageUrl(post.cover, { width: 800, height: 450, fit: 'crop' })
 */
export function imageUrl(
  asset: ImageRef | null | undefined,
  opts?: ImageUrlOptions,
): string | null {
  if (asset == null) return null
  const base = opts?.baseUrl ? opts.baseUrl.replace(/\/+$/, '') : ''
  const scoped = base + (opts?.pathPrefix ?? '')
  const image = typeof asset === 'object' ? asset : undefined
  const id = image && (image._ref || image._id || stringValue(image.assetId))

  if (opts?.preset && id) {
    return `${scoped}/media/renditions/${encodeURIComponent(id)}/${encodeURIComponent(opts.preset)}`
  }

  const nested = image?.asset
  const inline =
    typeof asset === 'string' ? asset : stringValue(image?.url) || (!id && stringValue(nested?.url))
  const referenceId = !inline && !id ? sanityImageId(nested) : null
  let original: string | null = null
  if (inline) original = inlineUrl(inline, base)
  else if (id) original = `${scoped}/images/${encodeURIComponent(id)}`
  else if (
    referenceId &&
    opts?.dataset &&
    (!nested?._dataset || nested._dataset === opts.dataset)
  ) {
    const [, filename, , , extension] = referenceId
    // `typeof` keeps inherited keys such as `constructor` out of the query.
    const query = PRESET_BOUNDS[opts.preset as string]
    original = `${scoped}/images/barkpark/${encodeURIComponent(opts.dataset)}/${filename}.${extension}${typeof query === 'string' ? `?${query}` : ''}`
  }
  return original && opts && !opts.preset
    ? transformUrl(original, opts, image, referenceId)
    : original
}

const OWN = 'http://own.invalid'
function inlineUrl(url: string, base: string): string | null {
  if (!url.startsWith('/')) return isHttpUrl(url) ? url : null
  // A browser treats backslashes as slashes and ignores tabs and newlines.
  try {
    return new URL(url, OWN).origin === OWN ? base + url : null
  } catch {
    return null
  }
}

function sanityImageId(asset?: ReferenceAsset | null): RegExpExecArray | null {
  return /^image-([0-9a-f]{40}-([1-9]\d*)x([1-9]\d*))-([a-z0-9]+)$/.exec(
    String(asset?._ref || asset?._id || '').toLowerCase(),
  )
}

function positiveInt(value: number | null | undefined): value is number {
  return value != null && value > 0 && Number.isSafeInteger(value)
}

function transformUrl(
  original: string,
  opts: ImageUrlOptions,
  image: Exclude<ImageRef, string> | undefined,
  referenceId: RegExpExecArray | null,
): string {
  const { width, height, fit, format, quality } = opts
  const w = positiveInt(width) ? width : 0
  const h = positiveInt(height) ? height : 0
  const q = positiveInt(quality) && quality <= 100 ? quality : 0
  if (!w && !h && !fit && !format && !q) return original

  // Split off the query without normalizing the original path or fragment.
  const [, path, query, fragment] = /^([^?#]*)(?:\?([^#]*))?(.*)$/s.exec(original)!
  const params = new URLSearchParams(query)
  if (format) params.delete('auto')
  for (const [key, value] of Object.entries({ w, h, fit, fm: format, q })) {
    if (value) params.set(key, String(value))
  }
  if (image) addImageGeometry(params, image, referenceId)

  return `${path}?${params}${fragment}`
}

function originalSize(
  image: Exclude<ImageRef, string>,
  referenceId: RegExpExecArray | null,
): [number, number] | undefined {
  // On the Sanity route the server interprets rect in the id's pixel space.
  if (!referenceId) {
    const dimensions = image.asset?.metadata?.dimensions
    for (const size of [image, dimensions]) {
      if (positiveInt(size?.width) && positiveInt(size?.height)) return [size.width, size.height]
    }
  }
  const id = referenceId ?? sanityImageId(image.asset)
  const width = Number(id?.[2])
  const height = Number(id?.[3])
  if (positiveInt(width) && positiveInt(height)) return [width, height]
}

function addImageGeometry(
  params: URLSearchParams,
  image: Exclude<ImageRef, string>,
  referenceId: RegExpExecArray | null,
): void {
  const { crop, hotspot } = image
  let left = 0
  let top = 0
  let keptWidth = 1
  let keptHeight = 1
  if (crop) {
    const { left: x, top: y, right, bottom } = crop
    const w = 1 - x - right
    const h = 1 - y - bottom
    const size = originalSize(image, referenceId)
    if (size && Math.min(x, y, right, bottom) >= 0 && w > 0 && h > 0) {
      const [width, height] = size
      const [px, pw] = cropAxis(x, w, width)
      const [py, ph] = cropAxis(y, h, height)
      params.set('rect', `${px},${py},${pw},${ph}`)
      left = x
      top = y
      keptWidth = w
      keptHeight = h
    }
  }
  if (hotspot && Number.isFinite(hotspot.x) && Number.isFinite(hotspot.y)) {
    params.set('fp-x', focalFraction((hotspot.x - left) / keptWidth))
    params.set('fp-y', focalFraction((hotspot.y - top) / keptHeight))
  }
}

function cropAxis(start: number, span: number, size: number): [number, number] {
  const offset = Math.min(Math.round(start * size), size - 1)
  return [offset, Math.max(1, Math.min(Math.round(span * size), size - offset))]
}

function focalFraction(value: number): string {
  // Match the transform server's three-decimal focal point precision.
  return String(Math.round(Math.max(0, Math.min(1, value)) * 1000) / 1000)
}
