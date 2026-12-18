<!-- doc-tier: agent | canonical-for: media-image-transforms | budget: 1300tok -->
# Image transforms

Each size, crop and format is made on first request and cached on disk.

## Upload

`POST /v1/media/:dataset/upload` stores the original and writes the `mediaAsset` doc once: `fileInfo.width`, `height` (EXIF-rotated as displayed; `rect` too), a 20 px `lqip`, `bp_processing_status` (`"failed"` if libvips can't decode) and Sanity's `metadata` (`dimensions`, `lqip`, `blurHash`, `thumbHash`, `hasAlpha`, `isOpaque`, `palette`; `exif`, `location` with `meta=exif,location`). No renditions. Code: `Barkpark.Plugins.Media.after_media_upload/1`, `Barkpark.Media.Processing`.

## URL

```
GET /media/files/<path>?w=800&h=450&fit=crop&fp-x=0.3&fp-y=0.4&auto=format&q=70
```

`<path>` is the asset's `path` (in `url`, `originalUrl`), also under `/w/:ws/p/:proj`; no parameters: the original. Outputs keep ICC, drop EXIF (GPS); JPEGs get optimised Huffman tables.

Sanity CDN URLs from `@sanity/image-url` take the same parameters: [SANITY-IMAGE-URLS.md](SANITY-IMAGE-URLS.md).

Anonymous reads need the scope's `:media` share: [PUBLIC-MEDIA.md](PUBLIC-MEDIA.md).

| Param | Values | Meaning |
|---|---|---|
| `w`, `h` | integer ≥ 1 | Output size; one side keeps the aspect. |
| `fit` | `clip` (default), `crop`, `fill`, `fillmax`, `max`, `min`, `scale` | How `w` x `h` is met; see below. |
| `crop` | `center`, `focalpoint`, `top`, `bottom`, `left`, `right` (comma list), or `entropy`, `attention` | Which part `fit=crop` and `fit=min` keep. |
| `rect` | `left,top,width,height` | Pixel area of the original to cut first. |
| `fp-x`, `fp-y` | 0 to 1 | Focal point, fractions of the image after `rect`. Implies `crop=focalpoint`. |
| `fm` | `jpg` (`pjpg`), `png`, `webp`, `avif` | Output format. Default: the source's (`gif` gives `png`; TIFF, HEIC, AVIF `jpg`, `png` with alpha). |
| `auto` | `format` | Serve AVIF or WebP when `Accept` allows it; see AVIF. |
| `q` | 1 to 100 | Quality, default 75, rounded to a multiple of 5. |

Fit modes:

- `clip` fits inside the box, may scale up; `max` does not.
- `crop` covers the box, then cuts to it.
- `fill` is `clip` padded to the box with `bg` (white); `fillmax` does not scale up.
- `scale` stretches to `w` x `h`.
- `min` is `crop` that never scales up.

Also: `dpr` 1–5 multiplies `w`/`h`; `blur` 0–2000 (σ = blur/10 px); `bg` hex (RGB, ARGB, 6/8 digits; JPEG drops alpha); `pad` px a side, inside `w`/`h`; `flip` `h`/`v`/`hv`; `or` 0/90/180/270 turns (sized 90/270: centred square); `invert`; `sat=-100` grayscale (else ignored); `sharp` 13–100 sharpens (σ sharp/35); `quality` is `q`.

## AVIF

AVIF uses libvips effort 1 of 0 to 9; `Transform.avif_quality/1` maps `q` (75 gives 55) so an AVIF is no larger than WebP at the same `q`. `auto=format` picks AVIF when output MP times the node's measured AVIF ms/MP fits 1500 ms, else WebP. `fm=avif` always gets AVIF.

## Crop and hotspot

The stored `mediaAsset.focalPoint` `{x, y}` (fractions) applies to `fit=crop` or `fit=min` without `crop` or `fp-x`/`fp-y`.

A Sanity-shaped image value stores `crop` `{top, bottom, left, right}` and `hotspot` `{x, y, width, height}` as fractions of the original. With the original's size W x H, the URL takes:

- `rect` = `round(left*W), round(top*H), round((1-left-right)*W), round((1-top-bottom)*H)`
- `fp-x` = `(hotspot.x - left) / (1 - left - right)`, `fp-y` = `(hotspot.y - top) / (1 - top - bottom)`

## Caching and limits

- The cache key hashes the normalised parameters, format, watermark profile and focal point. An AVIF key adds the encoder settings. Files live at `_renditions/<asset id>/t/<hash>.<fm>`, deleted with the asset.
- Concurrent first requests for one key render once. Cold renders per node are capped (`Barkpark.Media.RenderSlots`), then 503 `render_busy` + `Retry-After`.
- A public asset answers `Cache-Control: public, max-age=2592000`, a strong `ETag`, `304` on `If-None-Match`, and `Vary: Accept`; a `focalPoint` or `bp_visibility` change purges each public transform URL served (`Plugins.Media.DeliveryPurge`). A non-public asset answers `no-store`.
- `w`, `h` cap at 4096; above 100 they round up to a multiple of 10. An asset keeps at most 100 cached transforms; then 429 `transform_variant_limit`. Config: `Barkpark.Media.Transform` (`max_dimension`, `dimension_step`, `max_variants_per_asset`).
- Access is the original's (`:original`); the watermark profile applies.

Sources: PNG, JPEG, GIF, WebP, AVIF, TIFF, HEIC (with HEVC). TIFF and HEIF: page 1 only, refused undecoded past 12000 px a side, 60 MP or 100 MB.

Errors: 400 `invalid_transform_param` (`details.param`), 400 `not_transformable` (not a source above; past a cap, `details.limit`; SVG as is unless `fm`), 400 `transforms_unsupported` (ImageMagick on Windows), 404, 403, 429, 503.

## Named presets

`/media/renditions/<id>/<preset>` (`thumb`, `preview`, `hero`, `og`, `lqip`) runs a fixed plan through one pipeline (`ImageBackend.Vix.render/4`), cached as `_renditions/<id>/<preset>.<ext>`.

Code: `Barkpark.Media.Transform` (parameters, cache key, geometry), `Barkpark.Media.Renditions.transform/3` (cache, lock), `BarkparkWeb.MediaController.serve/2`.
