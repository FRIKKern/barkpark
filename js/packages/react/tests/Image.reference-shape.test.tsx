// @vitest-environment happy-dom
import { describe, it, expect, vi, afterEach } from 'vitest'
import { renderToString } from 'react-dom/server'
import { createElement } from 'react'
import type { ReactElement } from 'react'
import { BarkparkImage } from '../src/Image'
import type { BarkparkImageProps, ImageAsset } from '../src/Image'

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
    expect(html(props)).toBe('')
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
