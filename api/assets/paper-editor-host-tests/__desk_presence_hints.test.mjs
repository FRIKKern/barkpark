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
//   distinct array rows anchor to their rendered subfield/row (by `_key`), not
//   the outer array container;
// - one avatar per person, at most 3, a counter of the rest first;
// - names are text, never markup; a list that changes nothing draws nothing.
//
// Runs the TRACKED static asset api/priv/static/assets/bp-desk-presence.js
// under jsdom. jsdom lays nothing out: each box is given its rectangle.
//
// Run: node ../paper-editor-host-tests/__desk_presence_hints.test.mjs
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
              <input type="hidden" name="doc[links][0]._key" value="l1" />
              <div class="bp-subfield" id="link-0-url-sub">
                <input type="text" id='links[_key=="l1"].url' name="doc[links][0].url" />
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
  ["f-bare", { top: 430, bottom: 490, left: 0, right: 400 }],
  ["bare-0-val", { top: 440, bottom: 460, left: 20, right: 340 }],
  ["bare-1-val", { top: 465, bottom: 485, left: 20, right: 340 }],
  ["f-body", { top: 900, bottom: 1200, left: 0, right: 400 }],
]);
window.Element.prototype.getBoundingClientRect = function () {
  const r = rects.get(this.id) || {};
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
$("link-0-dialog").removeAttribute("open");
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

console.log("desk presence hints: ok");
window.close();
