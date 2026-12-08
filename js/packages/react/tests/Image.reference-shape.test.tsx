// @vitest-environment happy-dom
import { describe, it, expect, vi, afterEach } from 'vitest'
import { renderToString } from 'react-dom/server'
import { createElement } from 'react'
import type { ReactElement } from 'react'
import { BarkparkImage } from '../src/Image'
import type { BarkparkImageProps, ImageAsset } from '../src/Image'
import { imageUrl } from '../src/index'

// Behind BARKPARK_CANONICAL_SHAPE_WRITES the server writes an image as
// {asset: {_ref: "image-<sha1>-<w>x<h>-<ext>"}, hotspot, crop}
// (docs/contracts/schema-v2.md). BarkparkImage read only a top-level url or
// _ref/_id/assetId, so this value rendered nothing. Its URL is the dataset's
// Sanity image route, as the server builds it (BarkparkWeb.Studio.ImageRefUrl).
const SHA1 = '7f9a2c4e1b3d5f60718293a4b5c6d7e8f9012345'
const cover: ImageAsset = {
  _type: 'image',
  asset: { _ref: `image-${SHA1}-1440x813-jpg`, _type: 'reference' },
  hotspot: { x: 0.5, y: 0.5, height: 1, width: 1 },
}
const crossDataset: ImageAsset = {
  asset: { _ref: `image-${SHA1}-1440x813-jpg`, _dataset: 'staging' },
}
const base = 'https://cms.example.com'
const scope = '/w/acme/p/blog'
const file = `${base}${scope}/images/barkpark/production/${SHA1}-1440x813.jpg`

function html(props: Partial<BarkparkImageProps>): string {
  return renderToString(
    createElement(BarkparkImage, { asset: cover, alt: 'cover', ...props }) as ReactElement,
  )
}

afterEach(() => {
  vi.restoreAllMocks()
  vi.unstubAllEnvs()
})

describe('BarkparkImage on the reference image shape', () => {
  it("renders the dataset's image route from asset._ref", () => {
    expect(html({ baseUrl: base, pathPrefix: scope, dataset: 'production' })).toContain(
      `src="${file}"`,
    )
  })

  it('a preset sends its bounds, without the no-id warning', () => {
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => {})
    expect(
      html({ baseUrl: base, pathPrefix: scope, dataset: 'production', preset: 'thumb' }),
    ).toContain(`src="${file}?w=320&amp;h=320&amp;fit=max"`)
    expect(warn).not.toHaveBeenCalled()
  })

  it('renders an on-demand URL built with the React imageUrl export', () => {
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => {})
    const asset: ImageAsset = {
      ...cover,
      crop: { top: 0, bottom: 0, left: 0.25, right: 0.25 },
      hotspot: { x: 0.625, y: 0.25, height: 1, width: 1 },
    }
    const opts = {
      baseUrl: base,
      pathPrefix: scope,
      dataset: 'production',
      width: 640,
      height: 360,
      fit: 'crop',
      format: 'webp',
      quality: 80,
    } as const
    const src = imageUrl(asset, opts)
    const query = 'w=640&h=360&fit=crop&fm=webp&q=80&rect=360%2C0%2C720%2C813&fp-x=0.75&fp-y=0.25'

    expect(src).toBe(`${file}?${query}`)
    expect(html({ asset: src })).toContain(`src="${file}?${query.replaceAll('&', '&amp;')}"`)
    expect(imageUrl(asset, { ...opts, preset: 'thumb' })).toBe(`${file}?w=320&h=320&fit=max`)
    expect(warn).not.toHaveBeenCalled()
  })

  it('an expanded asset.url renders without a dataset or a warning', () => {
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => {})
    const expanded: ImageAsset = {
      asset: { _ref: `image-${SHA1}-1440x813-jpg`, url: '/media/files/x.jpg' },
    }
    expect(html({ asset: expanded, baseUrl: base })).toContain(`src="${base}/media/files/x.jpg"`)
    expect(warn).not.toHaveBeenCalled()
  })

  it.each([
    { scenario: 'without a dataset', props: {} },
    { scenario: 'with a mismatched dataset', props: { dataset: 'production' } },
  ])('renders nothing $scenario when process is unavailable', ({ props }) => {
    let markup: string
    vi.stubGlobal('process', undefined)
    try {
      markup = html({ asset: crossDataset, baseUrl: base, pathPrefix: scope, ...props })
    } finally {
      vi.unstubAllGlobals()
    }
    expect(markup).toBe('')
  })

  it('warns once in development when the dataset prop is missing', () => {
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => {})
    const onMissingBaseUrl = vi.fn()
    const props = { baseUrl: base, pathPrefix: scope, onMissingBaseUrl }

    vi.stubEnv('NODE_ENV', 'production')
    expect(html(props)).toBe('')
    expect(warn).not.toHaveBeenCalled()

    vi.stubEnv('NODE_ENV', 'development')
    expect(html(props)).toBe('')
    expect(html({ ...props, preset: 'thumb' })).toBe('')
    expect(warn).toHaveBeenCalledExactlyOnceWith(expect.stringContaining('dataset prop'))
    expect(onMissingBaseUrl).not.toHaveBeenCalled()
  })

  it('renders nothing for a ref that names another dataset', () => {
    expect(
      html({ asset: crossDataset, baseUrl: base, pathPrefix: scope, dataset: 'production' }),
    ).toBe('')
  })

  it('the legacy {url, assetId} value renders as before', () => {
    const legacy: ImageAsset = { url: '/media/files/legacy.jpg', assetId: 'a1' }
    expect(html({ asset: legacy, baseUrl: base, dataset: 'production' })).toContain(
      `src="${base}/media/files/legacy.jpg"`,
    )
    expect(
      html({
        asset: legacy,
        baseUrl: base,
        pathPrefix: scope,
        dataset: 'production',
        preset: 'hero',
      }),
    ).toContain(`src="${base}${scope}/media/renditions/a1/hero"`)
  })
})
