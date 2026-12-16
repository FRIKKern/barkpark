// __desk_presence_field.test.mjs — the desk sends the field this tab is in,
// and focuses the field its URL names (task-0f177cafe17f0fed, WP12; the
// TanStack Studio's Presence.tsx and barkpark-studio e2e presence-leave.spec.ts
// "who's online opens the other editor's document at their field").
//
// - a form input's name is sent as TanStack's path: `doc[title]` is `title`,
//   `doc[meta].label` is `meta.label`, an array row is named by its `_key`;
// - a rich text (no name of its own) is named by the input around it, a
//   canvas with no input by its `data-field`, and never by an input outside
//   its own field (`.editor-field`);
// - a field-level button outside an input (Field actions, an array's Add
//   item) is named by its own field, not the first input under it, and desk
//   chrome outside any field is no path (task-e7fd258b84c87fee);
// - one send per 250 ms, the last focus kept; a repeat is not sent; leaving
//   the form sends nil; a live navigation sends the focus again;
// - the editing pane's `data-desk-path` is jumped to once per document and
//   path (`BarkparkDeskValidation.goTo`, with the row's index); a path the
//   Validation panel just jumped to is not jumped to again.
//
// Runs the TRACKED static asset api/priv/static/assets/bp-desk-presence.js
// under jsdom on a form shaped like the desk's editor render.
//
// Run: node ../paper-editor-host-tests/__desk_presence_field.test.mjs
import assert from "node:assert/strict";
import { JSDOM } from "./jsdom.mjs";

const dom = new JSDOM("<!doctype html><html><head></head><body></body></html>", {
  url: "http://localhost/w/a/p/b/d/production/studio/_desk/post;post-03",
});
const { window } = dom;
globalThis.window = window;
globalThis.document = window.document;
globalThis.MutationObserver = window.MutationObserver;

const doc = window.document;
doc.body.innerHTML = `<div id="desk-panes">
  <section id="desk-pane-1-list" data-pane="list:post"><input id="desk-search" type="text" /></section>
  <section id="desk-pane-2-doc" data-pane="doc:post-03" data-pane-editing>
    <div class="dk-toolbar"><button type="button" id="pane-chrome">Publish</button></div>
    <form id="editor-form">
      <div class="dk-form-toolbar"><button type="button" id="form-chrome">Inspect</button></div>
      <input type="text" id="title" name="doc[title]" />
      <textarea id="excerpt" name="doc[excerpt]"></textarea>
      <div class="editor-field field editor-field-self-titled" id="f-meta">
        <div class="field-actions" data-desk-field-actions>
          <button type="button" id="field-actions-meta-button" class="icon-btn" aria-label="Field actions" data-desk-field="meta"></button>
        </div>
        <fieldset class="bp-field bp-field-composite" data-field-type="composite" data-field-name="meta">
          <legend>Meta</legend>
          <input type="text" id="meta.label" name="doc[meta].label" />
        </fieldset>
      </div>
      <div class="editor-field field editor-field-self-titled" id="f-links">
        <div class="field-actions" data-desk-field-actions>
          <button type="button" id="field-actions-links-button" class="icon-btn" aria-label="Field actions" data-desk-field="links"></button>
        </div>
        <fieldset class="bp-field bp-field-array" data-field-type="arrayOf" data-field-name="links" data-array-path="doc[links]" data-desk-items="true">
          <legend>Links</legend>
          <ol class="bp-array-rows">
            <li data-row-index="0">
              <input type="hidden" name="doc[links][0]._key" value="l1" />
              <input type="text" id="link-0" name="doc[links][0].href" />
            </li>
          </ol>
          <div class="dk-add-item"><button type="button" id="links-add" class="bp-array-btn bp-array-btn-add"><span aria-hidden="true">+ </span>Add item</button></div>
        </fieldset>
      </div>
      <div class="rt" id="rt-body">
        <input type="hidden" id="bp-rt-hidden-body" name="doc[body]" />
        <div id="body-canvas" contenteditable="true" tabindex="0"></div>
      </div>
      <ul id="meta.rows">
        <li data-row-index="0">
          <input type="hidden" name="doc[meta].rows[0]._type" value="row" />
          <input type="hidden" name="doc[meta].rows[0]._key" value="r1" />
          <input type="text" id="row-0-rt" name="doc[meta].rows[0].rt" />
        </li>
        <li data-row-index="1">
          <input type="hidden" name="doc[meta].rows[1]._key" value="r2" />
          <input type="text" id="row-1-rt" name="doc[meta].rows[1].rt" />
        </li>
      </ul>
      <div class="editor-field field editor-field-self-titled" id="f-blocks">
        <div class="field-actions" data-desk-field-actions>
          <button type="button" id="field-actions-blocks-button" class="icon-btn" aria-label="Field actions" data-desk-field="blocks"></button>
        </div>
        <fieldset class="bp-field bp-field-array" data-field-type="arrayOf" data-typed-array data-field-name="blocks" data-array-path="doc[blocks]">
          <legend class="bp-field-title">Blocks</legend>
          <ol class="bp-array-rows">
            <li class="bp-array-row bp-array-row-item" data-row-index="0" data-member-type="hero" data-row-key="k1">
              <input type="hidden" name="doc[blocks][0]._type" value="hero" />
              <input type="hidden" name="doc[blocks][0]._key" value="k1" />
              <input type="text" id="block-0-title" name="doc[blocks][0].title" />
            </li>
          </ol>
          <details class="bp-array-add-menu" data-add-member-menu>
            <summary id="blocks-add" class="bp-array-btn bp-array-btn-add" tabindex="0">+ Add item</summary>
            <ul class="bp-array-add-members" role="list">
              <li><button type="button" id="blocks-add-hero" class="bp-array-add-member" data-member="hero">Hero</button></li>
            </ul>
          </details>
        </fieldset>
      </div>
      <div class="editor-field" id="f-story">
        <div data-field="story"><div id="story-canvas" contenteditable="true" tabindex="0"></div></div>
      </div>
      <div class="editor-field"><div id="widget" tabindex="0"></div></div>
      <input type="text" id="bare" name="other" />
    </form>
  </section>
</div>`;

const pushes = [];
const panes = doc.getElementById("desk-panes");
panes.bpPush = (event, payload) => pushes.push([event, payload]);
const jumps = [];
window.BarkparkDeskValidation = { goTo: (path, item) => jumps.push([path, item]) };

await import("../../priv/static/assets/bp-desk-presence.js");
const P = window.BarkparkDeskPresence;
assert.equal(typeof P, "object", "bp-desk-presence.js loaded");

const pane = doc.querySelector("[data-pane-editing]");
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
const $ = (id) => doc.getElementById(id);
const sentPaths = () => pushes.map(([e, p]) => (assert.equal(e, "desk-presence-field"), p.path));

// The path grammar.
assert.equal(P.toPath("doc[title]", pane), "title");
assert.equal(P.toPath("doc[meta].label", pane), "meta.label");
assert.equal(P.toPath("doc[meta].rows[0].rt", pane), 'meta.rows[_key=="r1"].rt');
assert.equal(P.toPath("doc[meta].rows[1].rt", pane), 'meta.rows[_key=="r2"].rt');
assert.equal(P.toPath("doc[meta][label]", pane), "meta.label", "the bracket form of an object member");
assert.equal(P.toPath("doc[meta].rows[7].rt", pane), "meta.rows", "a row with no key is named by its array");
assert.equal(P.toPath("other", pane), null);
assert.equal(P.toPath(null, pane), null);

// One send per focus, after the throttle, named with the document.
$("title").focus();
assert.deepEqual(pushes, [], "nothing before the throttle");
await wait(320);
assert.deepEqual(pushes, [["desk-presence-field", { doc: "post-03", path: "title" }]]);

// Quick moves: only the last focus is sent.
$("meta.label").focus();
$("excerpt").focus();
$("row-0-rt").focus();
await wait(320);
assert.deepEqual(sentPaths(), ["title", 'meta.rows[_key=="r1"].rt']);

// The same field again is not sent again.
$("row-0-rt").blur();
$("row-0-rt").focus();
await wait(320);
assert.equal(pushes.length, 2, "a repeat is sent");

// A rich text's canvas is named by its field's input.
$("body-canvas").focus();
await wait(320);
assert.deepEqual(sentPaths().at(-1), "body");

// A canvas with no input (the desk's body) is named by its `data-field`.
$("story-canvas").focus();
await wait(320);
assert.equal(sentPaths().at(-1), "story");

// A widget with nothing that names it: no path, never another field's input.
$("widget").focus();
await wait(320);
assert.deepEqual(pushes.at(-1), ["desk-presence-field", { doc: "post-03", path: null }]);

// A field-level button outside an input is named by its own field, not
// the first input under it (task-e7fd258b84c87fee).
$("field-actions-meta-button").focus();
await wait(320);
assert.equal(sentPaths().at(-1), "meta", "Field actions names its field, not meta.label");
$("meta.label").focus();
await wait(320);
assert.equal(sentPaths().at(-1), "meta.label", "an input in the field is still named by its own name");
$("links-add").focus();
await wait(320);
assert.equal(sentPaths().at(-1), "links", "Add item names its array, not a row's input");
$("link-0").focus();
await wait(320);
assert.equal(sentPaths().at(-1), 'links[_key=="l1"].href', "a row's input is still named by its row");
$("field-actions-links-button").focus();
await wait(320);
assert.equal(sentPaths().at(-1), "links", "an array's Field actions names the array");

// A typed array (several member types, a populated row): its Add item and
// a member it offers name the array, not the first row's input.
$("blocks-add").focus();
await wait(320);
assert.equal(sentPaths().at(-1), "blocks", "a typed array's Add item names its array");
$("block-0-title").focus();
await wait(320);
assert.equal(sentPaths().at(-1), 'blocks[_key=="k1"].title', "a typed row's input is still named by its row");
$("blocks-add-hero").focus();
await wait(320);
assert.equal(sentPaths().at(-1), "blocks", "a member in a typed array's Add item names its array");

// Desk chrome outside any field: no path, never the form's first input.
$("form-chrome").focus();
await wait(320);
assert.deepEqual(pushes.at(-1), ["desk-presence-field", { doc: "post-03", path: null }], "chrome in the form");
$("title").focus();
await wait(320);
assert.equal(sentPaths().at(-1), "title");
$("pane-chrome").focus();
await wait(320);
assert.deepEqual(pushes.at(-1), ["desk-presence-field", { doc: "post-03", path: null }], "chrome in the pane");

// Out of the form (the list's search box): nil.
$("desk-search").focus();
await wait(320);
assert.deepEqual(pushes.at(-1), ["desk-presence-field", { doc: "post-03", path: null }]);
const before = pushes.length;

// A live navigation: the field is sent again (the room's meta was rewritten);
// with no field focused nothing is sent.
window.dispatchEvent(new window.Event("phx:page-loading-stop"));
await wait(320);
assert.equal(pushes.length, before, "nothing focused: nothing sent after a navigation");
$("excerpt").focus();
await wait(320);
window.dispatchEvent(new window.Event("phx:page-loading-stop"));
await wait(320);
assert.deepEqual(sentPaths().slice(before), ["excerpt", "excerpt"]);

// THE FOCUS. The URL's field, once per document and path.
assert.deepEqual(jumps, [], "no path in the URL: no jump");
pane.setAttribute("data-desk-path", "excerpt");
await wait(20);
assert.deepEqual(jumps, [["excerpt", undefined]]);
pane.setAttribute("data-desk-x", "1");
pane.setAttribute("data-desk-path", "excerpt");
pane.appendChild(doc.createElement("span"));
await wait(20);
assert.equal(jumps.length, 1, "the same path in the same document is not jumped to twice");

// A row's field: the row's index goes with it.
pane.setAttribute("data-desk-path", 'meta.rows[_key=="r2"].rt');
await wait(20);
assert.deepEqual(jumps.at(-1), ['meta.rows[_key=="r2"].rt', 1]);

// Another document at the same path is jumped to.
pane.setAttribute("data-pane", "doc:post-04");
pane.setAttribute("data-desk-path", "excerpt");
await wait(20);
assert.deepEqual(jumps.at(-1), ["excerpt", undefined]);
assert.equal(jumps.length, 3);

// The path gone, then back: jumped to again (a second press of the same row).
pane.removeAttribute("data-desk-path");
await wait(20);
pane.setAttribute("data-desk-path", "excerpt");
await wait(20);
assert.equal(jumps.length, 4);

// The Validation panel's own jump: not jumped to again.
window.dispatchEvent(new window.CustomEvent("desk:goto-field", { detail: { path: "title" } }));
pane.setAttribute("data-desk-path", "title");
await wait(20);
assert.equal(jumps.length, 4, "the panel's jump is not made twice");

console.log("desk presence field: ok");
window.close();
