// bp-media-picker — Studio image-field Web Component (Task #12 WI1).
//
// Wraps /media upload + the native mediaAsset library (bp-asset-browser).
// Emits bp-change with either a bare URL (legacy) or JSON {"url","assetId"}
// when an asset document is known.
//
// Two states, nothing else:
//   * empty    → ONE drop-target card ("No image selected…"); click or
//                Enter/Space opens the file dialog; Upload / Browse library
//                buttons sit underneath. No inline library grid — the
//                library lives exclusively in the Browse-library modal
//                (bp-asset-browser), so the field never shows unrelated
//                images at rest.
//   * selected → the picked image as a framed preview; drop a new file on
//                it to replace; Remove appears only in this state.
//
// The whole component is the drag-and-drop target (class `bp-mp-drag-over`
// while a file hovers). Remove/clear visibility is toggled via
// style.display, NOT the `hidden` attribute — the shadcn `.btn` class sets
// `display: inline-flex`, which (author CSS beats UA CSS) overrides
// `[hidden]` and used to leave a dead red Remove button visible on empty
// fields.
//
// ── chrome="ghost" (pd-doctrine rule 6 — no chrome on atoms) ───────────────
//
// In the continuous-canvas PortableDoc editor an image field is an ATOM that
// must show NOTHING the reader lacks (doctrine rule 6). The default variant's
// Upload / Browse / Remove buttons ARE chrome — so `chrome="ghost"` drops the
// whole `.bp-mp-actions` row: the empty-state card stays the click/Enter/Space
// file-dialog affordance, the SET state renders the bare preview only, and the
// actions ride a right-click context menu (Upload file / Browse library /
// Remove image) instead. The attribute is OPT-IN: absent → the default variant
// renders BYTE-IDENTICALLY (sidebar / per-block form contexts keep full chrome).
// Hosts drive it through the public openFileDialog() / openBrowser() methods
// rather than poking .bp-mp-browse internals.
//
// ── chrome="bar" (the desk's image field, as TanStack's ImageInput) ─────────
//
// The desk (field_inputs.ex, id_prefix "") asks for TanStack's empty image:
// ONE focusable box, the image icon and "Drag or paste image here", then
// Upload and Select. A paste on the box uploads the image, as a drop does.
// With an image set it is TanStack's frame (.image-preview): the image,
// named "Preview of uploaded image", and a "…" button whose menu holds
// Upload, Select, Download, Copy URL and Remove (the ghost menu's machinery,
// anchored to the button). The host carries `data-bar-empty` or
// `data-bar-filled` so the desk's sheet can drop the actions row; a broken
// image keeps it (Remove lives there). Opt-in like ghost: absent → nothing
// here changes.
const BP_MP_SVG = '<svg width="21" height="21" viewBox="0 0 25 25" fill="none" aria-hidden="true">';
const BP_MP_ICONS = {
  image: BP_MP_SVG + '<path stroke="currentColor" stroke-width="1.2" stroke-linejoin="round" d="M5.5 15.5L8.79289 12.2071C9.18342 11.8166 9.81658 11.8166 10.2071 12.2071L12.8867 14.8867C13.2386 15.2386 13.7957 15.2782 14.1938 14.9796L15.1192 14.2856C15.3601 14.1049 15.6696 14.0424 15.9618 14.1154L19.5 15M5.5 6.5H19.5V18.5H5.5V6.5ZM15.5 10.5C15.5 11.0523 15.0523 11.5 14.5 11.5C13.9477 11.5 13.5 11.0523 13.5 10.5C13.5 9.94772 13.9477 9.5 14.5 9.5C15.0523 9.5 15.5 9.94772 15.5 10.5Z"/></svg>',
  upload: BP_MP_SVG + '<path stroke="currentColor" stroke-width="1.2" stroke-linejoin="round" d="M12.5 6V15.5M5.5 15.5H19.5V19.5H5.5V15.5Z"/><path stroke="currentColor" stroke-width="1.2" stroke-linejoin="round" d="M7.5 11L12.5 6L17.5 11"/></svg>',
  search: BP_MP_SVG + '<path stroke="currentColor" stroke-width="1.2" stroke-linejoin="round" d="M15.0355 15.0355L20 20M16.5 11.5C16.5 14.2614 14.2614 16.5 11.5 16.5C8.73858 16.5 6.5 14.2614 6.5 11.5C6.5 8.73858 8.73858 6.5 11.5 6.5C14.2614 6.5 16.5 8.73858 16.5 11.5Z"/></svg>',
  crop: BP_MP_SVG + '<path stroke="currentColor" stroke-width="1.2" stroke-linejoin="round" d="M8.5 5V16.5H20M5 8.5H16.5V20"/></svg>',
  ellipsis: BP_MP_SVG + '<path fill="currentColor" d="M6.5 11C7.32843 11 8 11.6716 8 12.5C8 13.3284 7.32843 14 6.5 14C5.67157 14 5 13.3284 5 12.5C5 11.6716 5.67157 11 6.5 11Z"/><path fill="currentColor" d="M12.5 11C13.3284 11 14 11.6716 14 12.5C14 13.3284 13.3284 14 12.5 14C11.6716 14 11 13.3284 11 12.5C11 11.6716 11.6716 11 12.5 11Z"/><path fill="currentColor" d="M18.5 11C19.3284 11 20 11.6716 20 12.5C20 13.3284 19.3284 14 18.5 14C17.6716 14 17 13.3284 17 12.5C17 11.6716 17.6716 11 18.5 11Z"/></svg>'
};

// Clicks a made-up link: `download` saves, `target` opens a tab. Every link
// carries rel=noopener so an opened page cannot reach back into the Studio.
function bpMediaPickerClickLink(href, opts) {
  const a = document.createElement("a");
  a.href = href;
  a.rel = "noopener";
  if (opts && typeof opts.download === "string") a.setAttribute("download", opts.download);
  if (opts && opts.target) a.target = opts.target;
  document.body.appendChild(a);
  a.click();
  a.remove();
}

// The image a paste carries: a pasted file first, then a file item (a
// screenshot arrives as an item). Anything that is not an image is no image.
function bpMediaPickerPastedImage(data) {
  if (!data) return null;
  const isImage = (f) => !!f && /^image\//.test(f.type || "");
  const files = Array.from(data.files || []);
  const file = files.find(isImage);
  if (file) return file;
  for (const item of Array.from(data.items || [])) {
    if (item && item.kind === "file" && /^image\//.test(item.type || "")) {
      const f = item.getAsFile && item.getAsFile();
      if (isImage(f)) return f;
    }
  }
  return null;
}

// The context-menu MODEL for a ghost picker — the ordered menu items given the
// current state. Pure + host-free so the test hook can pin it without a DOM.
// Upload file + Browse library are always offered (a file dialog needs no token,
// and Browse is a no-op if no asset browser is wired); Remove image appears ONLY
// when an asset is set (nothing to remove otherwise). While an upload is in
// flight (`busy`) every item is DISABLED — the exact mirror of the default
// chrome, whose _setBusy disables its Upload/Browse/Remove buttons.
// Gyldendal parity E7: the server stamps the workspace-locale strings on the
// element as `data-strings` (JSON); every key falls back to the English
// literal so an element without the attribute renders byte-identically.
function bpMediaPickerStrings(el) {
  try {
    const raw = el && el.dataset ? el.dataset.strings : null;
    return raw ? JSON.parse(raw) : {};
  } catch (_e) {
    return {};
  }
}

// chrome="bar" (`variant: "bar"`) is TanStack's "…" menu on a set image
// (ImageInput.tsx): Upload, Select, Download, Copy URL, Remove.
function bpMediaPickerMenuItems({ hasValue, canUpload, busy, strings, variant } = {}) {
  const t = (k, fallback) => (strings && typeof strings[k] === "string" ? strings[k] : fallback);
  const items = [];
  const bar = variant === "bar";
  if (canUpload !== false) items.push({ id: "upload", label: bar ? t("upload_button", "Upload") : t("upload", "Upload file") });
  items.push({ id: "browse", label: bar ? t("select", "Select") : t("browse", "Browse library") });
  if (bar && hasValue) {
    items.push({ id: "download", label: t("download", "Download") });
    items.push({ id: "copy_url", label: t("copy_url", "Copy URL") });
  }
  if (hasValue) items.push({ id: "remove", label: bar ? t("remove_short", "Remove") : t("remove", "Remove image"), destructive: true });
  if (busy) for (const item of items) item.disabled = true;
  return items;
}

// Whether a variant renders the visible `.bp-mp-actions` button row. Only the
// default (attr absent / any non-"ghost" value) does; "ghost" hides it entirely.
function bpMediaPickerShowsActions(variant) {
  return variant !== "ghost";
}

// A focal coordinate is a number in 0..1 (the fraction of the image's width /
// height); anything else reads as "unset" (null). Gyldendal parity E1: the
// Sanity image hotspot, denormalised onto the field value as focalX / focalY.
function bpFocalCoord(v) {
  const n = typeof v === "number" ? v : typeof v === "string" && v !== "" ? Number(v) : NaN;
  if (!Number.isFinite(n)) return null;
  return Math.min(1, Math.max(0, n));
}

// Where a click on the preview lands as a focal point: the click's position
// inside `rect` ({left, top, width, height}), clamped to 0..1 each way. Pure.
function bpMediaFocalFromClick(rect, clientX, clientY) {
  if (!rect || !(rect.width > 0) || !(rect.height > 0)) return null;
  return {
    x: bpFocalCoord((clientX - rect.left) / rect.width),
    y: bpFocalCoord((clientY - rect.top) / rect.height)
  };
}

// A pixel dimension is a positive integer (the asset document's fileInfo
// carries them as strings — "1600" — the stored value as numbers); anything
// else reads as "unknown" (null). Gyldendal parity E1.7.
function bpDimension(v) {
  const n = typeof v === "string" ? parseInt(v, 10) : v;
  return Number.isInteger(n) && n > 0 ? n : null;
}

// The blur placeholder is a data: URI (or any non-empty string the site can
// hand to next/image as blurDataURL); anything else is null.
function bpLqip(v) {
  return typeof v === "string" && v !== "" ? v : null;
}

// Sanity's hotspot {x, y, width, height} and crop {top, bottom, left, right}
// on the image object, fractions of the image (the desk's "Edit hotspot and
// crop" dialog, bp-desk-image.js). Anything else reads as unset and is never
// written.
const BP_HOTSPOT_KEYS = ["x", "y", "width", "height"];
const BP_CROP_KEYS = ["top", "bottom", "left", "right"];
function bpImagePart(v, keys) {
  if (!v || typeof v !== "object") return null;
  for (const k of keys) if (typeof v[k] !== "number" || !Number.isFinite(v[k])) return null;
  return v;
}

// The image's own fields (alt aside) and its hotspot and crop, onto `o`. An
// empty field's key goes.
function bpApplyImageParts(o, m, src) {
  const parts = (m && m.parts) || {};
  for (const k of Object.keys(parts)) {
    if (typeof parts[k] === "string" && parts[k] !== "") o[k] = parts[k];
    else delete o[k];
  }
  const s = src && typeof src === "object" ? src : {};
  const h = bpImagePart(m && m.hotspot, BP_HOTSPOT_KEYS);
  const c = bpImagePart(m && m.crop, BP_CROP_KEYS);
  if (h) o.hotspot = Object.assign({}, s.hotspot && typeof s.hotspot === "object" ? s.hotspot : {}, BP_HOTSPOT_KEYS.reduce((a, k) => ((a[k] = h[k]), a), {}));
  if (c) o.crop = Object.assign({}, s.crop && typeof s.crop === "object" ? s.crop : {}, BP_CROP_KEYS.reduce((a, k) => ((a[k] = c[k]), a), {}));
  return o;
}

// ── What else is stored on the image (task-4a756d15b1672d5a) ────────────────
//
// The picker reads and writes the keys it knows. An image can hold more: a
// caption, a credit, a rights note, `_type`, a row's `_key`. The stored object
// is therefore kept (`meta.source`) and every write starts from it. Building
// the value anew from the known keys took the rest away when only the alt
// text was changed.

// The stored object, or null for a bare URL and an empty field.
function bpStoredImage(raw) {
  if (typeof raw !== "string" || !raw.trim().startsWith("{")) return null;
  try {
    return JSON.parse(raw);
  } catch (_e) {
    return null;
  }
}

// One text on it, such as a caption.
function bpStoredText(raw, name) {
  return bpText((bpStoredImage(raw) || {})[name]);
}

// The keys that describe the picture itself. They go when another picture is
// chosen: an old crop, focal point, size or blur on a new picture is wrong.
// Everything else was written by a person or a system about this place in the
// document, and stays: the editor sees the caption and can change it, but
// cannot get back one that was taken away.
const BP_PICTURE_KEYS = ["asset", "url", "assetId", "id", "width", "height", "lqip", "focalX", "focalY", "hotspot", "crop"];

function bpWithoutPicture(src) {
  if (!src) return null;
  const rest = Object.assign({}, src);
  for (const k of BP_PICTURE_KEYS) delete rest[k];
  return Object.keys(rest).length > 0 ? rest : null;
}

// Sets `o[key]` when it does not already read as `value`, so a value nobody
// changed stays as it is stored ("1600" for a width, an alt text per
// language). An empty value takes the key off.
function bpPut(o, key, value, read) {
  if (read(o[key]) === value) return;
  if (value == null || value === "") delete o[key];
  else o[key] = value;
}

function bpText(v) {
  return typeof v === "string" ? v : "";
}

// Sanity's extension for an image's mime type, as the save path writes its id
// (Barkpark.Media.ImageMetadata): "jpg" for JPEG.
function bpSanityExt(mime) {
  const sub = typeof mime === "string" && mime.indexOf("image/") === 0 ? mime.slice(6) : "";
  if (sub === "jpeg") return "jpg";
  if (sub === "svg+xml") return "svg";
  return /^[a-z0-9]+$/.test(sub) ? sub : "";
}

// The CANONICAL assetId spelling is the bare blob id (Gyldendal friction 78):
// the migration wrote every cover that way, `Barkpark.Media.get_file/2` and the
// rendition URLs take it, and the asset document is `asset-<blob id>`. The
// asset browser hands us the DOCUMENT id (`drafts.asset-<id>` / `asset-<id>`),
// so a fresh pick used to store a second spelling beside the migrated one.
// Strip both prefixes on the way in; a value already bare is untouched.
function bpCanonicalAssetId(id) {
  if (typeof id !== "string") return "";
  let v = id.trim();
  if (v.startsWith("drafts.")) v = v.slice("drafts.".length);
  if (v.startsWith("asset-")) v = v.slice("asset-".length);
  return v;
}

// A path, an absolute http(s) URL or a data: URL — anything an <img> can load.
function bpLooksLikeUrl(s) {
  return typeof s === "string" && /^(\/|https?:\/\/|data:)/i.test(s);
}

// Sanity's image id, `image-<sha1>-<w>x<h>-<ext>` (task-7ea6f41cede5ee97).
const BP_SANITY_IMAGE_ID = /^image-([0-9a-fA-F]{40})-([1-9][0-9]*)x([1-9][0-9]*)-([A-Za-z0-9]+)$/;

// The URL Barkpark serves a Sanity image id from: the Sanity-compatible
// `<scope>/images/<project>/<dataset>/<sha1>-<w>x<h>.<ext>` route
// (MediaController.serve_sanity_image), which finds the media file by the id
// or its sha1 and ignores the project segment. `w` asks for a smaller copy.
// Null for any other id. Pure.
function bpSanityImageUrl(ref, scopePrefix, dataset, width) {
  const m = typeof ref === "string" ? ref.match(BP_SANITY_IMAGE_ID) : null;
  if (!m) return null;
  const file = m[1].toLowerCase() + "-" + m[2] + "x" + m[3] + "." + m[4].toLowerCase();
  const url = (scopePrefix || "") + "/images/barkpark/" + encodeURIComponent(dataset || "production") + "/" + file;
  return width ? url + "?w=" + width + "&fit=max" : url;
}

// The pixel size a Sanity image id states, or nulls.
function bpSanityImageSize(ref) {
  const m = typeof ref === "string" ? ref.match(BP_SANITY_IMAGE_ID) : null;
  return m ? { width: Number(m[2]), height: Number(m[3]) } : { width: null, height: null };
}

// A value in the reference shape: `{asset: {_ref}, hotspot, crop, …}`
// (docs/contracts/schema-v2.md "Stored value shapes"), what Sanity stores and
// the gyldendal.no twin keeps (task-7ea6f41cede5ee97).
function bpIsAssetRefValue(o) {
  return !!(o && typeof o === "object" && o.asset && typeof o.asset === "object" && typeof o.asset._ref === "string");
}

function bpParseMediaValue(raw) {
  const empty = { url: "", assetId: "", alt: "", focalX: null, focalY: null, width: null, height: null, lqip: null };
  if (!raw || typeof raw !== "string") return empty;
  const trimmed = raw.trim();
  if (trimmed.startsWith("{")) {
    try {
      const o = JSON.parse(trimmed);
      if (bpIsAssetRefValue(o)) {
        const size = bpSanityImageSize(o.asset._ref);
        const hs = o.hotspot && typeof o.hotspot === "object" ? o.hotspot : {};
        return Object.assign({}, empty, {
          url: typeof o.url === "string" ? o.url : "",
          assetRef: o.asset._ref,
          alt: typeof o.alt === "string" ? o.alt : "",
          focalX: bpFocalCoord(hs.x),
          focalY: bpFocalCoord(hs.y),
          width: size.width,
          height: size.height,
          // The hotspot stays on `source` (focalX / focalY move its centre);
          // the dialog reads it there.
          crop: bpImagePart(o.crop, BP_CROP_KEYS),
          // The stored object itself: every key the picker does not edit
          // (`_type`, `crop`, `caption`, a DAM status) is written back as is.
          source: o
        });
      }
      return {
        url: o.url || "",
        assetId: bpCanonicalAssetId(o.assetId || o.id || ""),
        alt: typeof o.alt === "string" ? o.alt : "",
        focalX: bpFocalCoord(o.focalX),
        focalY: bpFocalCoord(o.focalY),
        width: bpDimension(o.width),
        height: bpDimension(o.height),
        lqip: bpLqip(o.lqip),
        // Only when set: a value without them reads as it always did.
        ...(bpImagePart(o.hotspot, BP_HOTSPOT_KEYS) ? { hotspot: o.hotspot } : {}),
        ...(bpImagePart(o.crop, BP_CROP_KEYS) ? { crop: o.crop } : {})
      };
    } catch (_e) {
      return Object.assign({}, empty, { url: trimmed });
    }
  }
  return Object.assign({}, empty, { url: trimmed });
}

// The stored value. A bare URL stays a bare URL and {url, assetId} stays
// two keys — alt / focalX / focalY are written ONLY when set, so every value
// this picker ever wrote keeps round-tripping byte-identically. The
// denormalised metadata (width / height / lqip, Gyldendal parity E1.7) rides
// the same rule: written when known, so a value that carried it (the
// migration wrote every cover with all three) is never stripped of it by an
// alt-text or focal-point edit, and a fresh pick carries the dimensions the
// asset document knows. lqip for a fresh pick is filled server-side on save
// (Barkpark.Media.ImageMetadata) — the picker never invents one.
//
// With `extra.source`, the stored object, every other key on it is kept.
function bpSerializeMediaValue(url, assetId, extra) {
  const e = extra || {};
  if (e.source) return bpSerializeStoredMedia(url, assetId, e);
  const alt = typeof e.alt === "string" ? e.alt : "";
  const fx = bpFocalCoord(e.focalX);
  const fy = bpFocalCoord(e.focalY);
  const w = bpDimension(e.width);
  const h = bpDimension(e.height);
  const lqip = bpLqip(e.lqip);
  const parts = bpApplyImageParts({}, e, null);
  const rich = alt !== "" || fx != null || fy != null || w != null || h != null || lqip != null || Object.keys(parts).length > 0;
  if (!assetId && !rich) return url || "";
  const o = { url: url || "", assetId: assetId || "" };
  if (alt !== "") o.alt = alt;
  if (fx != null) o.focalX = fx;
  if (fy != null) o.focalY = fy;
  if (w != null) o.width = w;
  if (h != null) o.height = h;
  if (lqip != null) o.lqip = lqip;
  return JSON.stringify(Object.assign(o, parts));
}

function bpSerializeStoredMedia(url, assetId, e) {
  const o = Object.assign({}, e.source);
  bpPut(o, "url", url || "", bpText);
  bpPut(o, "assetId", assetId || "", bpCanonicalAssetId);
  bpPut(o, "alt", bpText(e.alt), bpText);
  const fx = bpFocalCoord(e.focalX);
  const fy = bpFocalCoord(e.focalY);
  bpPut(o, "focalX", fx, bpFocalCoord);
  bpPut(o, "focalY", fy, bpFocalCoord);
  bpPut(o, "width", bpDimension(e.width), bpDimension);
  bpPut(o, "height", bpDimension(e.height), bpDimension);
  bpPut(o, "lqip", bpLqip(e.lqip), bpLqip);
  // A click on the preview set a new focal point: the stored hotspot moves
  // with it and keeps its size.
  if (!e.hotspot && fx != null && fy != null && bpImagePart(o.hotspot, BP_HOTSPOT_KEYS))
    o.hotspot = Object.assign({}, o.hotspot, { x: fx, y: fy });
  return JSON.stringify(bpApplyImageParts(o, e, e.source));
}

// Sanity's hotspot when only the focal point is known: the whole image is
// the area, centred on the point (@sanity/image-url's default hotspot size).
const BP_DEFAULT_HOTSPOT_SIZE = 1;

// The stored value in the reference shape (task-7ea6f41cede5ee97):
// `{_type, asset: {_ref, _type: "reference"}, hotspot, alt, …}`. It starts
// from the stored object, so keys the picker does not edit (`_type`, `crop`,
// `caption`, a DAM status) survive an alt or focal edit unchanged. A NEW image
// drops what belongs to the old pixels (`BP_PICTURE_KEYS`). No `url` or `assetId` is
// added: a reader follows `asset._ref`. An empty ref is the empty value.
function bpSerializeAssetRefValue(meta) {
  const m = meta || {};
  const ref = typeof m.assetRef === "string" ? m.assetRef : "";
  if (ref === "") return "";
  const src = m.source && typeof m.source === "object" ? m.source : {};
  const same = bpIsAssetRefValue(src) && src.asset._ref === ref;
  const o = Object.assign({}, same ? src : bpWithoutPicture(src));
  if (!same) {
    if (!o._type) o._type = "image";
    o.asset = { _ref: ref, _type: "reference" };
  }
  bpPut(o, "alt", bpText(m.alt), bpText);
  const fx = bpFocalCoord(m.focalX);
  const fy = bpFocalCoord(m.focalY);
  const prev = same && src.hotspot && typeof src.hotspot === "object" ? src.hotspot : {};
  if (fx != null && fy != null && (fx !== bpFocalCoord(prev.x) || fy !== bpFocalCoord(prev.y))) {
    o.hotspot = Object.assign({ _type: "sanity.imageHotspot" }, prev, {
      x: fx,
      y: fy,
      width: typeof prev.width === "number" ? prev.width : BP_DEFAULT_HOTSPOT_SIZE,
      height: typeof prev.height === "number" ? prev.height : BP_DEFAULT_HOTSPOT_SIZE
    });
  }
  // The dialog's hotspot and crop, and the image's other fields, on top (a
  // new image has none: they belong to the old pixels).
  return JSON.stringify(bpApplyImageParts(o, same ? m : { parts: m.parts }, same ? src : null));
}

// An image with no picture, such as a caption written before the picture is
// chosen. A text typed there goes on what is stored, and only
// Remove takes it away. A field that holds nothing stays empty in the
// reference shape: words alone would pass for a required image. They are on
// the image chosen next. The {url, assetId} shape stores them, as it did.
function bpSerializeNoPicture(meta, refShape) {
  if (!meta.source && refShape) return "";
  const o = Object.assign({}, meta.source || { url: "", assetId: "" });
  bpPut(o, "alt", bpText(meta.alt), bpText);
  bpApplyImageParts(o, { parts: meta.parts }, null);
  // The text is taken away again: the field is as empty as it was.
  const empty = Object.keys(o).every((k) => k === "_type" || ((k === "url" || k === "assetId") && !o[k]));
  return empty ? "" : JSON.stringify(o);
}

// Says something on the page itself, for a field that is no longer there to say
// it: the desk's toast, else a notice under <body>, outside what LiveView draws.
const BP_MP_TELL_MS = 10000;
function bpMediaPickerTell(title, description) {
  const desk = window.BarkparkDeskToast;
  if (desk && desk.toast({ tone: "caution", title: title, description: description, ms: BP_MP_TELL_MS }) != null) return;
  const notice = document.createElement("div");
  notice.setAttribute("role", "alert");
  notice.className = "flash flash-error";
  notice.style.cssText =
    "position:fixed;left:50%;bottom:16px;transform:translateX(-50%);z-index:1000;margin:0;" +
    "width:max-content;max-width:min(560px,calc(100vw - 32px));";
  notice.textContent = description ? title + ". " + description : title;
  document.body.appendChild(notice);
  setTimeout(() => notice.remove(), BP_MP_TELL_MS);
}

// The document the editor form holds, or null on a page with no such form.
function bpMediaPickerDoc() {
  const form = document.getElementById("editor-form");
  return form ? form.getAttribute("phx-value-_bp_doc") : null;
}

// The revision of that document: a save that lands moves it, a refused one does not.
function bpMediaPickerRev() {
  const form = document.getElementById("editor-form");
  return form ? form.getAttribute("data-bp-rev") : null;
}

// ── the focus, when a save draws the field again ────────────────────────────
// A row's picker is named by the value it holds, so the save of a new picture or
// alt text puts another picker in its place, and the focus went to the page with
// the old one: from the button the library had just given it back to, or from the
// middle of an alt text. The new picker takes it, with the caret and the words
// typed since the save was sent. `bp:patch-start` and `bp:patch-end` are the
// page's own word round each redraw (root.html.heex).
const BP_MP_KEEPS = [".bp-mp-browse", ".bp-mp-alt"];

function bpMediaPickerHeld() {
  const at = document.activeElement;
  const control = at && at.matches ? BP_MP_KEEPS.find((sel) => at.matches(sel)) : null;
  const picker = control ? at.closest("bp-media-picker") : null;
  if (!picker || !picker._inForm) return null;
  return {
    control: control,
    picker: picker,
    place: picker.parentElement.parentElement,
    doc: bpMediaPickerDoc(),
    from: at.selectionStart,
    to: at.selectionEnd,
    stored: picker._altBefore.stored,
    sent: picker._altBefore.sent
  };
}

// A picture chosen in a field of references is stored under another id than it was
// posted with. The server names the two in the answer to the post (`bp:image-refs`,
// ImageMetadata.renamed_refs/3), so it is known again as the same picture.
const bpRenamedRefs = new Map();

function bpMediaPickerPicture(meta) {
  const id = meta.assetRef || meta.assetId || meta.url;
  return bpRenamedRefs.get(id) || id;
}

// Whether the store holds `words`, as the page knew it before a redraw.
function bpMediaPickerSaved(words, before) {
  return words === before.stored && before.sent.every((one) => one === words);
}

// The picker the page has in `place` now.
function bpMediaPickerIn(place) {
  if (!place || !place.isConnected) return null;
  return place.querySelector(':scope > [phx-hook="BarkparkFieldBridge"] > bp-media-picker');
}

function bpMediaPickerHandOver(held) {
  const at = document.activeElement;
  if ((at && at !== document.body) || held.doc !== bpMediaPickerDoc()) return;
  const same = held.picker.isConnected;
  const next = same ? held.picker : bpMediaPickerIn(held.place);
  const to = next && next.querySelector(held.control);
  // The person may have scrolled on since the save was sent.
  const still = { preventScroll: true };
  if (held.control !== ".bp-mp-alt") return to ? to.focus(still) : undefined;
  const was = held.picker.meta;
  const theirs = next ? next.meta.alt : null;
  // Only words the store does not hold: a text that is saved gives way to a newer one.
  const typed = !same && was.alt !== held.stored && was.alt !== theirs;
  // Words go with their own picture only: a row with no key can have given its
  // place to another. Words with nowhere to go are told on the page.
  const picture = bpMediaPickerPicture(was);
  if (!to || (!same && (!picture || picture !== bpMediaPickerPicture(next.meta)))) {
    if (typed && was.alt) held.picker._tellAltNotKept(was.alt);
    return;
  }
  if (typed) {
    if (theirs !== held.stored && !held.sent.includes(theirs)) next._tellTheirAlt(theirs);
    to.value = was.alt;
    next.setPart("alt", was.alt);
  }
  to.focus(still);
  to.setSelectionRange(held.from, held.to);
}

if (typeof window !== "undefined" && typeof window.addEventListener === "function") {
  let held = null;
  window.addEventListener("bp:patch-start", () => {
    for (const picker of document.querySelectorAll("bp-media-picker")) picker._noteAlt();
    held = bpMediaPickerHeld();
  });
  window.addEventListener("phx:bp:image-refs", (e) => {
    for (const [posted, stored] of Object.entries(e.detail.refs)) bpRenamedRefs.set(posted, stored);
  });
  // A microtask: after a redraw that follows this one at once and the events that
  // came with it, and before a key.
  window.addEventListener("bp:patch-end", () => {
    const was = held;
    held = null;
    if (was) queueMicrotask(() => bpMediaPickerHandOver(was));
  });
  // LiveView posts the whole form, each image's alt text with it, and says when the
  // server has answered. Not a search box in it, which posts an event of its own, nor
  // `_bp_only`, a post of one other field (bp-rejoin-words.js).
  window.addEventListener("phx:push", (e) => {
    const form = e.target;
    const { ref, event, eventType } = e.detail || {};
    if (form.id !== "editor-form" || form.hasAttribute("phx-value-_bp_only")) return;
    if (eventType !== "submit" && (eventType !== "change" || event !== form.getAttribute("phx-change"))) return;
    const post = { rev: bpMediaPickerRev(), answered: false };
    for (const picker of form.querySelectorAll("bp-media-picker")) picker._altPosted(post);
    form.addEventListener("phx:undo-lock:" + ref, () => (post.answered = true), { once: true });
  });
}

class BpMediaPicker extends HTMLElement {
  constructor() {
    super();
    this._mounted = false;
    this._value = "";
    this._busy = false;
    this._meta = { url: "", assetId: "", alt: "", focalX: null, focalY: null, width: null, height: null, lqip: null, mime: "", assetRef: "", source: null, hotspot: null, crop: null, parts: {} };
    // Set once the field holds (or is declared to hold) the reference shape,
    // so a Remove then a new pick keeps writing it.
    this._assetRefShape = false;
    // The alt text the store holds, and those posted that it is not known to hold.
    this._altStored = "";
    this._altPosts = [];
    this._altBefore = { stored: "", sent: [] };
    // The same for the whole value, for the image's other fields.
    this._valueStored = "";
    this._valuePosts = [];
    this._valueBefore = { stored: "", sent: [] };
  }

  connectedCallback() {
    this._strings = bpMediaPickerStrings(this);
    if (this._mounted) return;
    this._mounted = true;
    // A field of a form, not a picker a paper's canvas holds.
    this._inForm = typeof this.closest === "function" && !!this.closest('[phx-update="ignore"][phx-hook="BarkparkFieldBridge"]');

    const raw = this.getAttribute("value") || "";
    // A move in the page (a patch that re-inserts the field) connects it
    // again: what the editor picked since is kept, not read back from the
    // `value` the element was drawn with (the image went empty under them).
    if (this._seenValue === raw) return this._render();
    this._seenValue = raw;
    const parsed = bpParseMediaValue(raw);
    this._altStored = parsed.alt;
    this._altPosts = [];
    this._valueStored = raw;
    this._valuePosts = [];

    if (this._isReferenceMode()) {
      this._value = raw;
      this._meta.assetId = raw;
      // A reference stores the asset ID (a bare uuid), which bpParseMediaValue
      // reads as a "url" — so the preview painted <img src="a97bf457-…"> and
      // never asked for the asset (task-b6c5a62bd7b6082e). Only an actual URL
      // skips the lookup.
      this._meta.url = bpLooksLikeUrl(parsed.url) ? parsed.url : "";
      if (raw && !this._meta.url) this._resolveReferencePreview(raw);
    } else {
      this._value = raw;
      this._meta.url = parsed.url;
      this._meta.assetId = parsed.assetId;
      this._meta.alt = parsed.alt;
      this._meta.focalX = parsed.focalX;
      this._meta.focalY = parsed.focalY;
      this._meta.width = parsed.width;
      this._meta.height = parsed.height;
      this._meta.lqip = parsed.lqip;
      this._meta.hotspot = parsed.hotspot || null;
      this._meta.crop = parsed.crop || null;
      this._takeStored(parsed, this._value);
    }

    this._render();
  }

  // The stored object, whichever shape it has (`bpStoredImage`).
  _takeStored(parsed, raw) {
    this._takeAssetRef(parsed);
    if (!this._meta.source) this._meta.source = bpStoredImage(raw);
  }

  // The reference shape: remember the ref and the stored object, and find a
  // preview. A Sanity image id maps to Barkpark's Sanity-compatible image URL
  // with no request; a Barkpark asset document id is read like a mediaAsset
  // reference.
  _takeAssetRef(parsed) {
    if (this.getAttribute("value-shape") === "asset-ref") this._assetRefShape = true;
    this._meta.assetRef = parsed.assetRef || "";
    this._meta.source = parsed.source || null;
    if (!this._meta.assetRef) return;
    this._assetRefShape = true;
    if (this._meta.url) return;
    const sanityUrl = bpSanityImageUrl(this._meta.assetRef, this._scopePrefix(), this._dataset(), 800);
    if (sanityUrl) this._meta.url = sanityUrl;
    else this._resolveReferencePreview(this._meta.assetRef);
  }

  _isAssetRefShape() {
    return this._assetRefShape || this.getAttribute("value-shape") === "asset-ref";
  }

  // Gyldendal parity E1 — opt-in affordances on the DEFAULT variant only.
  // `hotspot`: click the preview to set a focal point (a marker shows it);
  // `alt`: an alt-text input under the preview. Absent → byte-identical render.
  _wantsHotspot() {
    return this.hasAttribute("hotspot") && !this._isGhost() && !this._isBar() && !this._isReferenceMode();
  }

  _wantsAlt() {
    return this.hasAttribute("alt") && !this._isGhost() && !this._isReferenceMode();
  }

  async _resolveReferencePreview(docId) {
    if (!docId) return;
    const headers = { Accept: "application/json" };
    const tok = this._token();
    if (tok) headers["Authorization"] = "Bearer " + tok;
    // ACCOUNT-SESSION FALLBACK (gfr-w1-account-session-bearer-gap): with no
    // bearer we take RequireBearerOrSessionToken's cookie branch, which
    // requires this header. Sent ONLY when the token is genuinely empty.
    else headers["x-requested-with"] = "bp-media-picker";
    try {
      // Read the asset DOCUMENT the way Studio holds it (task-b6c5a62bd7b6082e):
      // an uploaded asset is a draft (`drafts.asset-<uuid>`), so the default
      // published perspective answered 404 for every one; its id carries the
      // `asset-` prefix while the stored reference is the bare uuid; and the
      // scoped mirror wraps the document in {result: …}. Missing any of the
      // three left every mediaAsset reference showing "Image unavailable".
      const id = String(docId);
      const assetDocId = id.startsWith("asset-") ? id : "asset-" + id;
      const url =
        this._scopePrefix() +
        "/v1/data/doc/" +
        encodeURIComponent(this._dataset()) +
        "/mediaAsset/" +
        encodeURIComponent(assetDocId) +
        "?perspective=drafts";
      const r = await fetch(url, { credentials: "same-origin", headers: headers });
      if (!r.ok) return;
      const body = await r.json();
      const doc = (body && body.result) || body || {};
      const fi = doc.fileInfo || (doc.content && doc.content.fileInfo) || {};
      this._meta.url = fi.url || "";
      this._meta.mime = fi.mimeType || "";
      this._renderPreview();
    } catch (_e) {
      /* preview optional */
    }
  }

  // A translated string bound for an HTML attribute or text.
  _attr(text) {
    return String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
  }

  // The paper editor's image fields swap the drop target's copy for their own
  // through CSS (`content: attr(data-label-*)`, bp-paper-editor-shell.css), on
  // the empty AND the broken card. The words ride here so they are the
  // viewer's language, not the stylesheet's.
  _labelAttrs() {
    return (
      ' data-label-short="' + this._attr(this._t("add_short", "+ Add image")) + '"' +
      ' data-label-add="' + this._attr(this._t("add_an_image", "Add an image")) + '"' +
      ' data-label-featured="' + this._attr(this._t("add_featured", "Add a featured image")) + '"' +
      ' data-label-hint="' + this._attr(this._t("drop_hint", "Drop a file, click to upload, or browse the library")) + '"'
    );
  }

  _t(key, fallback) {
    const strings = this._strings || {};
    return typeof strings[key] === "string" ? strings[key] : fallback;
  }

  // ── an image chosen for a field that is gone ──────────────────────────────
  // The library or an upload can be open when somebody else's save takes the
  // row away. There is no field to put the image in, and it goes in no other
  // row: the page says that it was not added. It is in the library.
  _isGone() {
    return !!this._inForm && this.isConnected === false;
  }

  _tellNotAdded(name) {
    bpMediaPickerTell(
      this._t("not_added", "The image was not added") + (name ? ": " + name : ""),
      this._t("not_added_why", "Its field was removed or changed first. The image is in the library: choose it again where you want it.")
    );
  }

  // ── the alt text the store holds ──────────────────────────────────────────
  // An image outside a row is not drawn again by the page's own save, so its
  // `value` says what was stored before it. `post` is one of the whole form.
  _altPosted(post) {
    const alt = this._meta.alt;
    if (this._storedAlt() !== alt || this._altPosts.length) this._altPosts.push({ alt: alt, post: post });
    if (this._storedValue() !== this._value || this._valuePosts.length) this._valuePosts.push({ value: this._value, post: post });
  }

  // A post is stored when it is answered and the document has another revision.
  _storedAlt() {
    const rev = bpMediaPickerRev();
    while (this._altPosts.some((one) => one.post.answered && one.post.rev !== rev)) this._altStored = this._altPosts.shift().alt;
    return this._altStored;
  }

  _storedValue() {
    const rev = bpMediaPickerRev();
    while (this._valuePosts.some((one) => one.post.answered && one.post.rev !== rev)) this._valueStored = this._valuePosts.shift().value;
    return this._valueStored;
  }

  // As the page knows it before a redraw, which can bring another revision.
  _noteAlt() {
    this._altBefore = { stored: this._storedAlt(), sent: this._altPosts.map((one) => one.alt) };
    this._valueBefore = { stored: this._storedValue(), sent: this._valuePosts.map((one) => one.value) };
  }

  // The same of another field of the image, such as a caption.
  _partBefore(name) {
    const { stored, sent } = this._valueBefore;
    return { stored: bpStoredText(stored, name), sent: sent.map((value) => bpStoredText(value, name)) };
  }

  // What such a field is called on the page (Desk.ImageParts), else its own name.
  _partLabel(name) {
    const box = document.querySelector(
      '[data-desk-image-for="' + CSS.escape(this.id) + '"][data-desk-image-part="' + CSS.escape(name) + '"]'
    );
    const label = box && box.labels && box.labels[0];
    return label ? label.textContent.trim() : name;
  }

  // `name` is another field of the image than the alt text, here and below.
  _tellTheirAlt(theirs, name) {
    bpMediaPickerTell(
      this._t("alt_both", "Updated by another user — your unsaved edits are kept.") +
        " " + (name ? this._partLabel(name) : this._t("alt", "Alt text")) + ": “" + theirs + "”"
    );
  }

  _tellAltNotKept(words, name) {
    bpMediaPickerTell(
      name
        ? this._t("part_not_kept", "%{field} was not kept").replace("%{field}", () => this._partLabel(name))
        : this._t("alt_not_kept", "The alt text was not kept"),
      this._t("alt_not_kept_why", "Its image was changed or removed first, or none was chosen yet. You wrote: “%{text}”").replace("%{text}", () => words)
    );
  }

  // The row can also go in the moment before the choice is posted (the hidden
  // input's own delay); LiveView then drops the post. Not when the picker only
  // moved, was drawn anew, or another document was opened.
  //
  // So can a refused upload's: LiveView holds a redraw back until the page's own
  // post is answered, so the field can show the words and go a moment later.
  // They are then said on the page. A patch runs to its end in one go: the
  // microtask comes after all of it.
  //
  // The save of the picture before this choice draws the field again too. The
  // choice then goes on in the new picker, or is told.
  _tellWhatWasLeft() {
    for (const kind of ["_lastPick", "_lastError"]) {
      const left = this[kind];
      this[kind] = null;
      if (!left || Date.now() >= left.until) continue;
      queueMicrotask(() => {
        if (this.isConnected) this[kind] = this[kind] || left;
        else if (bpMediaPickerDoc() !== left.doc) return;
        else if (left.over ? !this._putIn(left) : !document.getElementById(left.input)) {
          left.tell();
          if (left.over) this._tellPartsLeft();
        }
      });
    }
  }

  // The choice did not go in the field drawn anew: the words of the image's other
  // fields that are not saved, and not there, are said on the page.
  _tellPartsLeft() {
    const next = this._drawnAnew();
    const here = (next && next._meta.source) || {};
    const mine = this._meta.parts || {};
    for (const name of Object.keys(mine)) {
      if (!mine[name] || mine[name] === bpText(here[name])) continue;
      if (!bpMediaPickerSaved(mine[name], this._partBefore(name))) this._tellAltNotKept(mine[name], name);
    }
  }

  // The picker drawn in this one's place. The input's id names the field and the
  // row; in a list of images it names the value (array_field.ex), and the row is
  // the element the library or the upload was opened in.
  _drawnAnew() {
    const input = this._hiddenInput();
    if (input) return input.parentElement.querySelector(":scope > bp-media-picker");
    return /^bp-aref-/.test(this.dataset.bridgeTarget) && this._from ? bpMediaPickerIn(this._from.place) : null;
  }

  // Puts the choice this picker holds in the one drawn in its place. Only over a
  // picture the choice was made over (`left.over`): any other is somebody else's,
  // or another row's. An empty field in a row known by its number can be any row.
  _putIn(left) {
    if (!left.doc || left.doc !== bpMediaPickerDoc()) return false;
    const next = this._drawnAnew();
    if (!next) return false;
    const now = bpMediaPickerPicture(next._meta);
    if (now === bpMediaPickerPicture(this._meta)) {
      this._tellPartsLeft();
      return true;
    }
    if (!left.over.some((meta) => bpMediaPickerPicture(meta) === now)) return false;
    if (!now && /[-[]\d+[-\]]/.test(this.dataset.bridgeTarget)) return false;
    next._takeChoice(this, left);
    return true;
  }

  // What else is stored here now, such as another editor's caption, stays, unless
  // the picture was removed before the choice.
  _takeChoice(from, left) {
    const over = this._meta;
    const meta = from.meta;
    const { stored, sent } = from._altBefore;
    const before = left.over[0].alt;
    if (left.late) {
      // The words are here, also those written since the redraw. With none, before
      // or now, the picture's own from the library stands.
      const written = over.alt !== bpParseMediaValue(this._seenValue).alt;
      const keeps = !written && this._keepsWords(from, null, before, over.alt, left);
      if (!keeps && (before || over.alt)) meta.alt = over.alt;
    } else if (!left.cleared && !sent.length && meta.alt === stored && before === stored) {
      // An alt text nobody touched here is not written over theirs.
      meta.alt = over.alt;
    } else if (meta.alt !== over.alt && over.alt !== stored && !sent.includes(over.alt)) {
      this._tellTheirAlt(over.alt);
    }
    meta.parts = this._takeParts(from, left);
    meta.source = left.cleared ? null : bpWithoutPicture(over.source);
    this._meta = meta;
    this._assetRefShape = this._assetRefShape || from._assetRefShape;
    // The second time for a hotspot and crop: they are written on a stored picture.
    this._commitValue();
    this._commitValue();
    this._renderPreview();
    if (this._altInput) this._altInput.value = meta.alt || "";
    this._notePick(over, left.tell, left.cleared);
    this._emit();
  }

  // The image's other fields, such as a caption, as the choice goes in. What was
  // written in this field stands.
  _takeParts(from, left) {
    const here = this._meta.source || {};
    const mine = from._meta.parts || {};
    if (left.cleared) {
      // The words went with the picture. Newer ones, from somebody else, are told.
      for (const name of Object.keys(bpWithoutPicture(here) || {})) {
        const now = bpText(here[name]);
        const { stored, sent } = from._partBefore(name);
        if (!now || name === "alt" || name[0] === "_" || now === mine[name]) continue;
        if (now !== stored && !sent.includes(now)) this._tellTheirAlt(now, name);
      }
      return mine;
    }
    const parts = Object.assign({}, this._meta.parts);
    for (const name of Object.keys(mine)) {
      if (!(name in parts) && this._keepsWords(from, name, mine[name], bpText(here[name]), left)) parts[name] = mine[name];
    }
    return parts;
  }

  // Whether `mine`, words `from` holds, go over `now`, those stored here. Saved words
  // do not. Unsaved ones go over what they were written over. When somebody else's
  // are newer, the ones that give way are told: theirs right after the redraw, and
  // `mine` when the choice comes later, as theirs have been on the page since then.
  _keepsWords(from, name, mine, now, left) {
    const before = name ? from._partBefore(name) : from._altBefore;
    if (mine === now || bpMediaPickerSaved(mine, before)) return false;
    if (now === before.stored || before.sent.includes(now)) return true;
    if (!left.late) this._tellTheirAlt(now, name);
    else if (mine) from._tellAltNotKept(mine, name);
    return !left.late;
  }

  _noted(input, ms, tell) {
    const doc = bpMediaPickerDoc();
    return input && doc !== null && ms > 0 ? { input: input.id, doc: doc, until: Date.now() + ms, tell: tell } : null;
  }

  _hiddenInput() {
    return document.getElementById(this.dataset.bridgeTarget || "");
  }

  // A choice (a picture, or none) that is not posted yet, and each picture held
  // since the last post. `_emit` drops it as it is posted.
  _notePick(was, tell, cleared) {
    const input = this._hiddenInput();
    const delay = input ? parseInt(input.getAttribute("phx-debounce"), 10) : NaN;
    const before = this._lastPick || { over: [], cleared: false };
    const note = this._noted(input, delay, tell);
    this._lastPick =
      note && Object.assign(note, { until: Infinity, ms: delay, over: [...before.over, was], cleared: !!cleared || before.cleared });
  }

  // Where the library or an upload is opened: the field can be drawn again before
  // a picture comes.
  _noteFrom() {
    if (this._inForm && this.isConnected) this._from = { doc: bpMediaPickerDoc(), place: this.parentElement.parentElement };
  }

  disconnectedCallback() {
    this._mounted = false;
    this._tellWhatWasLeft();
    const hadFocus = this._menuHasFocus();
    this._closeContextMenu();
    // A remote save re-mounts the field (its wrapper's id changes), so the
    // menu goes with this element. If focus was in it, land it on the new
    // picker's "…" instead of <body>.
    if (hadFocus && this._bar && this.id) {
      const id = this.id;
      setTimeout(() => {
        if (document.activeElement && document.activeElement !== document.body) return;
        const next = Array.prototype.find.call(document.querySelectorAll("bp-media-picker"), (p) => p.id === id && p.isConnected);
        if (next && typeof next._focusAfterMenu === "function") next._focusAfterMenu();
      }, 0);
    }
  }

  // Focus is in the open menu, or on the "…" that opened it.
  _menuHasFocus() {
    const a = document.activeElement;
    return !!(a && ((this._menuEl && this._menuEl.contains(a)) || (this._menuAnchor && this._menuAnchor.contains(a))));
  }

  // Where focus goes when the menu is gone under it: the "…", else the
  // field's own focusable box.
  _focusAfterMenu() {
    // In this order (a selector list would answer in document order, and the
    // frame comes before its own "…").
    for (const sel of [".bp-mp-options", ".bp-mp-frame", ".bp-mp-bar", ".bp-mp-empty"]) {
      const t = this.querySelector(sel);
      if (t && typeof t.focus === "function") return t.focus();
    }
  }

  // Ghost chrome (pd-doctrine rule 6): drop the visible actions row; actions
  // ride the empty-card click + a right-click context menu instead.
  _isBar() {
    return this.getAttribute("chrome") === "bar";
  }

  _isGhost() {
    return this.getAttribute("chrome") === "ghost";
  }

  get value() {
    return this._value;
  }

  set value(v) {
    if (v === this._value) return;
    this._value = v || "";
    if (this._isReferenceMode()) {
      this._meta.assetId = this._value;
      this._meta.url = "";
      if (this._value) this._resolveReferencePreview(this._value);
    } else {
      const parsed = bpParseMediaValue(this._value);
      this._meta.url = parsed.url;
      this._meta.assetId = parsed.assetId;
      this._meta.alt = parsed.alt;
      this._meta.focalX = parsed.focalX;
      this._meta.focalY = parsed.focalY;
      this._meta.width = parsed.width;
      this._meta.height = parsed.height;
      this._meta.lqip = parsed.lqip;
      this._meta.hotspot = parsed.hotspot || null;
      this._meta.crop = parsed.crop || null;
      // What was typed for the value before belongs to that one.
      this._meta.parts = {};
      this._takeStored(parsed, this._value);
    }
    this._renderPreview();
  }

  get meta() {
    return Object.assign({}, this._meta);
  }

  // ── the desk's image parts (bp-desk-image.js) ─────────────────────────────
  // A field of the image object (`alt`, a caption) as typed in its input.
  setPart(name, value) {
    if (typeof name !== "string" || name === "") return;
    const v = typeof value === "string" ? value : "";
    if (name === "alt") this._meta.alt = v;
    else this._meta.parts = Object.assign({}, this._meta.parts, { [name]: v });
    this._commitValue();
    this._emit();
  }

  // The hotspot and crop the dialog starts from (Sanity's defaults when unset).
  hotspotCrop() {
    const src = this._meta.source || {};
    const fx = bpFocalCoord(this._meta.focalX);
    const fy = bpFocalCoord(this._meta.focalY);
    let h = bpImagePart(this._meta.hotspot, BP_HOTSPOT_KEYS);
    if (!h && bpImagePart(src.hotspot, BP_HOTSPOT_KEYS))
      h = Object.assign({}, src.hotspot, fx != null && fy != null ? { x: fx, y: fy } : {});
    const c = bpImagePart(this._meta.crop, BP_CROP_KEYS);
    return {
      hotspot: h ? { x: h.x, y: h.y, width: h.width, height: h.height } : { x: 0.5, y: 0.5, width: 1, height: 1 },
      crop: c ? { top: c.top, bottom: c.bottom, left: c.left, right: c.right } : { top: 0, bottom: 0, left: 0, right: 0 }
    };
  }

  // The dialog's write: both, as Sanity stores them on the image object.
  setHotspotCrop(hotspot, crop) {
    if (!bpImagePart(hotspot, BP_HOTSPOT_KEYS) || !bpImagePart(crop, BP_CROP_KEYS)) return;
    this._meta.hotspot = hotspot;
    this._meta.crop = crop;
    this._meta.focalX = hotspot.x;
    this._meta.focalY = hotspot.y;
    this._commitValue();
    this._emit();
  }

  // The image the dialog draws: the preview's, larger where the route can.
  dialogImageUrl() {
    const url = this._meta.url || "";
    return url.replace(/\?w=800&fit=max$/, "?w=1600&fit=max");
  }

  _dataset() {
    return this.getAttribute("dataset") || "production";
  }

  // Scoped-surface URL prefix ("/w/<ws>/p/<proj>", tsk-url-p2). "" on the
  // flat surface keeps every fetch byte-identical to the legacy paths.
  _scopePrefix() {
    return this.getAttribute("scope-prefix") || "";
  }

  _token() {
    return this.getAttribute("data-token") || "";
  }

  _isReferenceMode() {
    return this.getAttribute("value-mode") === "reference";
  }

  _commitValue() {
    if (this._isReferenceMode()) {
      this._value = this._meta.assetId || "";
    } else if (!this._meta.assetRef && !this._meta.url && !this._meta.assetId) {
      this._value = bpSerializeNoPicture(this._meta, this._isAssetRefShape());
    } else if (this._isAssetRefShape() && this._meta.assetRef) {
      // An image stored as {url, assetId} in a field declared to write
      // references has no ref: it keeps its shape until another is chosen.
      // Written as a reference it became the empty value, and was gone.
      this._value = bpSerializeAssetRefValue(this._meta);
    } else {
      this._value = bpSerializeMediaValue(this._meta.url, this._meta.assetId, {
        alt: this._meta.alt,
        focalX: this._meta.focalX,
        focalY: this._meta.focalY,
        width: this._meta.width,
        height: this._meta.height,
        lqip: this._meta.lqip,
        hotspot: this._meta.hotspot,
        crop: this._meta.crop,
        parts: this._meta.parts,
        source: this._meta.source
      });
    }
    // What was written is the stored object from now on (its hotspot and
    // crop belong to this asset). An empty value holds none.
    this._meta.source = this._isReferenceMode() ? null : bpStoredImage(this._value);
  }

  _emit() {
    this.dispatchEvent(
      new CustomEvent("bp-change", {
        bubbles: true,
        composed: false,
        detail: { value: this._value }
      })
    );
    // LiveView posts the hidden input by a timer it set just now, anew for each
    // change. This one runs right after it.
    const pick = this._lastPick;
    if (!pick) return;
    clearTimeout(pick.timer);
    pick.timer = setTimeout(() => {
      if (this._lastPick === pick) this._lastPick = null;
    }, pick.ms);
  }

  _render() {
    const ghost = this._isGhost();
    // Read once per render: the old path in _renderPreview stays untouched.
    this._bar = this._isBar();

    // Ghost chrome omits the whole actions row (no Upload / Browse / Remove
    // buttons ever) — but the file input must still exist for the file dialog,
    // so it rides bare when there's no `.bp-mp-upload` label to host it.
    const actionsHtml = ghost
      ? '<input class="bp-mp-file" type="file" accept="image/*" hidden />'
      : '<div class="bp-mp-actions">' +
        // tabindex + role: a <label> is not focusable and the [hidden] input is
        // not either, so without them Tab skipped Upload — and with an image set
        // it is the only way to choose a new file. Enter/Space are wired below.
        '<label class="bp-mp-upload btn btn-sm" role="button" tabindex="0">' +
        '<span>' + this._t("upload_button", "Upload") + '</span>' +
        '<input type="file" accept="image/*" hidden />' +
        "</label>" +
        '<button type="button" class="bp-mp-browse btn btn-sm">' + this._t("browse", "Browse library") + '</button>' +
        '<button type="button" class="bp-mp-clear btn btn-destructive btn-sm">' + this._t("remove", "Remove") + '</button>' +
        "</div>";

    const altHtml = this._wantsAlt()
      ? '<label class="bp-mp-alt-row"><span class="bp-mp-alt-label">' + this._t("alt", "Alt text") + '</span>' +
        '<input class="bp-mp-alt" type="text" placeholder="' + this._t("alt_placeholder", "Describe the image for people who cannot see it") + '" /></label>'
      : "";

    this.innerHTML =
      '<div class="bp-mp-preview"' + (this._wantsHotspot() ? ' data-hotspot="true"' : "") + "></div>" +
      altHtml +
      actionsHtml +
      '<div class="bp-mp-error" role="alert"></div>';

    this._altInput = this.querySelector(".bp-mp-alt");
    if (this._altInput) {
      this._altInput.value = this._meta.alt || "";
      this._altInput.addEventListener("input", (e) => {
        this._meta.alt = e.target.value;
        this._commitValue();
        this._emit();
      });
    }

    this._previewEl = this.querySelector(".bp-mp-preview");
    this._errorEl = this.querySelector(".bp-mp-error");
    this._fileInput = this.querySelector('input[type="file"]');
    this._clearBtn = this.querySelector(".bp-mp-clear");
    this._browseBtn = this.querySelector(".bp-mp-browse");

    this._fileInput.addEventListener("change", (e) => {
      const f = e.target.files && e.target.files[0];
      if (f) this._takeFile(f);
      e.target.value = "";
    });

    const uploadLabel = this.querySelector(".bp-mp-upload");
    if (uploadLabel) {
      uploadLabel.addEventListener("keydown", (e) => {
        if (this._busy) return;
        if (e.key === "Enter" || e.key === " ") {
          e.preventDefault();
          this._fileInput.click();
        }
      });
    }

    // Browse/Remove buttons exist only in the default variant (ghost drops the
    // whole row and routes those actions through the context menu instead).
    if (this._clearBtn) {
      // The button hides itself once the field is empty, so focus would fall
      // to <body>; it takes the same path as the menu's Remove.
      this._clearBtn.addEventListener("click", () => this._removeAndFocusEmpty());
    }
    if (this._browseBtn) {
      // Safari gives a pressed button no focus, and the library gives the focus
      // back to where it was.
      this._browseBtn.addEventListener("click", () => {
        this._browseBtn.focus();
        this._openBrowser();
      });
    }

    // Ghost mode's actions are right-click-only — a hover tooltip is the
    // doctrine-sanctioned discoverability affordance (rule 5: hover tooltips +
    // context menus). Never set in the default variant (byte-identical render).
    if (ghost && !this.title) {
      this.title = this._t("options", "Right-click for image options");
    }

    // Empty-state card = click/keyboard target for the file dialog.
    // Delegated once (the preview's innerHTML is replaced on every render).
    this._previewEl.addEventListener("click", (e) => {
      if (this._busy) return;
      if (e.target.closest(".bp-mp-empty, .bp-mp-bar-upload")) {
        this._fileInput.click();
        return;
      }
      // Select is the library; with none wired, the file dialog (as the
      // ghost menu's Browse falls back).
      const select = e.target.closest(".bp-mp-bar-select");
      if (select) {
        select.focus();
        if (!this._openBrowser()) this._fileInput.click();
        return;
      }
      const crop = e.target.closest(".bp-mp-crop");
      if (crop) {
        const dialog = window.BarkparkDeskImage;
        if (dialog && typeof dialog.open === "function") dialog.open(this, crop);
        return;
      }
      // The frame's "…": a toggle for the image's menu, under the button.
      const options = e.target.closest(".bp-mp-options");
      if (options) {
        if (this._menuAnchor === options) this._closeContextMenu(true);
        else this._openContextMenu(0, 0, options);
        return;
      }
      // Gyldendal parity E1: with `hotspot`, a click on the image IS the
      // focal-point gesture (Sanity's hotspot without the crop rectangle).
      if (this._wantsHotspot()) {
        const img = e.target.closest(".bp-mp-preview-img");
        if (!img) return;
        const focal = bpMediaFocalFromClick(img.getBoundingClientRect(), e.clientX, e.clientY);
        if (!focal) return;
        this._meta.focalX = focal.x;
        this._meta.focalY = focal.y;
        this._meta.hotspot = null;
        this._commitValue();
        this._renderFocalMarker();
        this._emit();
      }
    });
    this._previewEl.addEventListener("keydown", (e) => {
      if (this._busy) return;
      if ((e.key === "Enter" || e.key === " ") && e.target.closest(".bp-mp-empty")) {
        e.preventDefault();
        this._fileInput.click();
      }
    });

    // Root-level listeners bind ONCE per element, not once per render: a
    // ProseMirror node move disconnects + reconnects the element, re-running
    // connectedCallback → _render — binding here unguarded would stack
    // duplicate contextmenu/drag handlers on every remount.
    this._dragDepth = 0;
    if (!this._rootListenersBound) {
      this._rootListenersBound = true;

      // Ghost variant: a right-click on the field opens the calm actions menu.
      // Checked per-event (not at bind time) so the guard stays correct even if
      // the `chrome` attribute changes after mount.
      this.addEventListener("contextmenu", (e) => {
        if (!this._isGhost()) return;
        e.preventDefault();
        this._openContextMenu(e.clientX, e.clientY);
      });

      // The whole component accepts a dropped image — empty OR selected
      // (drop replaces). dragenter/leave pair via a counter so child
      // elements don't flicker the highlight off.
      this.addEventListener("dragover", (e) => {
        e.preventDefault();
      });
      this.addEventListener("dragenter", (e) => {
        e.preventDefault();
        this._dragDepth++;
        this.classList.add("bp-mp-drag-over");
      });
      this.addEventListener("dragleave", () => {
        this._dragDepth = Math.max(0, this._dragDepth - 1);
        if (this._dragDepth === 0) this.classList.remove("bp-mp-drag-over");
      });
      this.addEventListener("drop", (e) => {
        e.preventDefault();
        this._dragDepth = 0;
        this.classList.remove("bp-mp-drag-over");
        const f = e.dataTransfer && e.dataTransfer.files && e.dataTransfer.files[0];
        if (f) this._takeFile(f);
      });
      // The bar's "or paste": an image pasted while focus is in the EMPTY bar
      // uploads, as a drop does. A set image takes a paste only on its frame,
      // whose name says so ("Drop or paste an image to replace it"); anywhere
      // else in a filled field (the "…", its menu) a paste does nothing, as in
      // the old Studio. Text pastes (the alt input) pass through.
      this.addEventListener("paste", (e) => {
        if (!this._isBar() || this._busy) return;
        const onFrame = this.hasAttribute("data-bar-filled") && e.target && e.target.classList && e.target.classList.contains("bp-mp-frame");
        if (!this.hasAttribute("data-bar-empty") && !onFrame) return;
        const f = bpMediaPickerPastedImage(e.clipboardData);
        if (!f) return;
        e.preventDefault();
        this._takeFile(f);
      });
    }

    this._renderPreview();
  }

  // Returns TRUE when the asset-browser modal actually opened, FALSE when no
  // browser is wired (window.BpAssetBrowser absent) — hosts use the report to
  // fall back to the file dialog instead of leaving a click dead.
  _openBrowser() {
    const ensure = window.BpAssetBrowser && window.BpAssetBrowser.ensure;
    if (!ensure) return false;
    this._noteFrom();
    const browser = ensure();
    browser.open({
      dataset: this._dataset(),
      token: this._token(),
      scopePrefix: this._scopePrefix(),
      accept: "image/*",
      strings: this._strings,
      opener: () => this._libraryButton(),
      onSelect: (detail) => this._selectAsset(detail)
    });
    return true;
  }

  // The button that opens the library, as the field is drawn now. In the bar
  // "Select" is gone once a picture is chosen: its menu has it.
  _libraryButton() {
    if (!this.isConnected) return null;
    const bar = this._bar && (this.querySelector(".bp-mp-bar-select") || this.querySelector(".bp-mp-options"));
    return bar || this._browseBtn;
  }

  _clearValue() {
    const was = this._meta;
    this._value = "";
    // The stored object goes with the image; the shape stays (_assetRefShape).
    this._meta = { url: "", assetId: "", alt: "", focalX: null, focalY: null, width: null, height: null, lqip: null, mime: "", assetRef: "", source: null, hotspot: null, crop: null, parts: {} };
    this._renderPreview();
    // With its row gone, the picture is gone too: nothing to tell.
    const tell = () => this._drawnAnew() && bpMediaPickerTell(this._t("not_removed", "The image was not removed: it was changed first"));
    if (this._inForm) this._notePick(was, tell, true);
    this._emit();
  }

  // ── public host API — call these instead of poking .bp-mp-* internals ──────
  // Ghost-chrome hosts (the canvas node-view) drive the picker through these so
  // they never depend on the internal button DOM (which ghost mode omits).

  // Open the native file dialog (upload a new file). No-op while busy.
  openFileDialog() {
    if (this._busy) return;
    if (this._fileInput) this._fileInput.click();
  }

  // Open the asset-library browser modal. Returns true when it opened, false
  // when no asset browser is wired (so hosts can fall back to the file dialog).
  openBrowser() {
    return this._openBrowser();
  }

  // ── the ghost-chrome context menu (Upload / Browse / Remove) ───────────────
  //
  // A small self-contained calm menu positioned at the cursor. Items use the
  // Studio `.btn` styling; container styling is inlined so the menu is fully
  // self-contained (it appends to <body>, outside the light-DOM WC). Dismisses
  // on Escape, click-away, or after an action fires.
  // `anchor` (chrome="bar"'s "…" button): the menu opens under it, right
  // edges aligned, the button says it is expanded, and focus returns to it.
  _openContextMenu(x, y, anchor) {
    this._closeContextMenu();

    const hasValue = !!(
      this._meta.url ||
      this._meta.assetId ||
      bpParseMediaValue(this._value).url
    );
    // busy mirrors default chrome's _setBusy: items stay VISIBLE but disabled
    // while an upload is in flight — never a menu item that silently no-ops.
    const items = bpMediaPickerMenuItems({ hasValue, canUpload: true, busy: this._busy, strings: this._strings, variant: this._bar ? "bar" : undefined });

    // Focus-restore anchor: whatever was focused before the menu opened (the
    // empty-state card, usually) so Escape lands the keyboard user back where
    // they were instead of dropping focus to <body>.
    this._menuPrevFocus = anchor ||
      (document.activeElement && document.activeElement !== document.body
        ? document.activeElement
        : this.querySelector(".bp-mp-empty"));
    this._menuAnchor = anchor || null;
    if (anchor) anchor.setAttribute("aria-expanded", "true");

    const menu = document.createElement("div");
    menu.className = "bp-mp-menu";
    menu.setAttribute("role", "menu");
    menu.setAttribute("aria-label", this._t("image_options", "Image options"));
    menu.style.cssText =
      "position:fixed;z-index:1000;display:flex;flex-direction:column;gap:2px;" +
      "min-width:160px;padding:4px;border-radius:8px;" +
      "background:var(--popover,var(--bg,#fff));color:var(--fg,inherit);" +
      "border:1px solid var(--border,rgba(0,0,0,0.12));" +
      "box-shadow:0 6px 20px rgba(0,0,0,0.16);";
    menu.style.left = x + "px";
    menu.style.top = y + "px";
    // Right-clicking the menu itself must not stack the native menu on ours.
    menu.addEventListener("contextmenu", (e) => e.preventDefault());

    for (const item of items) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className =
        "bp-mp-menu-item btn btn-sm" + (item.destructive ? " btn-destructive" : "");
      btn.setAttribute("role", "menuitem");
      btn.style.cssText = "justify-content:flex-start;width:100%;text-align:left;";
      btn.textContent = item.label;
      if (item.disabled) {
        btn.disabled = true;
        btn.setAttribute("aria-disabled", "true");
      }
      btn.addEventListener("click", () => {
        this._closeContextMenu(true);
        this._runMenuAction(item.id);
      });
      menu.appendChild(btn);
    }

    document.body.appendChild(menu);
    this._menuEl = menu;

    if (anchor && typeof anchor.getBoundingClientRect === "function" && typeof menu.getBoundingClientRect === "function") {
      const a = anchor.getBoundingClientRect();
      menu.style.left = Math.max(0, a.right - menu.getBoundingClientRect().width) + "px";
      menu.style.top = a.bottom + 4 + "px";
    }

    // Clamp inside the viewport so a right-click near an edge stays reachable.
    if (typeof menu.getBoundingClientRect === "function" && typeof window !== "undefined") {
      const r = menu.getBoundingClientRect();
      if (r.right > window.innerWidth) menu.style.left = Math.max(0, window.innerWidth - r.width - 4) + "px";
      if (r.bottom > window.innerHeight) menu.style.top = Math.max(0, window.innerHeight - r.height - 4) + "px";
    }

    const focusables = () =>
      Array.prototype.slice.call(menu.querySelectorAll(".bp-mp-menu-item:not([disabled])"));
    const first = focusables()[0];
    if (first && typeof first.focus === "function") {
      first.focus();
    } else if (typeof menu.focus === "function") {
      // All items disabled (busy) — park focus on the menu container so Escape
      // and the away-dismiss still work for a keyboard user.
      menu.tabIndex = -1;
      menu.focus();
    }

    // role=menu keyboarding: Escape dismisses (swallowed — a host Escape
    // handler must not also fire), arrows/Home/End walk the enabled items,
    // Tab walks OUT of a menu so it dismisses and lets focus move on.
    this._menuKeyHandler = (e) => {
      if (e.key === "Escape") {
        e.preventDefault();
        e.stopPropagation();
        this._closeContextMenu(true);
        return;
      }
      if (e.key === "Tab") {
        // Focus goes back where the menu opened first, so the browser's Tab
        // moves on from there (the menu lives at the end of <body>, so a Tab
        // from inside it landed on the page's first stop, the skip link).
        const back = this._menuPrevFocus;
        if (back && typeof back.focus === "function" && back.isConnected !== false) back.focus();
        this._closeContextMenu();
        return;
      }
      if (e.key === "ArrowDown" || e.key === "ArrowUp" || e.key === "Home" || e.key === "End") {
        const its = focusables();
        if (!its.length) return;
        e.preventDefault();
        const idx = its.indexOf(document.activeElement);
        let next;
        if (e.key === "Home") next = 0;
        else if (e.key === "End") next = its.length - 1;
        else if (e.key === "ArrowDown") next = idx < 0 ? 0 : (idx + 1) % its.length;
        else next = idx < 0 ? its.length - 1 : (idx - 1 + its.length) % its.length;
        if (typeof its[next].focus === "function") its[next].focus();
      }
    };
    // A press on the "…" button itself is left to its click, which toggles.
    this._menuAwayHandler = (e) => {
      if (this._menuAnchor && this._menuAnchor.contains(e.target)) return;
      if (this._menuEl && !this._menuEl.contains(e.target)) this._closeContextMenu();
    };
    // A fixed-position menu must not drift away from its field — any scroll
    // (capture catches inner scrollers) or resize dismisses it, like native menus.
    this._menuViewportHandler = () => this._closeContextMenu();
    document.addEventListener("keydown", this._menuKeyHandler, true);
    if (typeof window !== "undefined" && typeof window.addEventListener === "function") {
      window.addEventListener("scroll", this._menuViewportHandler, true);
      window.addEventListener("resize", this._menuViewportHandler);
    }
    // Defer the click-away bind a tick so the opening right-click doesn't
    // immediately dismiss the menu it just spawned.
    this._menuAwayArm = setTimeout(() => {
      document.addEventListener("mousedown", this._menuAwayHandler, true);
    }, 0);
  }

  // restoreFocus: true on Escape / a chosen action (keyboard continuity);
  // absent on click-away / scroll / disconnect (focus must follow the click,
  // and a removed element must never yank focus).
  _closeContextMenu(restoreFocus) {
    if (this._menuAwayArm) {
      clearTimeout(this._menuAwayArm);
      this._menuAwayArm = null;
    }
    if (this._menuEl && this._menuEl.parentNode) {
      this._menuEl.parentNode.removeChild(this._menuEl);
    }
    this._menuEl = null;
    if (this._menuKeyHandler) {
      document.removeEventListener("keydown", this._menuKeyHandler, true);
      this._menuKeyHandler = null;
    }
    if (this._menuAwayHandler) {
      document.removeEventListener("mousedown", this._menuAwayHandler, true);
      this._menuAwayHandler = null;
    }
    if (this._menuViewportHandler) {
      if (typeof window !== "undefined" && typeof window.removeEventListener === "function") {
        window.removeEventListener("scroll", this._menuViewportHandler, true);
        window.removeEventListener("resize", this._menuViewportHandler);
      }
      this._menuViewportHandler = null;
    }
    if (this._menuAnchor) this._menuAnchor.setAttribute("aria-expanded", "false");
    this._menuAnchor = null;
    const prev = this._menuPrevFocus;
    this._menuPrevFocus = null;
    if (restoreFocus && prev && typeof prev.focus === "function" && prev.isConnected !== false) {
      prev.focus();
    }
  }

  _runMenuAction(id) {
    if (id === "upload") this.openFileDialog();
    else if (id === "browse") {
      if (!this.openBrowser() && this._bar) this.openFileDialog();
    } else if (id === "remove") this._removeAndFocusEmpty();
    else if (id === "download") this._downloadImage();
    else if (id === "copy_url") this._copyImageUrl();
  }

  // The image's own address, absolute (Copy URL hands it to another app).
  _imageUrl() {
    const url = this._meta.url || (this._isReferenceMode() ? "" : bpParseMediaValue(this._value).url);
    if (!url) return "";
    try {
      return new URL(url, document.baseURI).href;
    } catch (_e) {
      return url;
    }
  }

  // Download. A browser honours `download` only on the page's own origin; on
  // another (a media CDN, an S3 public base, an imported image) a plain
  // <a download> click NAVIGATES this tab to the image and the editor is
  // gone. So another origin's image is fetched and saved from a blob; if CORS
  // refuses, it opens in a NEW tab. Never in this one.
  async _downloadImage() {
    const href = this._imageUrl();
    if (!href) return;
    let sameOrigin = false;
    try {
      sameOrigin = new URL(href).origin === new URL(document.baseURI).origin;
    } catch (_e) {
      sameOrigin = false;
    }
    if (sameOrigin) return bpMediaPickerClickLink(href, { download: "" });
    let name = "image";
    try {
      name = decodeURIComponent(new URL(href).pathname.split("/").pop() || "") || "image";
    } catch (_e) {
      /* keep "image" */
    }
    try {
      const r = await fetch(href, { mode: "cors", credentials: "omit" });
      if (!r.ok) throw new Error("download " + r.status);
      const blob = await r.blob();
      const objUrl = URL.createObjectURL(blob);
      bpMediaPickerClickLink(objUrl, { download: name });
      setTimeout(() => URL.revokeObjectURL(objUrl), 0);
    } catch (_e) {
      bpMediaPickerClickLink(href, { target: "_blank" });
    }
  }

  _copyImageUrl() {
    const href = this._imageUrl();
    const clip = typeof navigator !== "undefined" && navigator.clipboard;
    if (href && clip && typeof clip.writeText === "function") clip.writeText(href).catch(() => {});
  }

  // Keyboard continuity after the destructive action: the field just went
  // empty — land focus on the empty-state card (the next affordance).
  _removeAndFocusEmpty() {
    this._clearValue();
    const card = this._previewEl && this._previewEl.querySelector(".bp-mp-empty, .bp-mp-bar");
    if (card && typeof card.focus === "function") card.focus();
  }

  _setClearVisible(visible) {
    // style.display, not [hidden] — see the header comment.
    if (this._clearBtn) this._clearBtn.style.display = visible ? "" : "none";
  }

  _setError(msg) {
    const gone = this._isGone();
    if (msg && gone) bpMediaPickerTell(msg);
    if (this._inForm) this._lastError = msg && !gone ? this._noted(this._hiddenInput(), BP_MP_TELL_MS, () => bpMediaPickerTell(msg)) : null;
    if (!this._errorEl) return;
    this._errorEl.textContent = msg || "";
    this._errorEl.style.display = msg ? "" : "none";
  }

  _setBusy(busy) {
    this._busy = busy;
    this.classList.toggle("bp-mp-busy", busy);
    this.setAttribute("aria-busy", busy ? "true" : "false");
    if (this._fileInput) this._fileInput.disabled = busy;
    if (this._browseBtn) this._browseBtn.disabled = busy;
    if (this._clearBtn) this._clearBtn.disabled = busy;
    const upload = this.querySelector(".bp-mp-upload");
    if (upload) upload.setAttribute("aria-disabled", busy ? "true" : "false");
    this._renderPreview();
  }

  _renderPreview() {
    if (!this._previewEl) return;
    // chrome="bar": the menu's "…" is about to be redrawn, so close the menu,
    // and if focus was in it, put it on the new "…" rather than let it drop
    // to <body>. (The old Studio's menu has no anchor and stays as it was.)
    const open = this._bar && this._menuEl;
    const hadFocus = open ? this._menuHasFocus() : false;
    if (open) this._closeContextMenu();
    this._renderPreviewBody();
    if (hadFocus) this._focusAfterMenu();
  }

  _renderPreviewBody() {
    if (this._bar) {
      this.removeAttribute("data-bar-empty");
      this.removeAttribute("data-bar-filled");
    }
    // In reference mode the value is an asset ID, never a URL: falling back to
    // parsing it painted <img src="a97bf457-…">, whose late error event then
    // replaced the resolved preview with "Image unavailable".
    let url =
      this._meta.url || (this._isReferenceMode() ? "" : bpParseMediaValue(this._value).url);
    if (this._isReferenceMode() && !url && this._meta.assetId) {
      this._previewEl.innerHTML =
        '<div class="bp-mp-empty" role="button" tabindex="0">' + this._attr(this._t("asset", "Asset")) + " " +
        this._meta.assetId.replace(/</g, "") +
        "</div>";
      this._setClearVisible(true);
      return;
    }
    if (url) {
      const safeUrl = url.replace(/"/g, "&quot;");
      const hotspot = this._wantsHotspot();
      // chrome="bar" names the preview as TanStack does; the alt the author
      // types is the image's, for readers, not this editor's preview.
      const safeAlt = this._bar
        ? this._attr(this._t("preview_alt", "Preview of uploaded image"))
        : (this._meta.alt || "").replace(/"/g, "&quot;");
      const inner =
        (hotspot ? '<div class="bp-mp-hotspot" title="' + this._attr(this._t("focal", "Click the image to set its focal point")) + '">' : "") +
        '<img class="bp-mp-preview-img" src="' + safeUrl + '" alt="' + safeAlt + '" />' +
        (hotspot ? '<span class="bp-mp-focal" aria-hidden="true" hidden></span></div>' : "");
      // chrome="bar", set: TanStack's frame (.image-preview), focusable so a
      // paste replaces the image, its "…" menu in the top right.
      this._previewEl.innerHTML = this._bar
        ? '<div class="bp-mp-frame" role="group" tabindex="0" aria-label="' +
          this._attr(this._t("replace_label", "Drop or paste an image to replace it")) + '">' + inner +
          '<div class="bp-mp-frame-actions">' +
          // `hotspot`: TanStack's "Edit hotspot and crop" button (its dialog: bp-desk-image.js).
          (this.hasAttribute("hotspot")
            ? '<button type="button" class="bp-mp-crop" aria-label="' + this._attr(this._t("crop_open", "Open image edit dialog")) +
              '" title="' + this._attr(this._t("crop_title", "Edit hotspot and crop")) + '">' + BP_MP_ICONS.crop + "</button>"
            : "") +
          '<button type="button" class="bp-mp-options" aria-haspopup="menu" aria-expanded="false" aria-label="' +
          this._attr(this._t("options_menu", "Open image options menu")) + '">' + BP_MP_ICONS.ellipsis + "</button></div></div>"
        : inner;
      if (this._bar) this.setAttribute("data-bar-filled", "");
      if (hotspot) this._renderFocalMarker();
      // A dead asset URL must not collapse to an invisible sliver — swap in
      // an explicit broken-state card (Remove stays visible to clear it).
      const img = this._previewEl.querySelector("img");
      img.addEventListener("error", () => {
        // A stale image's error must not overwrite a newer preview.
        if (!img.isConnected) return;
        // The broken card needs the actions row back (Remove lives there).
        if (this._bar) this.removeAttribute("data-bar-filled");
        this._previewEl.innerHTML =
          '<div class="bp-mp-empty bp-mp-broken" role="button" tabindex="0" aria-label="' +
          this._attr(this._t("replace", "Replace image")) +
          '"' + this._labelAttrs() + ">" +
          this._attr(this._t("broken", "Image unavailable — drop a file, or click to replace")) +
          "</div>";
      });
      this._setClearVisible(true);
    } else if (this._bar) {
      this._renderBar();
    } else {
      const label = this._busy ? this._t("uploading", "Uploading…") : this._t("empty", "No image selected — drop a file, or click to upload");
      this._previewEl.innerHTML =
        '<div class="bp-mp-empty" role="button" tabindex="0" aria-label="' + this._attr(this._t("add", "Add image")) + '"' +
        this._labelAttrs() + ">" +
        this._attr(label) +
        "</div>";
      this._setClearVisible(false);
    }
  }

  // chrome="bar", empty: TanStack's box (ImageInput.tsx). The box is
  // focusable so a paste has somewhere to land; its buttons are the actions.
  _renderBar() {
    const busy = this._busy;
    const off = busy ? " disabled" : "";
    const hint = busy ? this._t("uploading", "Uploading…") : this._t("drag_paste", "Drag or paste image here");
    this._previewEl.innerHTML =
      '<div class="bp-mp-bar" role="group" tabindex="0" aria-label="' +
      this._attr(this._t("bar_label", "Drop, paste or upload an image")) + '">' +
      '<span class="bp-mp-bar-hint">' + BP_MP_ICONS.image + "<span>" + this._attr(hint) + "</span></span>" +
      '<span class="bp-mp-bar-actions">' +
      '<button type="button" class="bp-mp-bar-upload"' + off + ">" + BP_MP_ICONS.upload +
      "<span>" + this._attr(this._t("upload_button", "Upload")) + "</span></button>" +
      '<button type="button" class="bp-mp-bar-select"' + off + ">" + BP_MP_ICONS.search +
      "<span>" + this._attr(this._t("select", "Select")) + "</span></button>" +
      "</span></div>";
    this.setAttribute("data-bar-empty", "");
    this._setClearVisible(false);
  }

  // Position the focal marker at the stored focal point (percent of the box),
  // or hide it when none is set. The marker is a layered dot over the preview.
  _renderFocalMarker() {
    if (!this._previewEl) return;
    const dot = this._previewEl.querySelector(".bp-mp-focal");
    if (!dot) return;
    const fx = bpFocalCoord(this._meta.focalX);
    const fy = bpFocalCoord(this._meta.focalY);
    if (fx == null || fy == null) {
      dot.hidden = true;
      return;
    }
    dot.hidden = false;
    dot.style.left = (fx * 100).toFixed(2) + "%";
    dot.style.top = (fy * 100).toFixed(2) + "%";
  }

  _select(file) {
    // A NEW image resets the focal point (it belongs to the pixels); the alt
    // text the author typed survives a swap, else the library's own alt seeds it.
    // An alt text the picker cannot show (one per language) stays as it is.
    const was = this._meta;
    const keptSource = bpWithoutPicture(this._meta.source);
    const hiddenAlt = keptSource && keptSource.alt != null && typeof keptSource.alt !== "string";
    const keptAlt = this._meta.alt && this._meta.alt !== "" ? this._meta.alt : (!hiddenAlt && file.alt) || "";
    const blobId = bpCanonicalAssetId(file.assetId || "");
    // The reference shape points at the asset DOCUMENT (`asset-<blob id>`,
    // docs/contracts/schema-v2.md); the save path turns it into the Sanity
    // image id when the media file has one (Barkpark.Media.ImageMetadata).
    const keptParts = this._meta.parts || {};
    const refShape = this._isAssetRefShape() && blobId;
    // The desk's preview of a new upload: the dataset's own Sanity-shaped
    // image route (the id the save writes), not the media file's path.
    const ext = bpSanityExt(file.mime || file.mimeType);
    const w = bpDimension(file.width);
    const h = bpDimension(file.height);
    const scoped = this._bar && refShape && /^[0-9a-f]{40}$/.test(file.sha1 || "") && ext && w && h
      ? bpSanityImageUrl("image-" + file.sha1 + "-" + w + "x" + h + "-" + ext, this._scopePrefix(), this._dataset(), 800)
      : null;
    this._meta = {
      assetRef: refShape ? "asset-" + blobId : "",
      source: keptSource,
      parts: keptParts,
      hotspot: null,
      crop: null,
      url: scoped || file.url || "",
      assetId: bpCanonicalAssetId(file.assetId || ""),
      alt: keptAlt,
      focalX: null,
      focalY: null,
      width: bpDimension(file.width),
      height: bpDimension(file.height),
      // A new image has no placeholder yet — the save path derives it from
      // the asset (a stale lqip of the OLD pixels would be worse than none).
      lqip: null,
      mime: file.mime || file.mimeType || ""
    };
    this._commitValue();
    this._setError("");
    this._renderPreview();
    if (this._altInput) this._altInput.value = this._meta.alt || "";
    const tell = () => this._tellNotAdded(file.name || file.alt);
    if (this._isGone()) {
      if (this._putIn({ doc: this._from && this._from.doc, over: [was], tell: tell, late: true })) return;
      tell();
      return this._tellPartsLeft();
    }
    if (this._inForm) this._notePick(was, tell);
    this._emit();
    if (this._meta.assetId && (this._meta.width == null || this._meta.height == null)) {
      this._resolveDimensions(this._meta.assetId);
    }
  }

  // Width / height from the asset document's fileInfo when the pick source
  // (library hit, upload receipt) did not carry them. Re-commits and re-emits
  // so the hidden input — and the draft — hold the dimensions. Silent on any
  // failure: the server back-fills on save anyway (ImageMetadata).
  async _resolveDimensions(assetId) {
    const docId = assetId.startsWith("asset-") ? assetId : "asset-" + assetId;
    const headers = { Accept: "application/json" };
    const tok = this._token();
    if (tok) headers["Authorization"] = "Bearer " + tok;
    else headers["x-requested-with"] = "bp-media-picker";
    try {
      const url =
        this._scopePrefix() +
        "/v1/data/doc/" +
        encodeURIComponent(this._dataset()) +
        "/mediaAsset/" +
        encodeURIComponent(docId) +
        "?perspective=drafts"; // uploaded assets are drafts — see _resolveReferencePreview
      const r = await fetch(url, { credentials: "same-origin", headers: headers });
      if (!r.ok) return;
      const body = await r.json();
      const doc = (body && body.result) || body || {};
      const fi = doc.fileInfo || (doc.content && doc.content.fileInfo) || {};
      // The pick may have moved on while we waited — only decorate the same asset.
      if (this._meta.assetId !== assetId) return;
      const w = bpDimension(fi.width);
      const h = bpDimension(fi.height);
      if (w == null || h == null) return;
      this._meta.width = w;
      this._meta.height = h;
      this._commitValue();
      this._emit();
    } catch (_e) {
      /* dimensions optional here; the save path back-fills */
    }
  }

  _selectAsset(detail) {
    if (!detail) return;
    const fi = (detail.asset && detail.asset.fileInfo) || {};
    this._select({
      url: detail.url,
      assetId: bpCanonicalAssetId(detail.id),
      mime: detail.mime,
      alt: detail.title || "",
      width: fi.width,
      height: fi.height
    });
  }

  // The one door a chosen or dropped file goes through (task-88472d6e78f2a3cb).
  // The dialog's accept="image/*" is only a hint — "All files" hands over
  // anything — and the Upload path stored a .txt as the image, which then
  // rendered "Image unavailable" with no word about why; a drop was refused
  // in silence. A file with no type keeps the benefit of the doubt (the
  // server probes it), exactly as the drop path always did.
  _takeFile(file) {
    if (file.type && file.type.indexOf("image/") !== 0) {
      this._setError(
        (file.name || "That file") + " is " + file.type + " — choose an image file (JPEG, PNG, GIF, WebP or SVG)."
      );
      return false;
    }
    this._upload(file);
    return true;
  }

  async _upload(file) {
    if (this._busy) return;
    this._noteFrom();
    const fd = new FormData();
    fd.append("file", file);
    fd.append("dataset", this._dataset());
    const headers = { Accept: "application/json" };
    const tok = this._token();
    if (tok) headers["Authorization"] = "Bearer " + tok;
    // ACCOUNT-SESSION FALLBACK (gfr-w1-account-session-bearer-gap): with no
    // bearer we take RequireBearerOrSessionToken's cookie branch, which
    // requires this header. Sent ONLY when the token is genuinely empty.
    else headers["x-requested-with"] = "bp-media-picker";
    this._setError("");
    this._setBusy(true);
    try {
      // Scoped surface uploads through the scoped v1 mirror (the flat
      // /media/upload has no scoped twin); flat keeps the legacy path.
      const uploadUrl = this._scopePrefix()
        ? this._scopePrefix() + "/v1/media/" + encodeURIComponent(this._dataset()) + "/upload"
        : "/media/upload";
      const r = await fetch(uploadUrl, {
        method: "POST",
        headers: headers,
        body: fd,
        credentials: "same-origin"
      });
      if (!r.ok) {
        this._setError("Upload failed (" + r.status + ") — try again or pick from the library.");
        return;
      }
      const body = await r.json();
      // The scoped v1 mirror wraps the asset in {"result": …}; the flat
      // /media/upload returns it bare. Same field names either way.
      const data = body.result || body;
      const fi = (data.asset && data.asset.fileInfo) || data.fileInfo || {};
      this._select({
        url: data.url,
        mime: data.mimeType,
        // The upload receipt names the asset DOCUMENT; store the canonical blob id.
        assetId: bpCanonicalAssetId(data.assetDocId || ""),
        alt: "",
        name: file.name,
        sha1: data.sha1,
        width: fi.width || data.width,
        height: fi.height || data.height
      });
    } catch (_e) {
      this._setError("Upload failed — check your connection and try again.");
    } finally {
      this._setBusy(false);
    }
  }
}

customElements.define("bp-media-picker", BpMediaPicker);

// Test hook (cloud-SPA __bpTestHook pattern): expose the PURE variant/menu model
// so __picker_chrome.test.mjs can assert it without a browser. No behavior in
// prod — a plain data hook off the same pure functions the WC uses.
if (typeof window !== "undefined") {
  window.__bpMediaPickerTestHook = {
    menuItems: bpMediaPickerMenuItems,
    strings: bpMediaPickerStrings,
    showsActions: bpMediaPickerShowsActions,
    parseValue: bpParseMediaValue,
    serializeValue: bpSerializeMediaValue,
    serializeAssetRefValue: bpSerializeAssetRefValue,
    sanityImageUrl: bpSanityImageUrl,
    focalFromClick: bpMediaFocalFromClick
  };
}
