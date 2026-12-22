// __picker_asset_ref.test.mjs — task-7ea6f41cede5ee97: the media picker reads
// and writes an image in Sanity's shape,
// `{_type, asset: {_ref, _type: "reference"}, hotspot, crop, alt, …}`.
//
// Found by the gyldendal.no twin's Studio parity audit (2026-10-16): every
// imported image field read "No image selected". The twin keeps Sanity's
// values (its decision 0008), and bp-media-picker read only `url` off the
// value, so `{asset: {_ref: "image-<sha1>-2048x1366-jpg"}}` had no preview,
// and a pick wrote `{url, assetId}`, a shape the site's `asset->` reads skip.
//
// Runs the TRACKED static asset api/priv/static/assets/bp-media-picker.js in a
// node:vm (the __picker_reference_preview.test.mjs harness).
//
// Run: node ../paper-editor-host-tests/__picker_asset_ref.test.mjs
import assert from "node:assert/strict";
import fs from "node:fs";
import vm from "node:vm";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const SRC = path.join(__dirname, "../../priv/static/assets/bp-media-picker.js");

let failures = 0;
function check(name, fn) {
  try {
    fn();
    console.log(`PASS  ${name}`);
  } catch (e) {
    failures++;
    console.log(`FAIL  ${name}`);
    console.log(`      ${e.message}`);
  }
}

const requested = [];
class HTMLElementStub {}
const defined = {};
const sandbox = {
  window: {},
  HTMLElement: HTMLElementStub,
  customElements: {
    define(name, cls) {
      defined[name] = cls;
    },
  },
  CustomEvent: class {},
  console,
  async fetch(url) {
    requested.push(url);
    return { ok: false, status: 404, async json() { return {}; } };
  },
};
sandbox.window.HTMLElement = HTMLElementStub;
vm.createContext(sandbox);
vm.runInContext(fs.readFileSync(SRC, "utf8"), sandbox, { filename: "bp-media-picker.js" });

const hook = sandbox.window.__bpMediaPickerTestHook;
const Picker = defined["bp-media-picker"];
const plain = (v) => (v == null ? v : JSON.parse(JSON.stringify(v)));

const REF = "image-2c0e969890ba48060d4d04f63bc620a7b3aee181-2048x1366-jpg";
const STORED = {
  _type: "imageAsset",
  alt: "Lærelyst kan læres",
  caption: "Foto: Gyldendal",
  asset: { _ref: REF, _type: "reference" },
  crop: { _type: "sanity.imageCrop", top: 0, bottom: 0.1, left: 0, right: 0 },
  hotspot: { _type: "sanity.imageHotspot", x: 0.5, y: 0.4, width: 0.6, height: 0.5 },
};

function picker(attrs) {
  const el = Object.create(Picker.prototype);
  el._meta = { url: "", assetId: "", alt: "", focalX: null, focalY: null, width: null, height: null, lqip: null, mime: "", assetRef: "", source: null };
  el._assetRefShape = false;
  el.getAttribute = (k) => (attrs && k in attrs ? attrs[k] : null);
  el.hasAttribute = (k) => !!(attrs && k in attrs);
  el._renderPreview = () => {};
  el._setError = () => {};
  el._emit = () => {};
  return el;
}

assert.ok(hook && hook.serializeAssetRefValue && hook.sanityImageUrl, "test hook exposes the reference-shape helpers");

check("parse reads the ref, alt and hotspot of a Sanity image, and its size from the id", () => {
  const p = plain(hook.parseValue(JSON.stringify(STORED)));
  assert.equal(p.assetRef, REF);
  assert.equal(p.alt, "Lærelyst kan læres");
  assert.equal(p.focalX, 0.5);
  assert.equal(p.focalY, 0.4);
  assert.equal(p.width, 2048);
  assert.equal(p.height, 1366);
  assert.deepEqual(p.source, STORED);
});

check("a Sanity image id maps to Barkpark's Sanity-compatible image URL", () => {
  assert.equal(
    hook.sanityImageUrl(REF, "/w/gyldendal-no/p/default", "production", 800),
    "/w/gyldendal-no/p/default/images/barkpark/production/2c0e969890ba48060d4d04f63bc620a7b3aee181-2048x1366.jpg?w=800&fit=max"
  );
  assert.equal(hook.sanityImageUrl("asset-8aa97e08", "", "production"), null);
});

check("the element shows the image of a stored Sanity value (main drew 'No image selected')", () => {
  const el = picker({ "scope-prefix": "/w/gyldendal-no/p/default", dataset: "production" });
  el._takeAssetRef(hook.parseValue(JSON.stringify(STORED)));
  assert.equal(
    el._meta.url,
    "/w/gyldendal-no/p/default/images/barkpark/production/2c0e969890ba48060d4d04f63bc620a7b3aee181-2048x1366.jpg?w=800&fit=max"
  );
  assert.equal(requested.length, 0, "a Sanity id needs no request");
});

check("an alt edit writes the same object back with the new alt; nothing is added", () => {
  const p = hook.parseValue(JSON.stringify(STORED));
  const out = JSON.parse(hook.serializeAssetRefValue(Object.assign({}, p, { alt: "Ny tekst" })));
  assert.deepEqual(out, Object.assign({}, STORED, { alt: "Ny tekst" }));
});

check("a focal click moves the hotspot centre and keeps its size", () => {
  const p = hook.parseValue(JSON.stringify(STORED));
  const out = JSON.parse(hook.serializeAssetRefValue(Object.assign({}, p, { focalX: 0.25, focalY: 0.75 })));
  assert.deepEqual(out.hotspot, { _type: "sanity.imageHotspot", x: 0.25, y: 0.75, width: 0.6, height: 0.5 });
  assert.deepEqual(out.crop, STORED.crop);
});

check("a new pick points at the asset document and drops the old crop and hotspot", () => {
  const el = picker({ dataset: "production" });
  const p = hook.parseValue(JSON.stringify(STORED));
  el._meta = Object.assign(el._meta, p);
  el._takeAssetRef(p);
  el._select({ url: "/media/files/new.jpg", assetId: "drafts.asset-8aa97e08-6611", width: 1000, height: 667 });
  const out = JSON.parse(el.value);
  assert.deepEqual(out, {
    _type: "imageAsset",
    alt: "Lærelyst kan læres",
    caption: "Foto: Gyldendal",
    asset: { _ref: "asset-8aa97e08-6611", _type: "reference" },
  });
});

check("Remove clears the value, and the next pick still writes the reference shape", () => {
  const el = picker({ dataset: "production" });
  const p = hook.parseValue(JSON.stringify(STORED));
  el._meta = Object.assign(el._meta, p);
  el._takeAssetRef(p);
  el._clearValue();
  assert.equal(el.value, "");
  el._select({ url: "/media/files/new.jpg", assetId: "asset-8aa97e08" });
  assert.deepEqual(JSON.parse(el.value), { _type: "image", asset: { _ref: "asset-8aa97e08", _type: "reference" } });
});

check("an empty field declared value-shape=asset-ref writes the reference shape", () => {
  const el = picker({ "value-shape": "asset-ref" });
  el._takeAssetRef(hook.parseValue(""));
  el._select({ url: "/media/files/new.jpg", assetId: "asset-8aa97e08" });
  assert.deepEqual(JSON.parse(el.value), { _type: "image", asset: { _ref: "asset-8aa97e08", _type: "reference" } });
});

check("an empty field without the declaration keeps writing {url, assetId}", () => {
  const el = picker({});
  el._takeAssetRef(hook.parseValue(""));
  el._select({ url: "/media/files/new.jpg", assetId: "asset-8aa97e08" });
  assert.deepEqual(JSON.parse(el.value), { url: "/media/files/new.jpg", assetId: "8aa97e08" });
});

// ── What else is stored on the image (task-4a756d15b1672d5a) ────────────────
// The picker built `{url, assetId}` anew from the keys it knows, so an alt
// text took the caption, the credit and the type names with it.

const MORE = {
  _key: "i1",
  _type: "image",
  alt: "An alt",
  caption: "A caption",
  credit: "A credit",
  rights: { until: "2030-01-01", by: ["A", "B"] },
  hotspot: { _type: "sanity.imageHotspot", x: 0.5, y: 0.5, width: 0.5, height: 0.25 },
  crop: { _type: "sanity.imageCrop", top: 0.125, bottom: 0.125, left: 0.1, right: 0.1 },
};
const BY_URL = Object.assign({}, MORE, {
  url: "/media/files/old.jpg", assetId: "0b7c2f4e", width: 640, height: 400, lqip: "data:old", focalX: 0.5, focalY: 0.5,
});
const BY_REF = Object.assign({}, MORE, { asset: { _ref: REF, _type: "reference", note: "beside" } });
const NEW = { url: "/media/files/new.jpg", assetId: "drafts.asset-8aa97e08", alt: "Its name", width: 300, height: 200 };

// The element as it is once drawn with a stored value.
function holding(value, attrs) {
  const el = picker(attrs);
  el.value = JSON.stringify(value);
  return el;
}
const without = (o, ...keys) => Object.fromEntries(Object.entries(o).filter(([k]) => !keys.includes(k)));

for (const [shape, stored] of [["{url, assetId}", BY_URL], ["{asset: {_ref}}", BY_REF]]) {
  const centre = stored.url ? { focalX: 0.4, focalY: 0.45 } : {};

  check(`${shape}: a text of the image changes that text alone`, () => {
    const el = holding(stored);
    el.setPart("alt", "Another alt");
    assert.deepEqual(JSON.parse(el.value), Object.assign({}, stored, { alt: "Another alt" }));
    el.setPart("caption", "Another caption");
    assert.deepEqual(JSON.parse(el.value), Object.assign({}, stored, { alt: "Another alt", caption: "Another caption" }));
    el.setPart("alt", "");
    assert.deepEqual(JSON.parse(el.value), without(Object.assign({}, stored, { caption: "Another caption" }), "alt"));
  });

  check(`${shape}: the dialog changes the hotspot and the crop alone, their type names kept`, () => {
    const el = holding(stored);
    const hotspot = { x: 0.4, y: 0.45, width: 0.3, height: 0.35 };
    const crop = { top: 0.1, bottom: 0, left: 0.02, right: 0.18 };
    el.setHotspotCrop(hotspot, crop);
    assert.deepEqual(JSON.parse(el.value), Object.assign({}, stored, centre, {
      hotspot: Object.assign({}, stored.hotspot, hotspot),
      crop: Object.assign({}, stored.crop, crop),
    }));
  });

  check(`${shape}: a new focal point moves the hotspot and keeps the rest`, () => {
    const el = holding(stored);
    el._meta.focalX = 0.4;
    el._meta.focalY = 0.45;
    el._meta.hotspot = null;
    el._commitValue();
    assert.deepEqual(JSON.parse(el.value), Object.assign({}, stored, centre, {
      hotspot: Object.assign({}, stored.hotspot, { x: 0.4, y: 0.45 }),
    }));
  });

  check(`${shape}: another image takes the old picture's keys away and no others`, () => {
    const el = holding(stored);
    el._select(NEW);
    const picture = stored.url
      ? { url: NEW.url, assetId: "8aa97e08", width: 300, height: 200 }
      : { asset: { _ref: "asset-8aa97e08", _type: "reference" } };
    assert.deepEqual(JSON.parse(el.value), Object.assign(without(MORE, "hotspot", "crop"), picture));
  });

  check(`${shape}: Remove takes all of it, and nothing of it comes back`, () => {
    for (const without of [[], ["_key"]]) {
      const el = holding(Object.fromEntries(Object.entries(stored).filter(([k]) => !without.includes(k))));
      el._clearValue();
      assert.equal(el.value, "");
      assert.equal(el.meta.source, null);
      el._select(NEW);
      const picture = stored.url
        ? { url: NEW.url, assetId: "8aa97e08", width: 300, height: 200 }
        : { _type: "image", asset: { _ref: "asset-8aa97e08", _type: "reference" } };
      assert.deepEqual(JSON.parse(el.value), Object.assign({ alt: "Its name" }, picture));
    }
  });
}

check("what the picker cannot show is left as it is stored", () => {
  const odd = { url: "/a.jpg", assetId: "0b7c2f4e", width: "640", alt: { nob: "Bilde", eng: "Image" }, hotspot: { x: 0.2 }, note: null };
  const el = holding(odd);
  el.setPart("caption", "A caption");
  assert.deepEqual(JSON.parse(el.value), Object.assign({}, odd, { caption: "A caption" }));
  el._select(NEW);
  assert.deepEqual(JSON.parse(el.value).alt, odd.alt, "nor does another image's name take its place");
  const bare = { asset: { _ref: REF }, hotspot: { x: 0.2 }, alt: { nob: "Bilde" } };
  const ref = holding(bare);
  ref.setPart("caption", "A caption");
  assert.deepEqual(JSON.parse(ref.value), Object.assign({}, bare, { caption: "A caption" }));
});

check("an image with an address, in a field declared to write references, is not lost to an alt text", () => {
  const el = holding(BY_URL, { "value-shape": "asset-ref" });
  el.setPart("alt", "Another alt");
  assert.deepEqual(JSON.parse(el.value), Object.assign({}, BY_URL, { alt: "Another alt" }));
  el._select(NEW);
  assert.deepEqual(JSON.parse(el.value).asset, { _ref: "asset-8aa97e08", _type: "reference" });
  assert.equal(JSON.parse(el.value).url, undefined, "the old picture's address is gone");
});

// ── No picture: words written before it is chosen ───────────────────────────
// Written as a reference with no ref, the whole object became the empty value.

const WORDS = [
  ["a row with no image yet", { _key: "i1", _type: "image" }],
  ["a caption and a credit alone", { caption: "A caption", credit: "A credit" }],
  ["the same, with a type", { _type: "image", caption: "A caption", rights: { by: ["A"] } }],
  ["a reference with no document", { _type: "image", asset: { _type: "reference" }, caption: "A caption" }],
  ["a reference to nothing", { _type: "image", asset: { _ref: "", _type: "reference" }, hotspot: MORE.hotspot, caption: "A caption" }],
  ["an address that is empty", { url: "", assetId: "", caption: "A caption", width: 10 }],
];

for (const [ways, attrs] of [["the picker's own shape", {}], ["value-shape asset-ref", { "value-shape": "asset-ref" }]]) {
  for (const [what, stored] of WORDS) {
    check(`${ways}, ${what}: a text typed is added, and nothing goes`, () => {
      const el = holding(stored, attrs);
      el.setPart("alt", "An alt");
      assert.deepEqual(JSON.parse(el.value), Object.assign({}, stored, { alt: "An alt" }));
      el.setPart("caption", "Another caption");
      assert.deepEqual(JSON.parse(el.value), Object.assign({}, stored, { alt: "An alt", caption: "Another caption" }));
      el.setPart("alt", "");
      assert.deepEqual(JSON.parse(el.value), Object.assign({}, stored, { caption: "Another caption" }));
    });

    check(`${ways}, ${what}: the image chosen next keeps the words`, () => {
      const el = holding(stored, attrs);
      el.setPart("alt", "An alt");
      el._select(NEW);
      const now = JSON.parse(el.value);
      const words = (o) => without(o, "asset", "url", "assetId", "width", "height", "hotspot", "_type");
      assert.deepEqual(words(now), Object.assign(words(stored), { alt: "An alt" }));
      assert.equal(now.asset ? now.asset._ref : `asset-${now.assetId}`, "asset-8aa97e08");
    });
  }

  check(`${ways}, removed and then written on: only what is written`, () => {
    for (const stored of [BY_URL, BY_REF]) {
      const el = holding(stored, attrs);
      el._clearValue();
      el.setPart("alt", "A new alt");
      const refs = stored.asset || attrs["value-shape"];
      assert.equal(el.value, JSON.stringify(Object.assign(refs ? { _type: "image" } : { url: "", assetId: "" }, { alt: "A new alt" })));
      el.setPart("alt", "");
      assert.equal(el.value, "");
      el.setPart("credit", "A new credit");
      el._select(NEW);
      const now = JSON.parse(el.value);
      assert.deepEqual([now.caption, now.rights, now._key, now.credit], [undefined, undefined, undefined, "A new credit"]);
    }
  });

  check(`${ways}, words taken away one by one: none come back with the next`, () => {
    const el = holding({ url: "", assetId: "", caption: "Old" }, attrs);
    el.setPart("caption", "");
    assert.equal(el.value, "");
    assert.equal(el.meta.source, null);
    el.setPart("alt", "New");
    el._select(NEW);
    assert.deepEqual([JSON.parse(el.value).caption, JSON.parse(el.value).alt], [undefined, "New"]);
  });

  check(`${ways}, an empty field: words are on the image chosen next, and taken away it is empty`, () => {
    const el = holding("", attrs);
    el.value = "";
    el.setPart("alt", "An alt");
    // Stored at once in either shape, or a redraw of the page takes them off it.
    assert.deepEqual(JSON.parse(el.value), Object.assign(attrs["value-shape"] ? { _type: "image" } : { url: "", assetId: "" }, { alt: "An alt" }));
    el.setPart("alt", "");
    assert.equal(el.value, "");
    el.setPart("alt", "An alt");
    el._select(NEW);
    assert.equal(JSON.parse(el.value).alt, "An alt");
    el._clearValue();
    assert.equal(el.value, "");
  });
}

// ── A list's row ───────────────────────────────────────────────────────────

const ROWS = [
  ["a reference with its key", Object.assign({}, BY_REF, { _key: "k1" }), { _key: "k1", _type: "image" }],
  ["an address with its key", { _key: "k1", url: "/a.jpg", assetId: "a", caption: "A caption" }, { _key: "k1" }],
  ["a row that only has its key", { _key: "k1", _type: "image" }, { _key: "k1", _type: "image" }],
  ["no key", { url: "/a.jpg", assetId: "a" }, {}],
  ["an empty key", { _key: "", url: "/a.jpg" }, {}],
  ["a key that is no text", { _key: 7, url: "/a.jpg" }, {}],
];

for (const [what, stored, left] of ROWS) {
  check(`in a list, ${what}: Remove leaves the row, empty, and the next image is in it`, () => {
    const el = holding(stored, { "in-list": "" });
    el._clearValue();
    assert.equal(el.value, JSON.stringify(left));
    el.setPart("alt", "Words");
    el.setPart("alt", "");
    assert.equal(el.value, JSON.stringify(left), "words typed and taken away leave it so");
    // The page draws the row again, and the image is chosen on the new element.
    for (const next of [el, holding("_key" in left ? left : "", { "in-list": "" })]) {
      next._select(NEW);
      const now = JSON.parse(next.value);
      assert.deepEqual([now._key, now.caption], [left._key, undefined]);
      assert.equal(now.asset ? now.asset._ref : `asset-${now.assetId}`, "asset-8aa97e08");
    }
  });
}

check("outside a list, Remove empties the field, also of an image that has a key", () => {
  const el = holding(Object.assign({}, BY_REF, { _key: "k1" }));
  el._clearValue();
  assert.equal(el.value, "");
});

// ── Small ──────────────────────────────────────────────────────────────────

check("the first hotspot on a reference has Sanity's _type", () => {
  const area = { x: 0.4, y: 0.4, width: 0.5, height: 0.5 };
  const el = holding({ _type: "image", asset: { _ref: REF, _type: "reference" } });
  el.setHotspotCrop(area, { top: 0, bottom: 0, left: 0, right: 0 });
  assert.deepEqual(JSON.parse(el.value).hotspot, Object.assign({ _type: "sanity.imageHotspot" }, area));
  el.setHotspotCrop(Object.assign({}, area, { x: 0.5 }), { top: 0, bottom: 0, left: 0, right: 0 });
  assert.equal(JSON.parse(el.value).hotspot._type, "sanity.imageHotspot");
  const legacy = holding({ url: "/a.jpg", assetId: "a" });
  legacy.setHotspotCrop(area, { top: 0, bottom: 0, left: 0, right: 0 });
  assert.deepEqual(JSON.parse(legacy.value).hotspot, area, "and none on an address, as before");
});

check("a value set from outside brings its own shape", () => {
  const ref = JSON.stringify(BY_REF);
  for (const [value, attrs, refs] of [
    [JSON.stringify({ url: "/b.jpg", assetId: "b" }), {}, false],
    ["/b.jpg", {}, false],
    ["", {}, true],
    [JSON.stringify({ url: "/b.jpg", assetId: "b" }), { "value-shape": "asset-ref" }, true],
  ]) {
    const el = holding(JSON.parse(ref), attrs);
    el.value = value;
    el._select(NEW);
    assert.equal(!!JSON.parse(el.value).asset, refs, value || "emptied");
  }
});

if (failures) {
  console.log(`\n${failures} failure(s)`);
  process.exit(1);
}
console.log("\nall passed");
