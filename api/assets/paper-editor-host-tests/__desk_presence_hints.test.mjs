// __desk_presence_hints.test.mjs — the desk draws the other people in the
// open document where they are (task-0f177cafe17f0fed, WP12; the TanStack
// Studio's Presence.tsx `FieldPresence` and `PresenceHints`, barkpark-studio
// e2e presence-leave.spec.ts "someone typing in the body far below shows as a
// hint").
//
// - an avatar stack at the right of the label of the field each is in;
// - a field scrolled out of view: a `.presence-hint.above` / `.below` pill at
//   that edge of the scroller, which scrolls to the field (updating its scroll
//   target even when the pill signature stays the same);
// - a block of a rich text (`body[_key=="p5"]`) is shown on its field, while
//   distinct array rows and composite subfields anchor to their rendered
//   subfield/row (by `_key` or dotted path), not the outer container;
// - closed `<dialog>`, `<details>` (including nested folds), and collapsed
//   `<fieldset data-collapsible>` anchor to their outermost closed container;
//   fields inside an open `<dialog>` render into a dialog-local presence layer
//   scoped to the dialog's own scroller and clean up on close;
// - one avatar per person, at most 3, a counter of the rest first;
// - names are text, never markup; a list that changes nothing draws nothing.
//
// Runs the TRACKED static asset api/priv/static/assets/bp-desk-presence.js
// under jsdom (each box is given its rectangle) and verifies open-dialog focus
// preservation across Barkpark's shipped phoenix_live_view.js DOMPatch in real
// headless Chromium.
//
// Run: node ../paper-editor-host-tests/__desk_presence_hints.test.mjs
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import http from "node:http";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { JSDOM } from "./jsdom.mjs";
import { exitRig, tally } from "../paper-editor/src/__rig.mjs";

const dom = new JSDOM("<!doctype html><html><head></head><body></body></html>", {
  url: "http://localhost/w/a/p/b/d/production/studio/_desk/post;post-03",
});
const { window } = dom;
globalThis.window = window;
globalThis.document = window.document;
globalThis.MutationObserver = window.MutationObserver;

const doc = window.document;
const field = (name, inner) =>
  `<div class="editor-field field" id="f-${name}"><label class="editor-field-label">${name}</label>` +
  `<div class="field-actions" data-desk-field-actions id="a-${name}"></div>${inner}</div>`;

doc.body.innerHTML = `<div id="desk-panes">
  <section id="desk-pane-2-doc" data-pane="doc:post-03" data-pane-editing>
    <div id="layer" class="dk-presence-layer" data-desk-presence-layer></div>
    <div id="scroller" style="overflow-y: auto">
      <form id="editor-form">
        ${field("kicker", '<input type="text" id="kicker" name="doc[kicker]" />')}
        ${field("excerpt", '<textarea id="excerpt" name="doc[excerpt]"></textarea>')}
        ${field("title", '<input type="text" id="title" name="doc[title]" />')}
        ${field("hero.image", '<bp-media-picker id="hero%2Eimage"></bp-media-picker>')}
        ${field("photo.rows", `<ol class="bp-array-rows">
          <li class="bp-array-row dk-array-row" id="photo-row" data-item-path='photo%2Erows[_key=="p1"]'></li>
        </ol>`)}
        ${field("rows", `<ol class="bp-array-rows">
          <li class="bp-array-row" id="row-0" data-row-key="k1">
            <input type="hidden" name="doc[rows][0]._key" value="k1" />
            <div class="bp-subfield" id="sub-row-0-rt"><input type="text" id="row-0-rt" name="doc[rows][0].rt" /></div>
          </li>
          <li class="bp-array-row" id="row-1" data-row-key="k2">
            <input type="hidden" name="doc[rows][1]._key" value="k2" />
            <div class="bp-subfield" id="sub-row-1-rt"><input type="text" id="row-1-rt" name="doc[rows][1].rt" /></div>
          </li>
          <li class="bp-array-row" id="row-2" data-row-key="k3">
            <input type="hidden" name="doc[rows][2]._key" value="k3" />
            <div class="bp-subfield" id="sub-row-2-rt"><input type="text" id="row-2-rt" name="doc[rows][2].rt" /></div>
          </li>
        </ol>`)}
        ${field("links", `<ol class="bp-array-rows">
          <li class="bp-array-row dk-array-row" id="link-0" data-row-key="l1" data-item-path='links[_key=="l1"]'>
            <dialog id="link-0-dialog" class="dk-item-dialog">
              <div id="link-0-body" class="dk-item-body" style="overflow-y: auto">
                <input type="hidden" name="doc[links][0]._key" value="l1" />
                <div class="bp-subfield" id="link-0-url-sub">
                  <input type="text" id='links[_key=="l1"].url' name="doc[links][0].url" />
                </div>
                <input type="text" id='links[_key=="l1"].bare' name="doc[links][0].bare" />
                <div class="bp-subfield" id="link-0-note-sub">
                  <input type="text" id='links[_key=="l1"].note' name="doc[links][0].note" />
                </div>
                <div class="bp-subfield" id="link-0-extra-sub">
                  <input type="text" id='links[_key=="l1"].extra' name="doc[links][0].extra" />
                </div>
                <ol class="bp-array-rows">
                  <li class="bp-array-row" id="link-0-child-row">
                    <dialog id="link-0-child-dialog">
                      <input type="text" id='links[_key=="l1"].child' name="doc[links][0].child" />
                    </dialog>
                  </li>
                </ol>
              </div>
            </dialog>
          </li>
          <li class="bp-array-row dk-array-row" id="link-1" data-row-key="l2" data-item-path='links[_key=="l2"]'>
            <dialog id="link-1-dialog" class="dk-item-dialog">
              <input type="hidden" name="doc[links][1]._key" value="l2" />
              <div class="bp-subfield" id="link-1-url-sub">
                <input type="text" id='links[_key=="l2"].url' name="doc[links][1].url" />
              </div>
            </dialog>
          </li>
        </ol>`)}
        ${field("meta", `<div class="bp-field-body">
          <div class="bp-obj-tabs" role="tablist">
            <button type="button" class="bp-obj-tab" id="tab-meta-gen" role="tab" data-group="gen" aria-selected="true">Gen</button>
            <button type="button" class="bp-obj-tab" id="tab-meta-seo" role="tab" data-group="seo" aria-selected="false">SEO</button>
          </div>
          <div class="bp-subfield" id="sub-meta-label" data-group="gen"><input type="text" id="f-meta-label" name="doc[meta].label" /></div>
          <div class="bp-subfield" id="sub-meta-slug" data-group="gen"><input type="text" id="f-meta-slug" name="doc[meta].slug" /></div>
          <div class="bp-subfield" id="sub-meta-seo" data-group="seo" hidden><input type="text" id="f-meta-seo" name="doc[meta].seo" /></div>
        </div>`)}
        ${field("blurb", `<div class="localized">
          <div class="lang-tabs" role="tablist">
            <button type="button" role="tab" id="blurb-tab-en" aria-selected="true" aria-controls="blurb-panel-en">en</button>
            <button type="button" role="tab" id="blurb-tab-nb" aria-selected="false" aria-controls="blurb-panel-nb">nb</button>
          </div>
          <div role="tabpanel" id="blurb-panel-en" aria-labelledby="blurb-tab-en"><textarea id="blurb.en" name="doc[blurb].en"></textarea></div>
          <div role="tabpanel" id="blurb-panel-nb" aria-labelledby="blurb-tab-nb" hidden><textarea id="blurb.nb" name="doc[blurb].nb"></textarea></div>
        </div>`)}
        ${field("nested", `<details id="outer-det">
          <summary>Outer</summary>
          <details id="inner-det" open>
            <summary>Inner</summary>
            <div class="bp-subfield" id="sub-nested-val">
              <input type="text" id="f-nested-val" name="doc[nested].val" />
            </div>
          </details>
        </details>`)}
        <fieldset id="fold-seo" class="field object-field fieldset-group" data-collapsible>
          <legend>
            <button type="button" id="fold-seo-toggle" class="object-toggle" aria-expanded="false">SEO</button>
          </legend>
          <div class="fieldset">
            ${field("seoTitle", '<input type="text" id="seoTitle" name="doc[seoTitle]" />')}
          </div>
        </fieldset>
        ${field("bare", `<ul>
          <li><input type="hidden" name="doc[bare][0]._key" value="b1" />
          <input type="text" id="bare-0-val" name="doc[bare][0].val" /></li>
          <li><input type="hidden" name="doc[bare][1]._key" value="b2" />
          <input type="text" id="bare-1-val" name="doc[bare][1].val" /></li>
        </ul>`)}
        ${field("body", '<div data-field="body"><input type="hidden" name="doc[body]" /></div>')}
      </form>
    </div>
  </section>
</div>`;

const $ = (id) => doc.getElementById(id);
const rects = new Map([
  ["layer", { top: 50, left: 10 }],
  ["scroller", { top: 100, bottom: 500, left: 0, right: 400 }],
  ["f-kicker", { top: -320, bottom: -280, left: 0, right: 400 }],
  ["f-excerpt", { top: -200, bottom: -150, left: 0, right: 400 }],
  ["f-title", { top: 120, bottom: 160, left: 0, right: 400 }],
  ["a-title", { top: 120, bottom: 140, left: 370, right: 390 }],
  ["f-rows", { top: 200, bottom: 1360, left: 0, right: 400 }],
  ["a-rows", { top: 200, bottom: 220, left: 360, right: 380 }],
  ["sub-row-0-rt", { top: 220, bottom: 250, left: 20, right: 350 }],
  ["sub-row-1-rt", { top: 270, bottom: 300, left: 20, right: 350 }],
  ["sub-row-2-rt", { top: 1300, bottom: 1340, left: 20, right: 350 }],
  ["f-links", { top: 320, bottom: 420, left: 0, right: 400 }],
  ["link-0", { top: 330, bottom: 365, left: 20, right: 360 }],
  ["link-1", { top: 375, bottom: 410, left: 20, right: 360 }],
  ["link-0-dialog", { top: 520, bottom: 780, left: 100, right: 460 }],
  ["link-0-body", { top: 560, bottom: 760, left: 120, right: 440 }],
  ["link-0-url-sub", { top: 600, bottom: 630, left: 130, right: 420 }],
  ['links[_key=="l1"].bare', { top: 640, bottom: 670, left: 130, right: 420 }],
  ["link-0-note-sub", { top: 820, bottom: 850, left: 130, right: 420 }],
  ["link-0-extra-sub", { top: 920, bottom: 950, left: 130, right: 420 }],
  ["link-0-child-row", { top: 690, bottom: 720, left: 130, right: 420 }],
  ["f-meta", { top: 200, bottom: 310, left: 0, right: 400 }],
  ["tab-meta-seo", { top: 202, bottom: 222, left: 90, right: 160 }],
  ["sub-meta-label", { top: 210, bottom: 240, left: 20, right: 330 }],
  ["sub-meta-slug", { top: 250, bottom: 280, left: 20, right: 330 }],
  ["sub-meta-seo", { top: 290, bottom: 315, left: 20, right: 330 }],
  ["blurb-tab-nb", { top: 322, bottom: 342, left: 70, right: 120 }],
  ["blurb.nb", { top: 348, bottom: 380, left: 20, right: 330 }],
  ["f-nested", { top: 200, bottom: 320, left: 0, right: 400 }],
  ["outer-det", { top: 215, bottom: 245, left: 16, right: 345 }],
  ["inner-det", { top: 255, bottom: 285, left: 24, right: 335 }],
  ["sub-nested-val", { top: 290, bottom: 315, left: 32, right: 325 }],
  ["fold-seo", { top: 170, bottom: 195, left: 0, right: 380 }],
  ["f-seoTitle", { top: 205, bottom: 245, left: 12, right: 380 }],
  ["a-seoTitle", { top: 205, bottom: 225, left: 350, right: 370 }],
  ["f-bare", { top: 430, bottom: 490, left: 0, right: 400 }],
  ["bare-0-val", { top: 440, bottom: 460, left: 20, right: 340 }],
  ["bare-1-val", { top: 465, bottom: 485, left: 20, right: 340 }],
  ["f-body", { top: 900, bottom: 1200, left: 0, right: 400 }],
]);
window.Element.prototype.getBoundingClientRect = function () {
  if (this.closest && this.closest("[hidden]")) {
    return { top: 0, left: 0, bottom: 0, right: 0, width: 0, height: 0 };
  }
  const key = this.hasAttribute("data-desk-presence-dialog-layer") ? this.parentElement?.id : this.id;
  const r = rects.get(key) || {};
  const top = r.top ?? 0, left = r.left ?? 0;
  return { top, left, bottom: r.bottom ?? top, right: r.right ?? left, width: 0, height: 0 };
};
const scrolled = [];
window.Element.prototype.scrollIntoView = function (opts) {
  scrolled.push([this.id, opts]);
};

const pane = doc.querySelector("[data-pane-editing]");
const P = (k, n, f, c = "#556bfc") => ({ k, n, i: n.slice(0, 1).toUpperCase(), c, f });
const say = (list) => pane.setAttribute("data-desk-others", JSON.stringify(list));
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
const layer = $("layer");

say([P("1", "Ada", "title"), P("2", "Grace", 'body[_key=="p5"]'), P("3", "Alan", "excerpt.x")]);
await import("../../priv/static/assets/bp-desk-presence.js");
assert.equal(typeof window.BarkparkDeskPresence.draw, "function", "bp-desk-presence.js loaded");

// The place of a path: top-level fields anchor to `.editor-field`; array rows
// anchor to their own rendered subfield/row, not the outer array container.
const placeOf = (path) => window.BarkparkDeskPresence.placeOf(pane, path)?.id;
assert.equal(placeOf("title"), "f-title");
assert.equal(placeOf('body[_key=="p5"]'), "f-body", "a block of the body is shown on the body");
assert.equal(placeOf("excerpt.x"), "f-excerpt", "a place not drawn: the one around it");
assert.equal(placeOf('rows[_key=="k1"].rt'), "sub-row-0-rt", "row 0 subfield anchors to its own subfield");
assert.equal(placeOf('rows[_key=="k2"].rt'), "sub-row-1-rt", "row 1 subfield anchors distinctly from row 0");
assert.equal(placeOf('bare[_key=="b1"].val'), "bare-0-val", "bare row input anchors to itself, not outer array");
assert.equal(placeOf('bare[_key=="b2"].val'), "bare-1-val", "second bare row input anchors distinctly");
assert.equal(placeOf('links[_key=="l1"].url'), "link-0", "closed item dialog anchors to its visible row");
assert.equal(placeOf('links[_key=="l2"].url'), "link-1", "second closed item dialog anchors to its own row");
$("link-0-dialog").setAttribute("open", "");
assert.equal(placeOf('links[_key=="l1"].url'), "link-0-url-sub", "open item dialog anchors to the subfield inside");
assert.equal(
  placeOf('links[_key=="l1"].bare'),
  'links[_key=="l1"].bare',
  "bare input inside an open dialog stays inside the dialog instead of climbing to the outer row"
);
assert.equal(
  placeOf('links[_key=="l1"].child'),
  "link-0-child-row",
  "closed nested dialog inside an open dialog anchors to its inner row"
);
$("link-0-dialog").removeAttribute("open");
assert.equal(placeOf("meta.label"), "sub-meta-label", "dotted composite path without brackets matches input name");
assert.equal(placeOf("meta.slug"), "sub-meta-slug", "second composite subfield anchors distinctly");
assert.equal(placeOf("hero.image"), "hero%2Eimage", "a literal dot in a picker id resolves without a named input");
assert.equal(placeOf('photo.rows[_key=="p1"]'), "photo-row", "a keyed row resolves through its escaped item path");
assert.equal(
  placeOf("nested.val"),
  "outer-det",
  "open inner <details> never masks a closed outer <details>"
);
assert.equal(
  placeOf("seoTitle"),
  "fold-seo",
  "field inside a collapsed <fieldset data-collapsible> anchors to the fieldset"
);
assert.equal(placeOf("nothing"), undefined);

// In view: a stack left of the field's actions. Below and above: the pills.
const fieldStack = () => layer.querySelector(":scope > .p-avatars");
const fieldStacks = () => [...layer.querySelectorAll(":scope > .p-avatars")];
assert.ok(fieldStack(), "an avatar stack on the field in view");
assert.equal(fieldStack().style.left, `${370 - 4 - 10}px`);
assert.equal(fieldStack().style.top, `${120 - 50}px`);
assert.deepEqual([...fieldStack().querySelectorAll(".p-avatar")].map((a) => a.title), ["Ada"]);

const below = layer.querySelector(".presence-hint.below");
assert.ok(below, "someone in the body far below: a hint at the bottom edge");
assert.equal(below.tagName, "BUTTON");
assert.match(below.textContent, /^↓/);
assert.equal(below.querySelector(".p-avatar").title, "Grace");
assert.equal(below.style.top, `${500 - 8 - 50}px`);
assert.equal(below.style.left, `${200 - 10}px`);

const above = layer.querySelector(".presence-hint.above");
assert.ok(above, "someone scrolled past above: a hint at the top edge");
assert.equal(above.querySelector(".p-avatar").title, "Alan");
assert.equal(above.style.top, `${100 + 8 - 50}px`);

// The pill scrolls to the field.
below.click();
assert.deepEqual(scrolled, [["f-body", { block: "center" }]]);

// A list that changes nothing draws nothing new: the same nodes stay.
const kept = layer.firstChild;
say([P("1", "Ada", "title"), P("2", "Grace", 'body[_key=="p5"]'), P("3", "Alan", "excerpt.x")]);
await wait(40);
assert.equal(layer.firstChild, kept, "an unchanged list is not drawn again");

// Moving between two below-viewport fields (or two above-viewport fields) keeps
// the pill's visual signature identical, yet updates its click scroll target.
const belowBtn = layer.querySelector(".presence-hint.below");
const aboveBtn = layer.querySelector(".presence-hint.above");
say([P("1", "Ada", "title"), P("2", "Grace", 'rows[_key=="k3"].rt'), P("3", "Alan", "kicker")]);
await wait(40);
assert.equal(layer.querySelector(".presence-hint.below"), belowBtn, "below button reused when signature unchanged");
assert.equal(layer.querySelector(".presence-hint.above"), aboveBtn, "above button reused when signature unchanged");
scrolled.length = 0;
belowBtn.click();
aboveBtn.click();
assert.deepEqual(
  scrolled,
  [
    ["sub-row-2-rt", { block: "center" }],
    ["f-kicker", { block: "center" }],
  ],
  "reused hint buttons scroll to the new below/above targets, never stale ones"
);

// One avatar per person, at most 3: five people in a field are a counter of 3, then the last two.
say(["Ada", "Grace", "Alan", "Barbara", "Edsger"].map((n, i) => P(String(i), n, "title")).concat([P("0", "Ada", "title")]));
await wait(40);
assert.equal(layer.querySelectorAll(".presence-hint").length, 0, "nobody out of view: no hint");
assert.deepEqual([...fieldStack().querySelectorAll(".p-avatar")].map((a) => a.textContent), ["3", "B", "E"]);
assert.equal(fieldStack().querySelector(".more").title, "Ada, Grace, Alan");
assert.equal(fieldStack().getAttribute("aria-label"), "Ada, Grace, Alan, Barbara, Edsger");

// Distinct array rows get separate avatar stacks at their own positions (not merged on the array wrapper).
say([P("1", "Ada", 'rows[_key=="k1"].rt'), P("2", "Grace", 'rows[_key=="k2"].rt')]);
await wait(40);
assert.equal(fieldStacks().length, 2, "two distinct array rows draw two separate avatar stacks");
assert.deepEqual(
  fieldStacks().map((s) => ({
    left: s.style.left,
    top: s.style.top,
    who: [...s.querySelectorAll(".p-avatar")].map((a) => a.title),
  })),
  [
    { left: `${350 - 10}px`, top: `${220 - 50}px`, who: ["Ada"] },
    { left: `${350 - 10}px`, top: `${270 - 50}px`, who: ["Grace"] },
  ]
);

// Distinct closed-dialog desk array rows also anchor separately at each row's position.
say([P("1", "Ada", 'links[_key=="l1"].url'), P("2", "Grace", 'links[_key=="l2"].url')]);
await wait(40);
assert.equal(fieldStacks().length, 2, "two distinct closed-dialog rows draw separate stacks");
assert.deepEqual(
  fieldStacks().map((s) => ({ left: s.style.left, top: s.style.top })),
  [
    { left: `${360 - 10}px`, top: `${330 - 50}px` },
    { left: `${360 - 10}px`, top: `${375 - 50}px` },
  ]
);

// Dotted composite subfields without `[` draw distinct stacks instead of falling back to the outer field.
say([P("1", "Ada", "meta.label"), P("2", "Grace", "meta.slug")]);
await wait(40);
assert.deepEqual(
  fieldStacks().map((s) => ({
    left: s.style.left,
    top: s.style.top,
    who: [...s.querySelectorAll(".p-avatar")].map((a) => a.title),
  })),
  [
    { left: `${330 - 10}px`, top: `${210 - 50}px`, who: ["Ada"] },
    { left: `${330 - 10}px`, top: `${250 - 50}px`, who: ["Grace"] },
  ],
  "dotted composite subfields render at their own subfield coordinates"
);

// Nested `<details>`: closed outer `<details>` wins over open inner `<details>`,
// and opening/closing `<details>` redraws live without `data-desk-others` changing.
say([P("1", "Ada", "nested.val")]);
await wait(40);
assert.equal(fieldStack().style.left, `${345 - 10}px`, "anchored on closed outer <details>");
assert.equal(fieldStack().style.top, `${215 - 50}px`);
$("outer-det").setAttribute("open", "");
await wait(40);
assert.equal(fieldStack().style.left, `${325 - 10}px`, "opening outer <details> moves stack to revealed subfield");
assert.equal(fieldStack().style.top, `${290 - 50}px`);
$("inner-det").removeAttribute("open");
await wait(40);
assert.equal(fieldStack().style.left, `${335 - 10}px`, "closing inner <details> anchors to inner <details> itself");
assert.equal(fieldStack().style.top, `${255 - 50}px`);
$("inner-det").setAttribute("open", "");
$("outer-det").removeAttribute("open");

// Inactive object tab (`[data-group][hidden]`) and localized `[role="tabpanel"][hidden]`
// anchor on their visible tab button (no false `"above"` hint from a 0x0 hidden box),
// and switching tabs redraws live to move presence onto the revealed field.
say([P("1", "Ada", "meta.seo")]);
await wait(40);
assert.equal(layer.querySelectorAll(".presence-hint").length, 0, "inactive object tab never creates a false above hint");
assert.equal(fieldStack().style.left, `${160 - 10}px`, "inactive object tab anchors on its visible tab button");
assert.equal(fieldStack().style.top, `${202 - 50}px`);
$("tab-meta-gen").setAttribute("aria-selected", "false");
$("tab-meta-seo").setAttribute("aria-selected", "true");
$("sub-meta-seo").hidden = false;
await wait(40);
assert.equal(fieldStack().style.left, `${330 - 10}px`, "selecting object tab moves stack onto revealed subfield");
assert.equal(fieldStack().style.top, `${290 - 50}px`);
$("sub-meta-seo").hidden = true;
$("tab-meta-seo").setAttribute("aria-selected", "false");
$("tab-meta-gen").setAttribute("aria-selected", "true");
say([P("1", "Ada", "blurb.nb")]);
await wait(40);
assert.equal(layer.querySelectorAll(".presence-hint").length, 0, "inactive tabpanel creates no false above hint");
assert.equal(fieldStack().style.left, `${120 - 10}px`, "inactive tabpanel anchors on its [role=tab] button");
$("blurb-panel-nb").hidden = false;
await wait(40);
assert.equal(fieldStack().style.left, `${330 - 10}px`, "revealing tabpanel moves stack onto the input");
$("blurb-panel-nb").hidden = true;

// Collapsed `<fieldset data-collapsible>` anchors on the fieldset (ignoring hidden
// field actions inside) and redraws live when `aria-expanded` toggles.
say([P("1", "Ada", "seoTitle")]);
await wait(40);
assert.equal(fieldStack().style.left, `${380 - 10}px`, "collapsed fieldset ignores hidden inner actions button");
assert.equal(fieldStack().style.top, `${170 - 50}px`);
$("fold-seo-toggle").setAttribute("aria-expanded", "true");
await wait(40);
assert.equal(fieldStack().style.left, `${350 - 4 - 10}px`, "expanding fieldset moves stack next to field actions");
assert.equal(fieldStack().style.top, `${205 - 50}px`);
$("fold-seo-toggle").setAttribute("aria-expanded", "false");

// Open `<dialog>`: presence renders into a dialog-local top-layer overlay scoped to
// the dialog's own scroller (not misclassified against the pane's scroller), updates
// reused dialog hint scroll targets, and removes the dialog layer on close or clear.
say([P("1", "Ada", 'links[_key=="l1"].url'), P("2", "Grace", 'links[_key=="l1"].note')]);
await wait(40);
assert.equal(doc.querySelector("[data-desk-presence-dialog-layer]"), null, "closed dialog creates no dialog layer");
assert.equal(fieldStacks().length, 1, "both users inside closed dialog merge on the row");
assert.deepEqual([...fieldStack().querySelectorAll(".p-avatar")].map((a) => a.title), ["Ada", "Grace"]);

$("link-0-dialog").setAttribute("open", "");
await wait(40);
const dlgLayer = $("link-0-dialog").querySelector("[data-desk-presence-dialog-layer]");
assert.ok(dlgLayer, "opening dialog renders a dialog-local presence layer");
assert.equal(layer.childNodes.length, 0, "pane layer clears when all presence moved inside open dialog");
const dlgStack = dlgLayer.querySelector(":scope > .p-avatars");
assert.ok(dlgStack, "in-view dialog field is not misclassified as below the background pane scroller");
assert.equal(dlgStack.style.left, `${420 - 100}px`);
assert.equal(dlgStack.style.top, `${600 - 520}px`);
assert.deepEqual([...dlgStack.querySelectorAll(".p-avatar")].map((a) => a.title), ["Ada"]);

const dlgBelow = dlgLayer.querySelector(".presence-hint.below");
assert.ok(dlgBelow, "field below the dialog scroller gets a below hint inside the dialog layer");
assert.equal(dlgBelow.querySelector(".p-avatar").title, "Grace");
assert.equal(dlgBelow.style.left, `${(120 + 440) / 2 - 100}px`);
assert.equal(dlgBelow.style.top, `${760 - 8 - 520}px`);
scrolled.length = 0;
dlgBelow.click();
assert.deepEqual(scrolled, [["link-0-note-sub", { block: "center" }]]);

// Moving between two below-scroller fields inside the open dialog reuses the hint and updates its target.
say([P("1", "Ada", 'links[_key=="l1"].url'), P("2", "Grace", 'links[_key=="l1"].extra')]);
await wait(40);
assert.equal(dlgLayer.querySelector(".presence-hint.below"), dlgBelow, "dialog hint reused when signature unchanged");
scrolled.length = 0;
dlgBelow.click();
assert.deepEqual(scrolled, [["link-0-extra-sub", { block: "center" }]]);

// Collaborator updates inside the dialog preserve keyboard focus on a focused hint button
// when another collaborator enters/leaves a visible field or joins the same hint.
say([P("2", "Grace", 'links[_key=="l1"].note')]);
await wait(40);
const focusedHint = dlgLayer.querySelector(".presence-hint.below");
let hintBlurs = 0;
focusedHint.addEventListener("blur", () => { hintBlurs++; });
focusedHint.focus();
assert.equal(doc.activeElement, focusedHint);
say([P("1", "Ada", 'links[_key=="l1"].url'), P("2", "Grace", 'links[_key=="l1"].note')]);
await wait(40);
assert.equal(dlgLayer.querySelector(".presence-hint.below"), focusedHint, "focused dialog hint reused in place");
assert.equal(doc.activeElement, focusedHint, "collaborator entering visible field does not steal hint focus");
assert.equal(hintBlurs, 0, "reused focused hint emits no spurious blur");
say([P("1", "Ada", 'links[_key=="l1"].url'), P("2", "Grace", 'links[_key=="l1"].note'), P("3", "Alan", 'links[_key=="l1"].extra')]);
await wait(40);
assert.equal(dlgLayer.querySelector(".presence-hint.below"), focusedHint, "hint reused when another collaborator joins it");
assert.equal(doc.activeElement, focusedHint, "focus stays on hint when its avatar stack updates");

// Closing the dialog redraws live, removes the stale dialog layer, and moves presence back to the row.
$("link-0-dialog").removeAttribute("open");
await wait(40);
assert.equal(doc.querySelector("[data-desk-presence-dialog-layer]"), null, "closing dialog removes stale dialog layer");
assert.equal(fieldStacks().length, 1, "presence returns to the closed dialog's row in pane layer");
assert.equal(fieldStack().style.left, `${360 - 10}px`);
assert.equal(fieldStack().style.top, `${330 - 50}px`);

// Clearing `data-desk-others` while a dialog is open also removes the dialog layer.
$("link-0-dialog").setAttribute("open", "");
await wait(40);
assert.ok(doc.querySelector("[data-desk-presence-dialog-layer]"), "re-opened dialog creates its layer again");
say([]);
await wait(40);
assert.equal(doc.querySelector("[data-desk-presence-dialog-layer]"), null, "clearing others removes dialog layer");
$("link-0-dialog").removeAttribute("open");

// A name is text: markup in it is never drawn.
say([P("1", '<img src=x id="evil">', "title", "red;background:url(x)")]);
await wait(40);
assert.equal(doc.getElementById("evil"), null, "a name is drawn as text");
assert.equal(fieldStack().querySelector(".p-avatar").title, '<img src=x id="evil">');

// Nobody else in a field: the layer is empty. A broken list is no list.
say([]);
await wait(40);
assert.equal(layer.childNodes.length, 0);
say([P("1", "Ada", "title")]);
await wait(40);
pane.setAttribute("data-desk-others", "{not json");
await wait(40);
assert.equal(layer.childNodes.length, 0, "unreadable data draws nothing");

window.close();

// Real Chromium regression: Barkpark's shipped phoenix_live_view.js DOMPatch
// running a presence-only patch while a hint button inside an open `<dialog>`
// has keyboard focus keeps the dialog open, preserves the client-only dialog
// layer and exact hint button node (`===`), keeps `document.activeElement` on
// that exact button, and emits zero `blur` and zero `focusout` events.
function findChrome() {
  if (process.env.BP_CHROME && existsSync(process.env.BP_CHROME)) return process.env.BP_CHROME;
  const appBin = "Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing";
  for (const root of [
    join(homedir(), "Library/Caches/ms-playwright"),
    join(homedir(), ".cache/ms-playwright"),
    join(homedir(), ".cache/puppeteer"),
  ]) {
    if (!existsSync(root)) continue;
    const stack = [root];
    while (stack.length) {
      const dir = stack.pop();
      for (const entry of readdirSync(dir, { withFileTypes: true })) {
        const p = join(dir, entry.name);
        if (entry.isDirectory()) {
          if (existsSync(join(p, appBin))) return join(p, appBin);
          stack.push(p);
        } else if (
          entry.name === "chrome-headless-shell" ||
          (entry.name === "Chromium" && p.includes("Chromium.app"))
        ) {
          return p;
        }
      }
    }
  }
  for (const p of [
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/usr/bin/google-chrome",
    "/usr/bin/chromium",
    "/usr/bin/chromium-browser",
  ]) {
    if (existsSync(p)) return p;
  }
  return null;
}

async function verifyDialogFocusAcrossLiveViewDOMPatch() {
  const chrome = findChrome();
  assert.ok(chrome, "Chromium executable required for LiveView DOMPatch dialog focus test (set BP_CHROME)");

  const assetsDir = join(dirname(fileURLToPath(import.meta.url)), "../../priv/static/assets");
  const liveViewJs = readFileSync(join(assetsDir, "phoenix_live_view.js"), "utf8");
  const presenceJs = readFileSync(join(assetsDir, "bp-desk-presence.js"), "utf8");
  const htmlAttr = (s) => s.replace(/&/g, "&amp;").replace(/"/g, "&quot;");

  const initialOthers = JSON.stringify([P("2", "Grace", 'links[_key=="a"].note')]);
  const nextOthers = JSON.stringify([
    P("1", "Ada", 'links[_key=="a"].url', "#e5484d"),
    P("2", "Grace", 'links[_key=="a"].note'),
  ]);
  const thirdOthers = JSON.stringify([
    P("1", "Ada", 'links[_key=="a"].url', "#e5484d"),
    P("2", "Grace", 'links[_key=="a"].note'),
    P("3", "Alan", 'links[_key=="a"].extra', "#12a594"),
  ]);

  const collidingRowHtml =
    `<li class="bp-array-row dk-array-row" id="bp-item-links-k-a-dialog-presence-layer" ` +
    `data-row-key="a-dialog-presence-layer" data-item-path="links[_key==&quot;a-dialog-presence-layer&quot;]">` +
    `<input type="hidden" name="doc[links][1]._key" value="a-dialog-presence-layer" />` +
    `<span>Colliding row</span></li>`;

  const s0 = `<div id="desk-panes"><section id="desk-pane-2-doc" data-pane="doc:post-03" data-pane-editing data-desk-others="`;
  const s1 = `">
    <div id="desk-pane-2-presence" class="dk-presence-layer" phx-update="ignore" data-desk-presence-layer></div>
    <div id="scroller" style="height: 300px; overflow-y: auto;">
      <form id="editor-form">
        <div class="editor-field field" id="f-links">
          <ol class="bp-array-rows">
            <li class="bp-array-row dk-array-row" id="bp-item-links-k-a" data-row-key="a" data-item-path="links[_key==&quot;a&quot;]">
              <dialog id="bp-item-links-k-a-dialog" class="dk-item-dialog" data-desk-item-dialog phx-mounted="[[&quot;ignore_attrs&quot;,{&quot;attrs&quot;:[&quot;open&quot;]}]]" style="width: 400px; height: 220px; padding: 0; position: fixed; top: 40px; left: 40px;">
                <header class="dk-item-head" style="height: 30px;">Head</header>
                <div id="link-0-body" class="dk-item-body" style="height: 180px; overflow-y: auto;">
                  <input type="hidden" name="doc[links][0]._key" value="a" />
                  <div class="bp-subfield" id="link-0-url-sub" style="height: 60px;">
                    <input type="text" id="links[_key==&quot;a&quot;].url" name="doc[links][0].url" />
                  </div>
                  <div style="height: 400px;">spacer</div>
                  <div class="bp-subfield" id="link-0-note-sub" style="height: 60px;">
                    <input type="text" id="links[_key==&quot;a&quot;].note" name="doc[links][0].note" />
                  </div>
                  <div class="bp-subfield" id="link-0-extra-sub" style="height: 60px;">
                    <input type="text" id="links[_key==&quot;a&quot;].extra" name="doc[links][0].extra" />
                  </div>
                </div>`;
  const s2 = `</dialog>
            </li>`;
  const s3 = `</ol>
        </div>
      </form>
    </div>
  </section></div>`;

  const html = `<!doctype html><html><head><style>
.dk-presence-layer { position: absolute; inset: 0; pointer-events: none; }
.presence-hint { position: absolute; pointer-events: auto; }
dialog[open] { display: flex; flex-direction: column; }
</style></head><body>
<div id="phx-root" data-phx-session="s" data-phx-static="st" data-phx-main>${s0}${htmlAttr(initialOthers)}${s1}${s2}${s3}</div>
<pre id="out">pending</pre>
<script src="/phoenix_live_view.js"></script>
<script src="/bp-desk-presence.js"></script>
<script>
(async () => {
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  try {
    let diffHandler = null;
    let resolveJoined;
    const joined = new Promise((r) => { resolveJoined = r; });
    class FakeChannel {
      constructor() { this.state = "joined"; }
      on(ev, cb) { if (ev === "diff") diffHandler = cb; }
      onError() {}
      onClose() {}
      join() {
        return {
          receive(status, cb) {
            if (status === "ok") {
              setTimeout(() => {
                cb({
                  rendered: {
                    s: [${JSON.stringify(s0)}, ${JSON.stringify(s1)}, ${JSON.stringify(s2)}, ${JSON.stringify(s3)}],
                    0: ${JSON.stringify(htmlAttr(initialOthers))},
                    1: "",
                    2: ""
                  },
                  liveview_version: "1.1.0"
                });
                resolveJoined();
              }, 0);
            }
            return this;
          }
        };
      }
      push() { return { receive() { return this; } }; }
      leave() {}
    }
    class FakeSocket {
      constructor() { this._connected = false; }
      connect() {}
      onOpen(cb) { this._connected = true; cb(); }
      onError() {}
      onClose() {}
      onMessage() {}
      isConnected() { return this._connected; }
      channel() { return new FakeChannel(); }
      protocol() { return "ws"; }
      endPointURL() { return "ws://localhost/live"; }
    }
    const liveSocket = new LiveView.LiveSocket("/live", FakeSocket, {
      dom: { onBeforeElUpdated: () => {} }
    });
    liveSocket.connect();
    await joined;

    const dlg = document.getElementById("bp-item-links-k-a-dialog");
    dlg.showModal();
    await wait(50);
    window.BarkparkDeskPresence.draw();

    const layerBefore = dlg.querySelector("[data-desk-presence-dialog-layer]");
    const hintBefore = layerBefore && layerBefore.querySelector(".presence-hint.below");
    let blurs = 0;
    let focusouts = 0;
    hintBefore.addEventListener("blur", () => { blurs++; });
    hintBefore.addEventListener("focusout", () => { focusouts++; });
    hintBefore.focus();
    const activeBeforeIsHint = document.activeElement === hintBefore;
    const layerId = layerBefore && layerBefore.id;

    // Presence-only LiveView DOMPatch (another collaborator enters a visible field in the dialog).
    diffHandler({ 0: ${JSON.stringify(htmlAttr(nextOthers))} });
    const immediateAfterPatch = {
      dialogOpen: dlg.open,
      sameLayer: dlg.querySelector("[data-desk-presence-dialog-layer]") === layerBefore,
      sameHint: layerBefore.querySelector(".presence-hint.below") === hintBefore,
      activeIsOriginalHint: document.activeElement === hintBefore,
      activeTag: document.activeElement && document.activeElement.tagName,
      blurs,
      focusouts
    };

    await wait(50);
    window.BarkparkDeskPresence.draw();
    const afterRedraw = {
      dialogOpen: dlg.open,
      sameLayer: dlg.querySelector("[data-desk-presence-dialog-layer]") === layerBefore,
      sameHint: layerBefore.querySelector(".presence-hint.below") === hintBefore,
      activeIsOriginalHint: document.activeElement === hintBefore,
      fieldAvatars: [...layerBefore.querySelectorAll(":scope > .p-avatars .p-avatar")].map((a) => a.title),
      blurs,
      focusouts
    };

    // Second LiveView DOMPatch: another collaborator joins the focused hint AND
    // the server appends a new sibling element inside the open dialog.
    diffHandler({ 0: ${JSON.stringify(htmlAttr(thirdOthers))}, 1: "<div class=\\"server-footer\\">Saved</div>" });
    await wait(50);
    window.BarkparkDeskPresence.draw();
    const afterSiblingPatch = {
      dialogOpen: dlg.open,
      sameLayer: dlg.querySelector("[data-desk-presence-dialog-layer]") === layerBefore,
      sameHint: layerBefore.querySelector(".presence-hint.below") === hintBefore,
      activeIsOriginalHint: document.activeElement === hintBefore,
      hintAvatars: [...hintBefore.querySelectorAll(".p-avatar")].map((a) => a.title),
      hasFooter: !!dlg.querySelector(".server-footer"),
      blurs,
      focusouts
    };

    // Third LiveView DOMPatch: append an array row whose user-controlled _key is
    // "a-dialog-presence-layer" (producing server id "bp-item-links-k-a-dialog-presence-layer"),
    // then remove it in a subsequent diff. The overlay ID must live in a disjoint
    // namespace so the row does not collide with the overlay and deletes cleanly.
    diffHandler({ 2: ${JSON.stringify(collidingRowHtml)} });
    await wait(50);
    window.BarkparkDeskPresence.draw();
    const afterAppendCollidingRow = {
      rowPresent: !!document.querySelector('li[data-row-key="a-dialog-presence-layer"]'),
      uniqueRowIdCount: document.querySelectorAll('[id="bp-item-links-k-a-dialog-presence-layer"]').length,
      sameLayer: dlg.querySelector("[data-desk-presence-dialog-layer]") === layerBefore,
      activeIsOriginalHint: document.activeElement === hintBefore,
      blurs,
      focusouts
    };

    diffHandler({ 2: "" });
    await wait(50);
    window.BarkparkDeskPresence.draw();
    const afterRemoveCollidingRow = {
      rowPresent: !!document.querySelector('li[data-row-key="a-dialog-presence-layer"]'),
      rowByIdPresent: !!document.getElementById("bp-item-links-k-a-dialog-presence-layer"),
      dialogOpen: dlg.open,
      sameLayer: dlg.querySelector("[data-desk-presence-dialog-layer]") === layerBefore,
      sameHint: layerBefore.querySelector(".presence-hint.below") === hintBefore,
      activeIsOriginalHint: document.activeElement === hintBefore,
      blurs,
      focusouts
    };

    dlg.close();
    await wait(50);
    window.BarkparkDeskPresence.draw();
    const closedCleaned = dlg.querySelector("[data-desk-presence-dialog-layer]") === null;

    document.getElementById("out").textContent = "BP_RESULT=" + JSON.stringify({
      activeBeforeIsHint,
      layerId,
      immediateAfterPatch,
      afterRedraw,
      afterSiblingPatch,
      afterAppendCollidingRow,
      afterRemoveCollidingRow,
      closedCleaned
    });
  } catch (e) {
    document.getElementById("out").textContent = "BP_ERROR=" + (e && e.stack ? e.stack : String(e));
  }
})();
</script></body></html>`;

  const server = http.createServer((req, res) => {
    if (req.url === "/phoenix_live_view.js") {
      res.writeHead(200, { "content-type": "application/javascript" });
      res.end(liveViewJs);
    } else if (req.url === "/bp-desk-presence.js") {
      res.writeHead(200, { "content-type": "application/javascript" });
      res.end(presenceJs);
    } else {
      res.writeHead(200, { "content-type": "text/html" });
      res.end(html);
    }
  });

  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  let domOut;
  try {
    const { port } = server.address();
    domOut = await new Promise((resolve, reject) => {
      execFile(
        chrome,
        [
          "--headless",
          "--disable-gpu",
          "--no-sandbox",
          "--virtual-time-budget=3000",
          "--dump-dom",
          `http://127.0.0.1:${port}/`,
        ],
        { encoding: "utf8", maxBuffer: 16 * 1024 * 1024 },
        (err, stdout, stderr) => {
          if (err) reject(new Error(`${err.message}\n${stderr || ""}`));
          else resolve(stdout);
        }
      );
    });
  } finally {
    await new Promise((resolve) => server.close(resolve));
  }

  const match = domOut.match(/<pre id="out">BP_RESULT=(\{.*?\})<\/pre>/s);
  if (!match) {
    const errMatch = domOut.match(/<pre id="out">(.*?)<\/pre>/s);
    assert.fail(`Chromium DOMPatch test failed: ${errMatch ? errMatch[1] : domOut.slice(0, 500)}`);
  }
  const result = JSON.parse(
    match[1]
      .replaceAll("&quot;", '"')
      .replaceAll("&lt;", "<")
      .replaceAll("&gt;", ">")
      .replaceAll("&amp;", "&")
  );

  assert.equal(result.activeBeforeIsHint, true, "dialog hint button receives focus before LiveView patch");
  assert.match(result.layerId, /^bp-desk-presence-dialog-layer-\d+$/, "dialog overlay ID uses disjoint client namespace");
  assert.equal(result.immediateAfterPatch.dialogOpen, true, "dialog stays open across LiveView DOMPatch");
  assert.equal(result.immediateAfterPatch.sameLayer, true, "dialogLayer node survives LiveView DOMPatch");
  assert.equal(result.immediateAfterPatch.sameHint, true, "focused hint button node survives LiveView DOMPatch");
  assert.equal(
    result.immediateAfterPatch.activeIsOriginalHint,
    true,
    `document.activeElement stays exact original hint button across DOMPatch (got ${result.immediateAfterPatch.activeTag})`
  );
  assert.equal(result.immediateAfterPatch.blurs, 0, "zero blur events fire during LiveView DOMPatch");
  assert.equal(result.immediateAfterPatch.focusouts, 0, "zero focusout events fire during LiveView DOMPatch");

  assert.equal(result.afterRedraw.dialogOpen, true, "dialog stays open after presence redraw");
  assert.equal(result.afterRedraw.sameLayer, true, "same dialogLayer node reused after redraw");
  assert.equal(result.afterRedraw.sameHint, true, "same hint button node reused after redraw");
  assert.equal(result.afterRedraw.activeIsOriginalHint, true, "document.activeElement stays exact original hint button after redraw");
  assert.deepEqual(result.afterRedraw.fieldAvatars, ["Ada"], "new visible field collaborator renders in dialog layer");
  assert.equal(result.afterRedraw.blurs, 0, "zero blur events after redraw");
  assert.equal(result.afterRedraw.focusouts, 0, "zero focusout events after redraw");

  assert.equal(result.afterSiblingPatch.dialogOpen, true, "dialog stays open when server adds a sibling node");
  assert.equal(result.afterSiblingPatch.sameLayer, true, "dialogLayer preserved even when server appends a sibling div");
  assert.equal(result.afterSiblingPatch.sameHint, true, "focused hint button preserved across sibling-adding DOMPatch");
  assert.equal(result.afterSiblingPatch.activeIsOriginalHint, true, "focus stays on exact original hint button across sibling patch");
  assert.deepEqual(result.afterSiblingPatch.hintAvatars, ["Grace", "Alan"], "focused hint updates its avatar stack in place");
  assert.equal(result.afterSiblingPatch.hasFooter, true, "server-added dialog sibling renders normally");
  assert.equal(result.afterSiblingPatch.blurs, 0, "zero blur events across second LiveView DOMPatch");
  assert.equal(result.afterSiblingPatch.focusouts, 0, "zero focusout events across second LiveView DOMPatch");

  assert.equal(result.afterAppendCollidingRow.rowPresent, true, "appended row with _key=a-dialog-presence-layer renders");
  assert.equal(result.afterAppendCollidingRow.uniqueRowIdCount, 1, "server row id does not collide with dialog overlay id");
  assert.equal(result.afterAppendCollidingRow.sameLayer, true, "dialogLayer stays intact when row appends");
  assert.equal(result.afterAppendCollidingRow.activeIsOriginalHint, true, "hint stays focused when row appends");
  assert.equal(result.afterAppendCollidingRow.blurs, 0, "zero blur events when row appends");
  assert.equal(result.afterAppendCollidingRow.focusouts, 0, "zero focusout events when row appends");

  assert.equal(result.afterRemoveCollidingRow.rowPresent, false, "deleted row with _key=a-dialog-presence-layer is removed from DOM");
  assert.equal(result.afterRemoveCollidingRow.rowByIdPresent, false, "no element with deleted row id remains in DOM");
  assert.equal(result.afterRemoveCollidingRow.dialogOpen, true, "dialog stays open when sibling row is removed");
  assert.equal(result.afterRemoveCollidingRow.sameLayer, true, "dialogLayer stays intact when sibling row is removed");
  assert.equal(result.afterRemoveCollidingRow.sameHint, true, "focused hint button stays intact when sibling row is removed");
  assert.equal(result.afterRemoveCollidingRow.activeIsOriginalHint, true, "focus stays on exact original hint button when sibling row is removed");
  assert.equal(result.afterRemoveCollidingRow.blurs, 0, "zero blur events when sibling row is removed");
  assert.equal(result.afterRemoveCollidingRow.focusouts, 0, "zero focusout events when sibling row is removed");
  assert.equal(result.closedCleaned, true, "closing dialog cleans up the dialog presence layer");
}

const rig = tally();
await rig.checkAsync("desk presence hints retain dialog focus across LiveView patches", verifyDialogFocusAcrossLiveViewDOMPatch);
exitRig(rig.passes, rig.failures);
