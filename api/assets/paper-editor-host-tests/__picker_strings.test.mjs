// Gyldendal parity E7 — the picker web components render the strings the
// server stamps on the element as `data-strings` (the workspace's locale),
// and fall back to the English literal for every key that is absent, so an
// element without the attribute is byte-identical to before.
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

class HTMLElementStub {}
const sandbox = {
  window: {},
  HTMLElement: HTMLElementStub,
  customElements: { define() {} },
  CustomEvent: class {},
  console,
};
sandbox.window.HTMLElement = HTMLElementStub;
vm.createContext(sandbox);
vm.runInContext(fs.readFileSync(SRC, "utf8"), sandbox, { filename: "bp-media-picker.js" });
const rawHook = sandbox.window.__bpMediaPickerTestHook;
// Values cross the vm boundary with foreign prototypes; compare plain copies.
const plain = (v) => (v == null ? v : JSON.parse(JSON.stringify(v)));
const hook = {
  menuItems: (...a) => plain(rawHook.menuItems(...a)),
  strings: (...a) => plain(rawHook.strings(...a)),
};
assert.ok(rawHook && rawHook.menuItems && rawHook.strings, "test hook exposes menuItems + strings");

const NB = { upload: "Last opp fil", browse: "Bla i mediebiblioteket", remove: "Fjern bilde" };

check("no data-strings: the menu keeps its English literals byte-for-byte", () => {
  const items = hook.menuItems({ hasValue: true, canUpload: true, busy: false });
  assert.deepEqual(
    items.map((i) => i.label),
    ["Upload file", "Browse library", "Remove image"]
  );
});

check("data-strings from the server: the menu speaks the workspace's language", () => {
  const items = hook.menuItems({ hasValue: true, canUpload: true, busy: false, strings: NB });
  assert.deepEqual(
    items.map((i) => i.label),
    ["Last opp fil", "Bla i mediebiblioteket", "Fjern bilde"]
  );
  assert.equal(items[2].destructive, true, "the destructive flag survives translation");
});

check("the default chrome carries no English literal the workspace locale cannot reach", () => {
  const src = fs.readFileSync(SRC, "utf8");
  for (const lit of [">Browse library<", ">Remove<", "<span>Upload</span>", ">Alt text<", 'placeholder="Describe the image', '_setError("Upload']) {
    assert.ok(!src.includes(lit), `chrome literal still hard-coded: ${lit}`);
  }
});

check("a partial or malformed data-strings falls back per key, never throws", () => {
  const partial = hook.menuItems({ hasValue: true, strings: { browse: "Bla i mediebiblioteket" } });
  assert.deepEqual(
    partial.map((i) => i.label),
    ["Upload file", "Bla i mediebiblioteket", "Remove image"]
  );
  assert.deepEqual(hook.strings({ dataset: { strings: "{not json" } }), {});
  assert.deepEqual(hook.strings({ dataset: {} }), {});
  assert.deepEqual(hook.strings(null), {});
  assert.deepEqual(hook.strings({ dataset: { strings: JSON.stringify(NB) } }), NB);
});

// task-ed1f8f527d2936ba: the empty drop target's own aria-label was a hard-coded
// "Add image", and the paper editor's image fields printed their copy from CSS
// (`content: "Add an image"`), so a Norwegian author saw English. The labels now
// ride the empty element as data-label-* in the viewer's language, and the
// stylesheet shows them through attr().
let PickerClass = null;
let uploadSandbox = null;
{
  const sb = {
    window: {},
    HTMLElement: HTMLElementStub,
    customElements: { define(_name, cls) { PickerClass = PickerClass || cls; } },
    CustomEvent: class {},
    console,
  };
  sb.window.HTMLElement = HTMLElementStub;
  uploadSandbox = sb;
  vm.createContext(sb);
  vm.runInContext(fs.readFileSync(SRC, "utf8"), sb, { filename: "bp-media-picker.js" });
}
function renderEmpty(strings) {
  const el = Object.create(PickerClass.prototype);
  Object.assign(el, { _previewEl: { innerHTML: "" }, _meta: {}, _value: "", _busy: false, _strings: strings });
  el._isReferenceMode = () => false;
  el._setClearVisible = () => {};
  el._renderPreview();
  return el._previewEl.innerHTML;
}

check("the empty drop target carries its labels in the viewer's language", () => {
  assert.ok(PickerClass, "the picker class was captured from customElements.define");
  const nb = renderEmpty({
    add: "Legg til bilde",
    add_short: "+ Legg til bilde",
    add_an_image: "Legg til et bilde",
    add_featured: "Legg til et hovedbilde",
    drop_hint: "Slipp en fil, klikk for å laste opp, eller bla i biblioteket",
  });
  assert.match(nb, /aria-label="Legg til bilde"/);
  assert.match(nb, /data-label-short="\+ Legg til bilde"/);
  assert.match(nb, /data-label-add="Legg til et bilde"/);
  assert.match(nb, /data-label-featured="Legg til et hovedbilde"/);
  assert.match(nb, /data-label-hint="Slipp en fil, klikk for å laste opp, eller bla i biblioteket"/);
  const en = renderEmpty(undefined);
  assert.match(en, /aria-label="Add image"/);
  assert.match(en, /data-label-add="Add an image"/);
  assert.match(renderEmpty({ add: 'Say "hi" <b>' }), /aria-label="Say &quot;hi&quot; &lt;b&gt;"/, "a translation is escaped");
});

check("the paper-editor shell shows the stamped labels, not English literals", () => {
  const shell = fs.readFileSync(path.join(__dirname, "../../priv/static/assets/bp-paper-editor-shell.css"), "utf8");
  for (const attr of ["data-label-short", "data-label-add", "data-label-featured", "data-label-hint"]) {
    assert.ok(shell.includes(`content: attr(${attr})`), `shell CSS does not show ${attr}`);
  }
  for (const lit of ['content: "+ Add image"', 'content: "Add an image"', 'content: "Add a featured image"', 'content: "Drop a file']) {
    assert.ok(!shell.includes(lit), `English CSS content still hard-coded: ${lit}`);
  }
});

// A refused upload spoke fixed English, and "try again" was the advice for a
// file that is too large. The refusals below are the ones the server answers:
//   413 payload_too_large  endpoint.ex parse_body (the body limit) and
//                          media.ex check_size (the operator's own limit)
//   401 unauthorized       OptionalSessionToken (scoped route, a dead token) and
//                          RequireBearerOrSessionToken (flat route)
//   403 not_a_member       ResolveWorkspace (scoped route)
// Who gets the last two is below, at NOT_ACCEPTED.
const UPLOAD_NB = {
  upload_too_large: "Bildet er for stort.",
  upload_failed: "Opplastingen mislyktes (%{status}).",
  upload_offline: "Ingen forbindelse.",
  not_an_image: "%{file} er %{type}, ikke et bilde.",
  that_file: "Filen",
};
// The words the picker shows when the server answers `status` with `error`.
async function refusedUpload(status, error, strings, { scope = "/w/acme/p/site", token = "" } = {}) {
  const el = Object.create(PickerClass.prototype);
  Object.assign(el, { _strings: strings, said: "" });
  el._dataset = () => "production";
  el._token = () => token;
  el._scopePrefix = () => scope;
  el._setBusy = () => {};
  el._setError = (msg) => { el.said = msg; };
  uploadSandbox.FormData = class { append() {} };
  uploadSandbox.fetch = async () => {
    if (status === 0) throw new TypeError("Failed to fetch");
    return {
      ok: false,
      status,
      json: async () => {
        if (!error) throw new SyntaxError("not JSON");
        return { error };
      },
    };
  };
  await el._upload({ name: "cover.jpg", type: "image/jpeg" });
  return el.said;
}
const NOT_A_MEMBER = { code: "forbidden", reason: "not_a_member" };
const REFUSALS = [
  ["a file that is too large (413)", 413, { code: "payload_too_large" }, UPLOAD_NB.upload_too_large, /too large.*smaller/],
  ["a proxy's 413 without JSON", 413, null, UPLOAD_NB.upload_too_large, /too large.*smaller/],
  ["a read-only member (403)", 403, { code: "forbidden" }, "Opplastingen mislyktes (403).", /^Upload failed \(403\) — try again or pick from the library\.$/],
  ["a 403 without JSON", 403, null, "Opplastingen mislyktes (403).", /^Upload failed \(403\)/],
  ["a server fault (500)", 500, { code: "internal_error" }, "Opplastingen mislyktes (500).", /^Upload failed \(500\) — try again or pick from the library\.$/],
  ["no answer at all", 0, null, UPLOAD_NB.upload_offline, /^Upload failed — check your connection and try again\.$/],
];
for (const [what, status, error, nb, en, from] of REFUSALS) {
  const saidNb = await refusedUpload(status, error, UPLOAD_NB, from);
  const saidEn = await refusedUpload(status, error, undefined, from);
  check(`a refused upload says why in the Studio's language: ${what}`, () => {
    assert.equal(saidNb, nb);
    assert.match(saidEn, en);
  });
}

// The server did not accept who is uploading. The same answer reaches people in
// different situations, and the page cannot tell them apart:
//   - signed in with an account: /papers/:slug has no workspace in its address,
//     so the upload goes to the flat route, which takes no account session;
//   - a guest with an edit link, with or without an account: the link opens the
//     page for editing, but the upload route does not read it;
//   - signed out while the page was open.
// So the words must be true for all of them. These are the real words, read from
// studio_locale.ex and the Norwegian catalogue, not stand-ins.
const API = path.join(__dirname, "../..");
const localeSource = fs.readFileSync(path.join(API, "lib/barkpark_web/studio_locale.ex"), "utf8");
const nbCatalogue = fs.readFileSync(path.join(API, "priv/gettext/nb_NO/LC_MESSAGES/default.po"), "utf8");
const serverStrings = { en: {}, nb: {} };
for (const [, key, msgid] of localeSource.matchAll(/"(upload_\w+)" =>\s*gettext\(\s*"([^"]+)"/g)) {
  serverStrings.en[key] = msgid;
  const at = nbCatalogue.indexOf(`\nmsgid "${msgid}"\nmsgstr "`);
  if (at !== -1) serverStrings.nb[key] = nbCatalogue.slice(at).match(/\nmsgstr "([^"]*)"/)[1];
}
const NOT_ACCEPTED_EN = "The image was not uploaded — add it under Media in the Studio if you have access there, or ask someone who has.";
const NOT_ACCEPTED_NB = "Bildet ble ikke lastet opp — legg det inn under Media i Studio hvis du har tilgang der, eller spør noen som har det.";
const UNAUTHORIZED = { code: "unauthorized" };
const NOT_ACCEPTED = [
  ["signed in with an account, on /papers/:slug", [[401, UNAUTHORIZED, { scope: "" }]]],
  ["a guest with an edit link", [[403, NOT_A_MEMBER, {}], [401, UNAUTHORIZED, { scope: "" }]]],
  ["signed out", [[403, NOT_A_MEMBER, {}], [401, UNAUTHORIZED, { token: "dead" }], [401, UNAUTHORIZED, { scope: "", token: "dead" }]]],
];
for (const [who, answers] of NOT_ACCEPTED) {
  const said = [];
  for (const [status, error, from] of answers) {
    said.push({
      nb: await refusedUpload(status, error, serverStrings.nb, from),
      en: await refusedUpload(status, error, serverStrings.en, from),
      bare: await refusedUpload(status, error, undefined, from),
    });
  }
  check(`an upload the server does not accept from this person says only what is true: ${who}`, () => {
    for (const { nb, en, bare } of said) {
      for (const words of [nb, en, bare]) {
        assert.doesNotMatch(words, /signed out|session|sign in|logget ut|økten|logg inn/i);
      }
      assert.equal(nb, NOT_ACCEPTED_NB);
      assert.equal(en, NOT_ACCEPTED_EN);
      assert.equal(bare, NOT_ACCEPTED_EN);
    }
  });
}

check("no script that uploads tells the person their session has ended", () => {
  for (const file of ["bp-media-picker.js", "bp-asset-explorer.js", "bp-paper-editor-hooks.js"]) {
    const source = fs.readFileSync(path.join(API, "priv/static/assets", file), "utf8");
    assert.ok(source.includes('"/media/upload"'), file + " no longer uploads: drop it from this list");
    assert.ok(!source.includes("Upload blocked"), file + ' still says "Upload blocked"');
  }
});

check("a file that is no image is refused in the Studio's language, its name kept as written", () => {
  const refuse = (file, strings) => {
    const el = Object.create(PickerClass.prototype);
    el._strings = strings;
    el._setError = (msg) => { el.said = msg; };
    el._takeFile(file);
    return el.said;
  };
  assert.equal(refuse({ name: "notes.txt", type: "text/plain" }, UPLOAD_NB), "notes.txt er text/plain, ikke et bilde.");
  assert.equal(refuse({ name: "", type: "text/plain" }, UPLOAD_NB), "Filen er text/plain, ikke et bilde.");
  assert.equal(refuse({ name: "$& %{type}.txt", type: "text/plain" }, UPLOAD_NB), "$& %{type}.txt er text/plain, ikke et bilde.");
  assert.equal(
    refuse({ name: "notes.txt", type: "text/plain" }),
    "notes.txt is text/plain — choose an image file (JPEG, PNG, GIF, WebP or SVG)."
  );
});

if (failures > 0) {
  console.log(`picker strings: ${failures} check(s) FAILED`);
  process.exit(1);
}
console.log("picker strings: all checks passed");
