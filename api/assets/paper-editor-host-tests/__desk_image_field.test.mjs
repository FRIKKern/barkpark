// __desk_image_field.test.mjs: the desk's image field in the browser
// (bp-media-picker.js chrome="bar", bp-desk-image.js), as the TanStack
// Studio's ImageInput (J12).
//
// THE STORED SHAPE. Sanity's hotspot {_type: "sanity.imageHotspot", x, y,
// width, height} and crop {_type: "sanity.imageCrop", top, bottom, left,
// right} sit on the image object, in the reference shape and in the legacy
// one; keys the picker does not edit stay; a new image drops both. The
// image's own fields (alt) are written by `setPart`.
//
// THE FIELD. A set image shows "Open image edit dialog" beside its "…" when
// the schema asks for `hotspot`. A move in the page that connects the picker
// again keeps the image picked since (it used to go back to the empty value
// it was drawn with). A library pick previews through the dataset's own
// image route, as an upload does. A read-only picker (`readonly`, or in a
// disabled fieldset, as the revision and published views draw their forms)
// has its button disabled, opens no dialog and writes nothing.
//
// THE DIALOG. "Edit hotspot and crop": the hotspot and the crop are sliders;
// arrows move them by 0.5% of the image, Shift+arrows by 2.5%, and a key
// press or a release is written only when it moved something. Escape or a
// press on the backdrop closes it and the focus goes back to its button. It
// closes, writing nothing, once its picker is gone or read-only.
// An input marked `data-desk-image-part` writes its picker's field.
//
// Runs the TRACKED static assets under jsdom.
//
// Run: node ../paper-editor-host-tests/__desk_image_field.test.mjs
import assert from "node:assert/strict";
import { JSDOM } from "./jsdom.mjs";

const dom = new JSDOM("<!doctype html><html><head></head><body></body></html>", {
  pretendToBeVisual: true,
  url: "http://localhost/w/acme/p/web/d/production/studio/_desk/post;post-05",
});
const { window } = dom;
for (const name of ["customElements", "CustomEvent", "document", "Element", "Event", "HTMLElement", "KeyboardEvent", "MouseEvent", "MutationObserver", "Node", "Image"]) {
  globalThis[name] = window[name];
}
globalThis.window = window;
globalThis.fetch = async () => ({ ok: false, json: async () => ({}) });

await import("../../priv/static/assets/bp-media-picker.js");
await import("../../priv/static/assets/bp-desk-image.js");
await import("../../priv/static/assets/bp-asset-browser.js");
const hook = window.__bpMediaPickerTestHook;
const desk = window.BarkparkDeskImage;
assert.ok(hook && desk, "both scripts define their globals");

// ── The stored shape ────────────────────────────────────────────────────────
const REF = "image-a88ad4d7210c7ff5716cd5e9fc4ec61f2f3bb1e3-640x400-png";
const stored = {
  _type: "image",
  asset: { _type: "reference", _ref: REF },
  alt: "A sun",
  caption: "kept",
  hotspot: { _type: "sanity.imageHotspot", x: 0.5, y: 0.5, width: 1, height: 1 },
  crop: { _type: "sanity.imageCrop", top: 0, bottom: 0, left: 0, right: 0 },
};
const parsed = hook.parseValue(JSON.stringify(stored));
assert.equal(parsed.hotspot, undefined, "the reference shape's hotspot stays on the stored object (a focal click moves its centre)");
assert.deepEqual(parsed.crop, stored.crop, "its crop is read");
assert.equal(hook.parseValue(JSON.stringify({ assetId: "a" })).crop, undefined, "a value without them reads as it always did");

const hotspot = { x: 0.4, y: 0.45, width: 0.3, height: 0.35 };
const crop = { top: 0.1, bottom: 0, left: 0.02, right: 0.18 };
const out = JSON.parse(hook.serializeAssetRefValue({ assetRef: REF, source: stored, alt: "A sun", focalX: 0.4, focalY: 0.45, hotspot, crop }));
assert.deepEqual(out.hotspot, { _type: "sanity.imageHotspot", ...hotspot }, "the hotspot is written as Sanity stores it, its _type kept");
assert.deepEqual(out.crop, { _type: "sanity.imageCrop", ...crop }, "and the crop");
// An image with no hotspot or crop yet: the first ones carry their _type too.
const bare = { _type: "image", asset: { _type: "reference", _ref: REF } };
const first = JSON.parse(hook.serializeAssetRefValue({ assetRef: REF, source: bare, focalX: 0.4, focalY: 0.45, hotspot, crop }));
assert.deepEqual(first.hotspot, { _type: "sanity.imageHotspot", ...hotspot }, "a first hotspot is stored with Sanity's _type");
assert.deepEqual(first.crop, { _type: "sanity.imageCrop", ...crop }, "a first crop is stored with Sanity's _type");
assert.equal(out.caption, "kept", "a key the picker does not edit stays");
assert.equal(out.alt, "A sun");

// A stored hotspot or crop with a wrong or null `_type`: an edit writes Sanity's.
const malformed = { ...stored, hotspot: { ...stored.hotspot, _type: null }, crop: { ...stored.crop, _type: "image" } };
const fixed = JSON.parse(hook.serializeAssetRefValue({ assetRef: REF, source: malformed, focalX: 0.4, focalY: 0.45, hotspot, crop }));
assert.deepEqual(fixed.hotspot, { _type: "sanity.imageHotspot", ...hotspot }, "a null stored hotspot _type is normalized on edit");
assert.deepEqual(fixed.crop, { _type: "sanity.imageCrop", ...crop }, "a wrong stored crop _type is normalized on edit");

const swapped = JSON.parse(hook.serializeAssetRefValue({ assetRef: "asset-new", source: stored, alt: "A sun", hotspot, crop }));
assert.equal(swapped.hotspot, undefined, "a new image drops the old hotspot");
assert.equal(swapped.crop, undefined, "and the old crop");
assert.equal(swapped.alt, "A sun", "its alt text stays");

const legacy = JSON.parse(hook.serializeValue("/media/a.png", "a", { alt: "x", hotspot, crop }));
assert.deepEqual([legacy.url, legacy.assetId, legacy.alt], ["/media/a.png", "a", "x"], "the legacy shape stays legacy");
assert.deepEqual([legacy.hotspot, legacy.crop], [{ _type: "sanity.imageHotspot", ...hotspot }, { _type: "sanity.imageCrop", ...crop }], "with the hotspot and crop on it, as Sanity stores them");
assert.equal(hook.serializeValue("/media/a.png", "", {}), "/media/a.png", "a bare URL still round-trips as a bare URL");
assert.equal(hook.parseValue(JSON.stringify({ assetId: "a", hotspot: { x: "no" } })).hotspot, undefined, "a malformed hotspot reads as unset");

// ── The field ───────────────────────────────────────────────────────────────
const fieldset = document.createElement("fieldset");
fieldset.className = "field";
fieldset.innerHTML = "<legend>Main image</legend>";
document.body.appendChild(fieldset);
const picker = document.createElement("bp-media-picker");
picker.id = "mainImage";
picker.setAttribute("chrome", "bar");
picker.setAttribute("hotspot", "");
picker.setAttribute("value-shape", "asset-ref");
picker.setAttribute("value", JSON.stringify({ _type: "image", asset: { _type: "reference", _ref: REF } }));
fieldset.appendChild(picker);
const changes = [];
picker.addEventListener("bp-change", (e) => changes.push(JSON.parse(e.detail.value)));
const last = () => changes[changes.length - 1];

const img = picker.querySelector("img.bp-mp-preview-img");
assert.equal(img && img.getAttribute("alt"), "Preview of uploaded image", "the set image is named as TanStack's");
assert.match(img.getAttribute("src"), /^\/images\/barkpark\/production\/a88ad4d7210c7ff5716cd5e9fc4ec61f2f3bb1e3-640x400\.png\?w=800/, "its preview is the dataset's own image route");
const opener = picker.querySelector('button[aria-label="Open image edit dialog"]');
assert.ok(opener, "a set image with `hotspot` offers the dialog");
assert.equal(opener.getAttribute("title"), "Edit hotspot and crop");

picker.setPart("alt", "A sun over a field");
assert.equal(last().alt, "A sun over a field", "the image's alt is written on the image object");
picker.setPart("caption", "Morning");
assert.equal(last().caption, "Morning", "and any other field of the image");

const part = document.createElement("input");
part.setAttribute("data-desk-image-part", "alt");
part.setAttribute("data-desk-image-for", "mainImage");
document.body.appendChild(part);
part.value = "Typed";
part.dispatchEvent(new window.Event("input", { bubbles: true }));
assert.equal(last().alt, "Typed", "an input marked as the image's field writes it through its picker");

// A patch moves the field: it is connected again and keeps what was written.
fieldset.removeChild(picker);
fieldset.appendChild(picker);
assert.equal(JSON.parse(picker.value).alt, "Typed", "a reconnect keeps the value written since");
assert.ok(picker.querySelector("img.bp-mp-preview-img"), "and still shows the image");

// ── The dialog ──────────────────────────────────────────────────────────────
const btn = picker.querySelector(".bp-mp-crop");
btn.focus();
btn.click();
const dialog = document.querySelector('[role="dialog"]');
assert.ok(dialog, "the button opens the dialog");
assert.equal(document.getElementById(dialog.getAttribute("aria-labelledby")).textContent, "Edit hotspot and crop", "named by its title");
const spot = dialog.querySelector('[data-handle="hotspot"][tabindex="0"]');
const rect = dialog.querySelector('[data-handle="crop"][tabindex="0"]');
assert.ok(spot && rect, "the hotspot and the crop are focusable");
assert.ok(spot.compareDocumentPosition(rect) & window.Node.DOCUMENT_POSITION_FOLLOWING, "the hotspot comes before the crop in Tab order");
assert.ok(dialog.querySelector('[data-handle="hotspotHandle"]') && dialog.querySelector('[data-handle="crop-right"]'), "with the hotspot's handle and the crop's sides");

const key = (el, k, shift = false) => el.dispatchEvent(new window.KeyboardEvent("keydown", { key: k, shiftKey: shift, bubbles: true }));
// The image has no hotspot or crop: the hotspot is the whole image and the
// crop is none. An arrow that cannot move either, or a press released where
// it began, writes nothing.
const unmoved = changes.length;
key(spot, "ArrowLeft");
key(spot, "ArrowUp", true);
key(rect, "ArrowRight");
spot.dispatchEvent(new window.MouseEvent("pointerdown", { button: 0, bubbles: true, cancelable: true }));
window.dispatchEvent(new window.MouseEvent("pointerup", { bubbles: true }));
assert.equal(changes.length, unmoved, "an arrow or a press that moves nothing writes nothing");
assert.equal(JSON.parse(picker.value).hotspot, undefined, "so the image keeps no hotspot");
// The default hotspot covers the whole image: shrink it first, as the mouse does.
const small = { x: 0.43, y: 0.56, width: 0.36, height: 0.37 };
picker.setHotspotCrop(small, { top: 0, bottom: 0, left: 0, right: 0.18 });
desk.close();
btn.click();
const spot2 = document.querySelector('[data-handle="hotspot"]');
for (let i = 0; i < 5; i++) key(spot2, "ArrowLeft");
for (let i = 0; i < 3; i++) key(spot2, "ArrowUp", true);
const rect2 = document.querySelector('[data-handle="crop"]');
for (let i = 0; i < 4; i++) key(rect2, "ArrowRight");
const keyed = last();
assert.ok(Math.abs(keyed.hotspot.x - (small.x - 0.025)) < 1e-6, `left ×5 moves 2.5% (${keyed.hotspot.x})`);
assert.ok(Math.abs(keyed.hotspot.y - (small.y - 0.075)) < 1e-6, `Shift+up ×3 moves 7.5% (${keyed.hotspot.y})`);
assert.ok(Math.abs(keyed.crop.left - 0.02) < 1e-6 && Math.abs(keyed.crop.right - 0.16) < 1e-6, "right ×4 moves the crop 2%");
assert.equal(keyed.hotspot.width, small.width, "the keys move, never resize");
assert.equal(keyed.hotspot._type, "sanity.imageHotspot", "the dialog's hotspot is stored with Sanity's _type");
assert.equal(keyed.crop._type, "sanity.imageCrop", "and its crop");

document.dispatchEvent(new window.KeyboardEvent("keydown", { key: "Escape", bubbles: true }));
assert.equal(document.querySelector('[role="dialog"]'), null, "Escape closes it");
assert.equal(document.activeElement, picker.querySelector(".bp-mp-crop"), "and the focus is back on its button, not <body>");

// A press on the backdrop closes it too, and the focus is back on its button:
// the press's default action (focus to <body>) is prevented.
btn.click();
const layer = document.querySelector(".dk-crop-layer");
const press = new window.MouseEvent("mousedown", { bubbles: true, cancelable: true });
layer.dispatchEvent(press);
assert.equal(document.querySelector('[role="dialog"]'), null, "a press on the backdrop closes it");
assert.equal(press.defaultPrevented, true, "and its default action, which would focus <body>, is prevented");
assert.equal(document.activeElement, picker.querySelector(".bp-mp-crop"), "the focus is back on its button");

// A press inside the dialog does not close it.
btn.click();
document.querySelector(".dk-crop-dialog").dispatchEvent(new window.MouseEvent("mousedown", { bubbles: true, cancelable: true }));
assert.ok(document.querySelector('[role="dialog"]'), "a press inside the dialog keeps it open");
desk.close();

// The revision view locks or replaces the form under an open dialog: the
// dialog closes AT ONCE, before any key or release, so nothing stale is left
// on the page and Tab is no longer held in it; the button follows the lock.
const tick = () => new Promise((r) => setTimeout(r, 0));
const cropBtn = () => picker.querySelector(".bp-mp-crop");
// Tab from outside the dialog: an open one pulls the focus back in.
const tabTrapped = () => {
  if (document.activeElement && document.activeElement.blur) document.activeElement.blur();
  const tab = new window.KeyboardEvent("keydown", { key: "Tab", bubbles: true, cancelable: true });
  document.body.dispatchEvent(tab);
  return tab.defaultPrevented;
};
btn.click();
assert.equal(tabTrapped(), true, "an open dialog holds Tab");
const moving = document.querySelector('[data-handle="hotspot"]');
const held = changes.length;
fieldset.disabled = true;
await tick();
assert.equal(document.querySelector('[role="dialog"]'), null, "a disabled fieldset closes the dialog at once");
assert.equal(tabTrapped(), false, "and Tab is free again");
assert.ok(cropBtn().disabled, "the button is disabled without a render");
assert.equal(cropBtn().getAttribute("aria-disabled"), "true", "and says so");
key(moving, "ArrowLeft");
assert.equal(changes.length, held, "a key pressed on the gone dialog writes nothing");
fieldset.disabled = false;
await tick();
assert.equal(cropBtn().disabled, false, "the fieldset enabled again: the button is enabled");
assert.equal(cropBtn().hasAttribute("aria-disabled"), false, "and no longer says it is disabled");

btn.click();
assert.ok(document.querySelector('[role="dialog"]'), "the dialog opens again");
picker.setAttribute("readonly", "");
assert.equal(document.querySelector('[role="dialog"]'), null, "`readonly` closes the dialog at once");
assert.equal(tabTrapped(), false, "and Tab is free again");
assert.ok(cropBtn().disabled && cropBtn().getAttribute("aria-disabled") === "true", "the button is disabled without a render");
picker.removeAttribute("readonly");
assert.ok(!cropBtn().disabled && !cropBtn().hasAttribute("aria-disabled"), "`readonly` taken away: the button is enabled");

btn.click();
assert.ok(document.querySelector('[role="dialog"]') && document.querySelector(".dk-crop-layer"), "the dialog is open before its picker leaves");
assert.equal(tabTrapped(), true, "and holds Tab");
fieldset.removeChild(picker);
assert.equal(document.querySelector('[role="dialog"]'), null, "a dialog whose picker leaves the page closes at once");
assert.equal(document.querySelector(".dk-crop-layer"), null, "its layer is gone");
assert.equal(tabTrapped(), false, "and Tab is free again");
assert.equal(changes.length, held, "nothing is written");
fieldset.appendChild(picker);
// Reconnected, the picker watches its fieldset again.
fieldset.disabled = true;
await tick();
assert.ok(cropBtn().disabled, "a reconnected picker follows its fieldset");
fieldset.disabled = false;
await tick();

// A drag under way when the picker leaves: the dialog closes, and the release
// that comes after the picker is back and writable writes nothing.
{
  btn.click();
  const d = document.querySelector('[role="dialog"]');
  assert.ok(d, "the dialog is open for the drag");
  d.querySelector('svg[style*="touch-action"]').getBoundingClientRect = () => ({ left: 0, top: 0, width: 100, height: 100, right: 100, bottom: 100 });
  const before = changes.length;
  const ptr = (type, x, y, target = window) =>
    target.dispatchEvent(new window.MouseEvent(type, { button: 0, clientX: x, clientY: y, bubbles: true, cancelable: true }));
  ptr("pointerdown", 50, 50, d.querySelector('[data-handle="hotspot"]'));
  ptr("pointermove", 40, 40);
  assert.ok(d.querySelector("[data-dragging]"), "the hotspot is being dragged");
  fieldset.removeChild(picker);
  assert.equal(document.querySelector('[role="dialog"]'), null, "its picker gone, the dialog closes mid-drag");
  fieldset.appendChild(picker);
  assert.ok(picker.isConnected && !cropBtn().disabled, "the picker is back and writable");
  ptr("pointermove", 30, 30);
  ptr("pointerup", 30, 30);
  assert.equal(changes.length, before, "the release after the close writes nothing");
  assert.equal(document.querySelector('[role="dialog"]'), null, "and opens nothing");
  // The same drag in an open dialog does write: the test's drags are real.
  btn.click();
  const d2 = document.querySelector('[role="dialog"]');
  d2.querySelector('svg[style*="touch-action"]').getBoundingClientRect = () => ({ left: 0, top: 0, width: 100, height: 100, right: 100, bottom: 100 });
  ptr("pointerdown", 50, 50, d2.querySelector('[data-handle="hotspot"]'));
  ptr("pointermove", 40, 40);
  ptr("pointerup", 40, 40);
  assert.equal(changes.length, before + 1, "a drag in an open dialog writes once");
  // A cancelled drag restores pre-drag geometry so a later arrow key does not
  // persist the cancelled move.
  const preCancel = changes.at(-1);
  const spot2 = d2.querySelector('[data-handle="hotspot"]');
  ptr("pointerdown", 40, 40, spot2);
  ptr("pointermove", 70, 70);
  // Arrow keys during an active drag are ignored so transient drag geometry cannot be persisted.
  spot2.dispatchEvent(new window.KeyboardEvent("keydown", { key: "ArrowRight", bubbles: true, cancelable: true }));
  assert.equal(changes.length, before + 1, "arrow key during an active drag writes nothing");
  ptr("pointercancel", 70, 70);
  assert.equal(changes.length, before + 1, "pointercancel writes nothing");
  assert.equal(d2.querySelector("[data-dragging]"), null, "and clears dragging state");
  spot2.dispatchEvent(new window.KeyboardEvent("keydown", { key: "ArrowRight", bubbles: true, cancelable: true }));
  assert.equal(changes.length, before + 2, "a following arrow key writes");
  const afterKey = changes.at(-1);
  assert.ok(
    Math.abs(afterKey.hotspot.x - (preCancel.hotspot.x + 0.005)) < 0.001,
    `arrow after cancel moves from pre-drag x (${preCancel.hotspot.x}), got ${afterKey.hotspot.x}`
  );
  assert.ok(
    Math.abs(afterKey.hotspot.y - preCancel.hotspot.y) < 0.001,
    `arrow after cancel keeps pre-drag y (${preCancel.hotspot.y}), got ${afterKey.hotspot.y}`
  );
  desk.close();
}

// A field stored with a wrong or null `_type` on its hotspot and crop: the
// dialog's edit writes Sanity's.
{
  const p = document.createElement("bp-media-picker");
  p.setAttribute("chrome", "bar");
  p.setAttribute("hotspot", "");
  p.setAttribute("value-shape", "asset-ref");
  p.setAttribute("value", JSON.stringify({ ...stored, hotspot: { ...stored.hotspot, _type: null }, crop: { ...stored.crop, _type: "sanity.imageHotspot" } }));
  document.body.appendChild(p);
  const writes = [];
  p.addEventListener("bp-change", (e) => writes.push(JSON.parse(e.detail.value)));
  p.setHotspotCrop(small, { top: 0, bottom: 0, left: 0, right: 0.18 });
  assert.equal(writes.at(-1).hotspot._type, "sanity.imageHotspot", "an edit replaces a null stored hotspot _type");
  assert.equal(writes.at(-1).crop._type, "sanity.imageCrop", "and a wrong stored crop _type");
  p.remove();
}

// ── A read-only field ───────────────────────────────────────────────────────
// A locked field (`readonly`) and a form drawn in a disabled fieldset (the
// revision and published views): the button is disabled, the dialog does not
// open when asked, and nothing is written.
for (const [label, lock] of [
  ["a locked field", (p) => p.setAttribute("readonly", "")],
  ["a disabled fieldset", (_p, holder) => (holder.disabled = true)],
]) {
  const holder = document.createElement("fieldset");
  holder.className = "field";
  const p = document.createElement("bp-media-picker");
  p.id = "lockedImage";
  p.setAttribute("chrome", "bar");
  p.setAttribute("hotspot", "");
  p.setAttribute("value-shape", "asset-ref");
  p.setAttribute("value", JSON.stringify({ _type: "image", asset: { _type: "reference", _ref: REF } }));
  lock(p, holder);
  holder.appendChild(p);
  document.body.appendChild(holder);
  const writes = [];
  p.addEventListener("bp-change", (e) => writes.push(e.detail.value));
  const b = p.querySelector(".bp-mp-crop");
  assert.ok(b && b.disabled, `${label}: the dialog's button is disabled`);
  assert.equal(b.getAttribute("aria-disabled"), "true", `${label}: and says so`);
  desk.open(p, b);
  assert.equal(document.querySelector('[role="dialog"]'), null, `${label}: the dialog does not open when asked anyway`);
  p.setHotspotCrop(small, { top: 0, bottom: 0, left: 0, right: 0.18 });
  p.setPart("alt", "Typed");
  assert.deepEqual(writes, [], `${label}: nothing is written`);
  holder.remove();
}

// ── A library pick ──────────────────────────────────────────────────────────
// A pick from "Select" previews through the dataset's own image route (the
// id the save writes), as an upload does: never the media file's path.
const sha1 = "b99ad4d7210c7ff5716cd5e9fc4ec61f2f3bb1e4";
const browser = document.createElement("bp-asset-browser");
const libraryDetail = (hit) => {
  const asset = browser._hitToDoc(hit);
  return { id: asset._id, url: asset.fileInfo.url, title: asset.title, mime: asset.fileInfo.mimeType, asset };
};
const hit = (fileInfo) => ({
  id: "blob-1",
  assetDocId: "asset-blob-1",
  url: "/w/acme/p/web/media/files/d/blob-1/sun.png",
  mimeType: "image/png",
  sha1,
  asset: { _id: "asset-blob-1", title: "Sun", fileInfo },
});
const pickFrom = async (h, docFileInfo) => {
  const p = document.createElement("bp-media-picker");
  p.setAttribute("chrome", "bar");
  p.setAttribute("value-shape", "asset-ref");
  p.setAttribute("dataset", "staging");
  p.setAttribute("scope-prefix", "/w/acme/p/web");
  document.body.appendChild(p);
  let opened = null;
  window.BpAssetBrowser = { ensure: () => ({ open: (o) => (opened = o) }) };
  const was = globalThis.fetch;
  globalThis.fetch = async () => ({ ok: true, json: async () => ({ result: { _id: "asset-blob-1", fileInfo: docFileInfo || {} } }) });
  p.querySelector(".bp-mp-bar-select").click();
  assert.ok(opened, "Select opens the library");
  opened.onSelect(libraryDetail(h));
  for (let i = 0; i < 5; i++) await new Promise((r) => setTimeout(r, 0));
  globalThis.fetch = was;
  delete window.BpAssetBrowser;
  const src = p.querySelector("img.bp-mp-preview-img").getAttribute("src");
  p.remove();
  return src;
};
const scopedSrc = new RegExp("^/w/acme/p/web/images/barkpark/staging/" + sha1 + "-640x400\\.png\\?w=800");
assert.match(await pickFrom(hit({ url: "/w/acme/p/web/media/files/d/blob-1/sun.png", mimeType: "image/png", width: 640, height: 400 })), scopedSrc, "a library pick previews through the dataset-scoped route");
assert.match(await pickFrom(hit({ url: "/w/acme/p/web/media/files/d/blob-1/sun.png", mimeType: "image/png" }), { width: 640, height: 400 }), scopedSrc, "and so does one whose size the asset document gives later");

// The geometry keeps the hotspot inside the crop.
const g = desk.geometry;
assert.deepEqual(g.fitHotspot({ x: 0.9, y: 0.5, width: 0.4, height: 0.4 }, { top: 0, bottom: 0, left: 0, right: 0.5 }), { x: 0.3, y: 0.5, width: 0.4, height: 0.4 });
assert.deepEqual(g.moveCrop({ top: 0, bottom: 0, left: 0, right: 0.01 }, 0.05, 0), { top: 0, bottom: 0, left: 0.01, right: 0 }, "the crop stays on the image");

console.log("desk image field: ok");
