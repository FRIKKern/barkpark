// __desk_comments.test.mjs: the browser half of a desk field's comments
// (bp-desk-comments.js, `Desk.FieldComments`).
//
// Preserves unsent per-field drafts scoped per document (`identity` + "\0" +
// fieldName) when dismissing or switching between fields, clears only the
// posted field's draft on `phx:desk:comment-posted`, never resurrects a
// cleared draft, and opens/anchors cleanly for both 0-comment `.comment-add`
// and 1+-comment `.comment-count[popovertarget]` buttons.
//
// Runs the TRACKED static asset api/priv/static/assets/bp-desk-comments.js
// under jsdom.
//
// Run: node ../paper-editor-host-tests/__desk_comments.test.mjs
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { JSDOM } from "./jsdom.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const API = path.join(__dirname, "../..");
const ASSETS = path.join(API, "priv/static/assets");
const PHOENIX_SRC = fs.readFileSync(path.join(ASSETS, "phoenix.js"), "utf8");
const LIVE_VIEW_SRC = fs.readFileSync(path.join(ASSETS, "phoenix_live_view.js"), "utf8");
const FIELD_ACTIONS_SRC = fs.readFileSync(path.join(ASSETS, "bp-desk-field-actions.js"), "utf8");
const COMMENTS_SRC = fs.readFileSync(path.join(ASSETS, "bp-desk-comments.js"), "utf8");
const FIELD_COMMENTS_EX = fs.readFileSync(
  path.join(API, "lib/barkpark_web/live/studio/desk/field_comments.ex"),
  "utf8"
);
const composerTextareaMatch = FIELD_COMMENTS_EX.match(
  /def composer\(assigns\)[\s\S]*?<textarea([\s\S]*?)><\/textarea>/
);
assert.ok(composerTextareaMatch, "FieldComments.composer/1 renders a textarea");
const composerTextareaTemplate = composerTextareaMatch[1];
const templateHasTextareaId = /id=\{"#\{@id\}-message"\}/.test(composerTextareaTemplate);
const templateHasPhxIgnore = /phx-update="ignore"/.test(composerTextareaTemplate);
const templateHasReadonly = /\breadonly\b/.test(composerTextareaTemplate);

const dom = new JSDOM("<!doctype html><html><head></head><body></body></html>", {
  pretendToBeVisual: true,
  runScripts: "outside-only",
  url: "http://localhost/w/acme/p/web/d/production/studio/_desk/post;post-1",
});
const { window } = dom;
globalThis.window = window;
globalThis.document = window.document;

window.eval(PHOENIX_SRC);
const instrumentedLiveView = LIVE_VIEW_SRC.replace(
  ",ot=dn;",
  ",ot=dn;window.__bpShippedMorphdom=ot;"
);
assert.notEqual(
  instrumentedLiveView,
  LIVE_VIEW_SRC,
  "shipped LiveView bundle exposes vendored morphdom for DOMPatch tests"
);
window.eval(instrumentedLiveView);
const morphdom = window.__bpShippedMorphdom;
assert.equal(typeof morphdom, "function");

// jsdom has no popover: track open state on the element.
window.HTMLElement.prototype.showPopover = function () {
  this.setAttribute("data-open", "");
};
window.HTMLElement.prototype.hidePopover = function () {
  this.removeAttribute("data-open");
};
const origMatches = window.Element.prototype.matches;
window.Element.prototype.matches = function (selector) {
  if (selector === ":popover-open") return this.hasAttribute("data-open");
  return origMatches.call(this, selector);
};

const rafQueue = [];
window.requestAnimationFrame = (cb) => {
  rafQueue.push(cb);
  return rafQueue.length;
};
const flushRaf = () => {
  while (rafQueue.length) rafQueue.shift()();
};

await import("../../priv/static/assets/bp-desk-comments.js");

function composerMarkup(identity) {
  const idAttr = templateHasTextareaId ? ` id="field-comment-composer-message"` : "";
  const readonlyAttr = templateHasReadonly ? ` readonly` : "";
  const ignoreAttr = templateHasPhxIgnore ? ` phx-update="ignore"` : "";
  return (
    `<div id="field-comment-composer" popover class="dk-comment-popover" data-desk-comment-composer>` +
    `<form phx-submit="desk-comment-post" class="dk-composer" data-desk-label="Add comment to %{field}">` +
    `<input type="hidden" name="_bp_doc" value="${identity}" data-desk-comment-identity />` +
    `<input type="hidden" name="field" value="" data-desk-comment-for />` +
    `<textarea${idAttr} name="message" rows="1" aria-label="Add comment"${readonlyAttr}${ignoreAttr}></textarea>` +
    `<button type="submit" class="icon-btn" aria-label="Send comment"></button>` +
    `</form>` +
    `</div>`
  );
}

document.body.innerHTML =
  `<div class="field"><div class="field-comments">` +
  `<button type="button" id="field-comments-title-button" class="icon-btn comment-add" popovertarget="field-comment-composer" data-desk-comment-field="title" data-desk-comment-title="Title"><svg></svg></button>` +
  `</div></div>` +
  `<div class="field"><div class="field-comments">` +
  `<button type="button" id="field-comments-excerpt-button" class="icon-btn comment-add" popovertarget="field-comment-composer" data-desk-comment-field="excerpt" data-desk-comment-title="Excerpt"><svg></svg></button>` +
  `</div></div>` +
  `<div class="field"><div class="field-comments" data-has>` +
  `<button type="button" id="field-comments-body-button" class="comment-count" popovertarget="field-comment-composer" data-desk-comment-field="body" data-desk-comment-title="Body"><svg></svg>2</button>` +
  `</div></div>` +
  composerMarkup("doc-a");

let composer = document.getElementById("field-comment-composer");
let identityInput = composer.querySelector("[data-desk-comment-identity]");
let fieldInput = composer.querySelector("[data-desk-comment-for]");
let textarea = composer.querySelector("textarea");
const titleBtn = document.getElementById("field-comments-title-button");
const excerptBtn = document.getElementById("field-comments-excerpt-button");
const bodyBtn = document.getElementById("field-comments-body-button");

function replaceComposer(identity) {
  const tpl = document.createElement("template");
  tpl.innerHTML = composerMarkup(identity);
  const fresh = tpl.content.firstElementChild;
  composer.replaceWith(fresh);
  composer = fresh;
  identityInput = composer.querySelector("[data-desk-comment-identity]");
  fieldInput = composer.querySelector("[data-desk-comment-for]");
  textarea = composer.querySelector("textarea");
}

// Applies an in-place LiveView DOMPatch to #field-comment-composer using the
// repo's bundled morphdom under LiveView's rules:
// - `id` + `phx-update="ignore"` skips patching the element (preserving value,
//   aria-label, placeholder across patches even when unfocused).
// - Focused non-hidden form controls keep their value across patches.
// - `[data-desk-comment-for]` keeps its client-written `value` (LiveView's
//   `phx-mounted={JS.ignore_attributes(["value"])}`).
// - Unfocused non-ignored `<textarea>` is reset to the server's `""`.
// - `[data-desk-comment-identity]` updates both its `value` attr and `.value`.
function patchComposerLiveView(identity) {
  const focused = document.activeElement;
  const tpl = document.createElement("template");
  tpl.innerHTML = composerMarkup(identity);
  const next = tpl.content.firstElementChild;
  const wasOpen = composer.hasAttribute("data-open");
  if (wasOpen) next.setAttribute("data-open", "");
  morphdom(composer, next, {
    getNodeKey: (node) => node.id,
    onBeforeElUpdated: (fromEl, toEl) => {
      if (fromEl.id && fromEl.getAttribute("phx-update") === "ignore") {
        for (const { name, value } of [...toEl.attributes]) {
          if (name.startsWith("data-")) fromEl.setAttribute(name, value);
        }
        return false;
      }
      if (fromEl.hasAttribute("data-desk-comment-for")) {
        toEl.setAttribute("value", fromEl.getAttribute("value") || "");
        toEl.value = fromEl.value;
      }
      const isFormInput = /^(INPUT|TEXTAREA|SELECT)$/.test(fromEl.tagName);
      if (focused && fromEl.isSameNode(focused) && isFormInput && fromEl.type !== "hidden") {
        for (const { name, value } of [...toEl.attributes]) {
          if (name !== "value") fromEl.setAttribute(name, value);
        }
        for (const { name } of [...fromEl.attributes]) {
          if (name !== "value" && !toEl.hasAttribute(name)) fromEl.removeAttribute(name);
        }
        return false;
      }
      return true;
    },
  });
  composer = document.getElementById("field-comment-composer");
  identityInput = composer.querySelector("[data-desk-comment-identity]");
  fieldInput = composer.querySelector("[data-desk-comment-for]");
  textarea = composer.querySelector("textarea");
}

// Simulates clicking a popovertarget button: dispatch click (capture listener
// runs), then execute the browser's default popover toggle action.
function clickButton(target) {
  const button = target.closest("button");
  const event = new window.MouseEvent("click", { bubbles: true, cancelable: true });
  target.dispatchEvent(event);
  if (!event.defaultPrevented && button && button.hasAttribute("popovertarget")) {
    const pop = document.getElementById(button.getAttribute("popovertarget"));
    if (pop) {
      if (pop.matches(":popover-open")) pop.hidePopover();
      else pop.showPopover();
    }
  }
}

function typeDraft(value) {
  textarea.value = value;
  textarea.dispatchEvent(new window.Event("input", { bubbles: true }));
}

function dismissComposer() {
  if (composer.matches(":popover-open")) composer.hidePopover();
}

// 1. Type draft on Title -> dismiss composer -> open Excerpt ("") -> return to Title -> Title draft restored.
clickButton(titleBtn);
assert.equal(composer.matches(":popover-open"), true, "title click opens composer");
assert.equal(fieldInput.value, "title");
assert.equal(textarea.getAttribute("aria-label"), "Add comment to Title");
assert.equal(titleBtn.style.getPropertyValue("anchor-name"), "--dk-comment");
typeDraft("Draft on Title");

dismissComposer();
assert.equal(composer.matches(":popover-open"), false);

clickButton(excerptBtn);
assert.equal(composer.matches(":popover-open"), true, "excerpt click opens composer");
assert.equal(fieldInput.value, "excerpt");
assert.equal(textarea.value, "", "excerpt opens empty");
assert.equal(excerptBtn.style.getPropertyValue("anchor-name"), "--dk-comment");
assert.equal(titleBtn.style.getPropertyValue("anchor-name"), "", "only one anchor at a time");

dismissComposer();
clickButton(titleBtn);
assert.equal(fieldInput.value, "title");
assert.equal(textarea.value, "Draft on Title", "title draft restored after dismiss + switch");

// 2. Direct switch Title -> Excerpt (while popover open) -> type Excerpt draft -> switch back to Title -> both drafts preserved.
assert.equal(composer.matches(":popover-open"), true);
clickButton(excerptBtn);
assert.equal(composer.matches(":popover-open"), true, "direct switch keeps popover open for new field");
assert.equal(fieldInput.value, "excerpt");
assert.equal(textarea.value, "", "excerpt is still empty before typing");
typeDraft("Draft on Excerpt");

clickButton(titleBtn);
assert.equal(composer.matches(":popover-open"), true);
assert.equal(fieldInput.value, "title");
assert.equal(textarea.value, "Draft on Title", "title draft preserved across direct switch");

clickButton(excerptBtn);
assert.equal(composer.matches(":popover-open"), true);
assert.equal(fieldInput.value, "excerpt");
assert.equal(textarea.value, "Draft on Excerpt", "excerpt draft preserved across direct switch");

// 3. phx:desk:comment-posted for Excerpt clears Excerpt's draft while preserving Title's draft.
window.dispatchEvent(new window.CustomEvent("phx:desk:comment-posted", { detail: { field: "excerpt" } }));
assert.equal(textarea.value, "", "posted field clears active textarea");
assert.equal(composer.matches(":popover-open"), false, "posted event closes popover");
assert.equal(excerptBtn.style.getPropertyValue("anchor-name"), "", "anchor cleared after post");
flushRaf();
assert.equal(document.activeElement, excerptBtn, "focus moves to posted field's button");

clickButton(excerptBtn);
assert.equal(textarea.value, "", "posted field draft is cleared");
clickButton(titleBtn);
assert.equal(textarea.value, "Draft on Title", "other field's draft is preserved after post");

// 4. Switching document (identity value changes) isolates Title draft between Doc A and Doc B.
dismissComposer();
identityInput.setAttribute("value", "doc-b");
identityInput.value = "doc-b";

clickButton(titleBtn);
assert.equal(fieldInput.value, "title");
assert.equal(textarea.value, "", "Doc B title starts empty and does not inherit Doc A draft");
typeDraft("Doc B Title Draft");

dismissComposer();
identityInput.setAttribute("value", "doc-a");
identityInput.value = "doc-a";

clickButton(titleBtn);
assert.equal(textarea.value, "Draft on Title", "Doc A title draft is intact");

dismissComposer();
identityInput.setAttribute("value", "doc-b");
identityInput.value = "doc-b";

clickButton(titleBtn);
assert.equal(textarea.value, "Doc B Title Draft", "Doc B title draft is intact");

// 5. Clearing a draft back to "" and switching away does not resurrect the old draft.
typeDraft("");
clickButton(excerptBtn);
clickButton(titleBtn);
assert.equal(textarea.value, "", "cleared draft is not resurrected");

// 6. Clicking a .comment-count[popovertarget] button (including its inner SVG) opens/anchors composer cleanly.
dismissComposer();
clickButton(bodyBtn.querySelector("svg"));
assert.equal(composer.matches(":popover-open"), true, "comment-count[popovertarget] opens composer");
assert.equal(fieldInput.value, "body");
assert.equal(textarea.getAttribute("aria-label"), "Add comment to Body");
assert.equal(textarea.getAttribute("placeholder"), "Add comment to Body");
assert.equal(bodyBtn.style.getPropertyValue("anchor-name"), "--dk-comment");
typeDraft("Second comment draft");
clickButton(excerptBtn);
clickButton(bodyBtn);
assert.equal(textarea.value, "Second comment draft", "draft preserved on comment-count field");

// 7. P2: Replacing #field-comment-composer DOM on document switch preserves Doc A and Doc B drafts.
dismissComposer();
replaceComposer("doc-a");
clickButton(titleBtn);
assert.equal(textarea.value, "Draft on Title", "Doc A title draft is present before DOM replacement");
dismissComposer();

replaceComposer("doc-b");
assert.equal(fieldInput.value, "", "fresh composer starts with empty field");
assert.equal(textarea.value, "", "fresh composer starts with empty textarea");
clickButton(titleBtn);
assert.equal(textarea.value, "", "Doc B title starts empty after DOM replacement");
typeDraft("Doc B Title Draft");
dismissComposer();

replaceComposer("doc-a");
clickButton(titleBtn);
assert.equal(textarea.value, "Draft on Title", "Doc A title draft survives composer DOM replacement");
dismissComposer();

replaceComposer("doc-b");
clickButton(titleBtn);
assert.equal(textarea.value, "Doc B Title Draft", "Doc B title draft survives composer DOM replacement");

// 8. P2: In-place identity morph that resets textarea.value = "" preserves both documents' drafts.
dismissComposer();
identityInput.setAttribute("value", "doc-a");
identityInput.value = "doc-a";
textarea.value = "";
clickButton(titleBtn);
assert.equal(textarea.value, "Draft on Title", "Doc A title draft survives in-place morph with textarea reset");

dismissComposer();
identityInput.setAttribute("value", "doc-b");
identityInput.value = "doc-b";
textarea.value = "";
clickButton(titleBtn);
assert.equal(textarea.value, "Doc B Title Draft", "Doc B title draft survives in-place morph with textarea reset");

// Also when LiveView morphs identity and clears textarea while the popover is still open:
identityInput.setAttribute("value", "doc-a");
identityInput.value = "doc-a";
textarea.value = "";
clickButton(titleBtn);
assert.equal(composer.matches(":popover-open"), true, "title click opens composer on Doc A after open-popover morph");
assert.equal(textarea.value, "Draft on Title", "Doc A title draft loaded cleanly after open-popover morph");
dismissComposer();
replaceComposer("doc-b");
clickButton(titleBtn);
assert.equal(textarea.value, "Doc B Title Draft", "Doc B title draft was not erased by open-popover morph");

// 9. P3: Delayed phx:desk:comment-posted for Title does not disturb an open Excerpt composer.
dismissComposer();
replaceComposer("doc-a");
clickButton(titleBtn);
assert.equal(textarea.value, "Draft on Title");
clickButton(excerptBtn);
typeDraft("Draft on Excerpt");
textarea.focus();
assert.equal(composer.matches(":popover-open"), true);
assert.equal(excerptBtn.style.getPropertyValue("anchor-name"), "--dk-comment");
assert.equal(document.activeElement, textarea);

window.dispatchEvent(
  new window.CustomEvent("phx:desk:comment-posted", { detail: { field: "title", identity: "doc-a" } })
);
flushRaf();
assert.equal(composer.matches(":popover-open"), true, "delayed posted for Title keeps Excerpt popover open");
assert.equal(fieldInput.value, "excerpt", "delayed posted for Title keeps Excerpt field active");
assert.equal(textarea.value, "Draft on Excerpt", "delayed posted for Title preserves Excerpt textarea");
assert.equal(excerptBtn.style.getPropertyValue("anchor-name"), "--dk-comment", "delayed posted for Title keeps Excerpt anchor");
assert.equal(document.activeElement, textarea, "delayed posted for Title does not steal focus from Excerpt");

clickButton(titleBtn);
assert.equal(textarea.value, "", "reopening Title shows Title draft was cleared by delayed posted event");
clickButton(excerptBtn);
assert.equal(textarea.value, "Draft on Excerpt", "Excerpt draft remains intact after delayed Title post");

// 10. P3: Delayed phx:desk:comment-posted for Doc A Title does not disturb Doc B Title composer.
clickButton(titleBtn);
typeDraft("Doc A Pending Title");
dismissComposer();

replaceComposer("doc-b");
clickButton(titleBtn);
assert.equal(textarea.value, "Doc B Title Draft");
textarea.focus();
assert.equal(document.activeElement, textarea);

window.dispatchEvent(
  new window.CustomEvent("phx:desk:comment-posted", { detail: { field: "title", identity: "doc-a" } })
);
flushRaf();
assert.equal(composer.matches(":popover-open"), true, "delayed posted for Doc A keeps Doc B popover open");
assert.equal(textarea.value, "Doc B Title Draft", "delayed posted for Doc A leaves Doc B draft untouched");
assert.equal(titleBtn.style.getPropertyValue("anchor-name"), "--dk-comment", "delayed posted for Doc A keeps Doc B anchor");
assert.equal(document.activeElement, textarea, "delayed posted for Doc A does not steal focus on Doc B");

dismissComposer();
replaceComposer("doc-a");
clickButton(titleBtn);
assert.equal(textarea.value, "", "switching back to Doc A shows Doc A Title draft cleared");
dismissComposer();
replaceComposer("doc-b");
clickButton(titleBtn);
assert.equal(textarea.value, "Doc B Title Draft", "Doc B Title draft stays intact");

// 11. P3: Delayed phx:desk:comment-posted after dismiss + focus elsewhere clears draft without stealing focus.
dismissComposer();
replaceComposer("doc-a");
clickButton(titleBtn);
typeDraft("Dismissed Title Draft");
dismissComposer();
excerptBtn.focus();
assert.equal(document.activeElement, excerptBtn);

window.dispatchEvent(
  new window.CustomEvent("phx:desk:comment-posted", { detail: { field: "title", identity: "doc-a" } })
);
flushRaf();
assert.equal(composer.matches(":popover-open"), false, "composer stays closed when already dismissed");
assert.equal(document.activeElement, excerptBtn, "delayed posted after dismiss does not steal focus");

clickButton(titleBtn);
assert.equal(textarea.value, "", "draft cleared even when composer was dismissed before posted arrived");

// Also if user opens another field before rAF fires after a matching posted event, rAF does not steal focus.
typeDraft("Quick post");
window.dispatchEvent(
  new window.CustomEvent("phx:desk:comment-posted", { detail: { field: "title", identity: "doc-a" } })
);
assert.equal(composer.matches(":popover-open"), false, "matching posted closes open popover");
clickButton(excerptBtn);
textarea.focus();
flushRaf();
assert.equal(composer.matches(":popover-open"), true, "newly opened Excerpt stays open across rAF");
assert.equal(document.activeElement, textarea, "rAF does not steal focus when another field was opened");

// 12. P2-1: Same-document LiveView patch after unfocusing textarea (Tab to Send)
// must preserve the unsent draft and composer textarea attributes.
dismissComposer();
replaceComposer("doc-a");

clickButton(titleBtn);
typeDraft("Draft on Title");
const sendBtn12 = composer.querySelector('button[type="submit"]');
sendBtn12.focus();
assert.equal(document.activeElement, sendBtn12, "Send button has focus (textarea unfocused)");

patchComposerLiveView("doc-a");
clickButton(excerptBtn);
clickButton(titleBtn);
assert.equal(textarea.value, "Draft on Title", "Title draft survives same-document LiveView patch + field switch");

assert.equal(
  templateHasTextareaId && templateHasPhxIgnore && templateHasReadonly,
  true,
  "FieldComments.composer/1 renders textarea#field-comment-composer-message[readonly][phx-update=\"ignore\"]"
);
assert.equal(
  textarea.matches('textarea#field-comment-composer-message[phx-update="ignore"]'),
  true,
  "rendered composer textarea carries id and phx-update=\"ignore\""
);
assert.equal(textarea.readOnly, false, "bound composer textarea clears readOnly");
assert.equal(textarea.hasAttribute("readonly"), false, "bound composer textarea removes readonly attribute");

sendBtn12.focus();
patchComposerLiveView("doc-a");
assert.equal(textarea.value, "Draft on Title", "same-document LiveView patch keeps unfocused textarea draft");
assert.equal(textarea.readOnly, false, "same-document LiveView patch does not re-add readOnly");
assert.equal(textarea.hasAttribute("readonly"), false, "same-document LiveView patch does not re-add readonly attr");
assert.equal(textarea.getAttribute("aria-label"), "Add comment to Title", "same-document patch preserves aria-label");
assert.equal(textarea.getAttribute("placeholder"), "Add comment to Title", "same-document patch preserves placeholder");

// Defense-in-depth: even if an unfocused textarea is wiped to "" without an input event,
// switching away does not overwrite the cached non-empty draft.
sendBtn12.focus();
textarea.value = "";
clickButton(excerptBtn);
clickButton(titleBtn);
assert.equal(textarea.value, "Draft on Title", "unfocused DOM wipe without input does not erase cached draft");

// Deliberate clearing via input still clears the draft and never resurrects it.
typeDraft("");
clickButton(excerptBtn);
clickButton(titleBtn);
assert.equal(textarea.value, "", "deliberate clear via input stays cleared");

// 13. P2-2: In-place identity morph (Doc A -> Doc B while textarea focused) must never
// submit Doc A's text under Doc B's identity or overwrite Doc B's draft.
const bubbleSubmits = [];
const docBubbleSubmits = [];
window.addEventListener("submit", (event) => {
  event.preventDefault();
  const fd = new window.FormData(event.target);
  bubbleSubmits.push({
    _bp_doc: fd.get("_bp_doc"),
    field: fd.get("field"),
    message: fd.get("message"),
  });
});
document.addEventListener("submit", (event) => {
  docBubbleSubmits.push(event);
});

// 13a. Enter pressed immediately after in-place identity morph:
dismissComposer();
replaceComposer("doc-b");
clickButton(titleBtn);
typeDraft("");
dismissComposer();
replaceComposer("doc-a");
clickButton(titleBtn);
textarea.focus();
typeDraft("Comment for Doc A");
assert.equal(document.activeElement, textarea);

patchComposerLiveView("doc-b");
assert.equal(identityInput.getAttribute("value"), "doc-b");
assert.equal(identityInput.value, "doc-b");
assert.equal(textarea.value, "Comment for Doc A", "focused textarea kept stale text across morph");

const enterEvent = new window.KeyboardEvent("keydown", { key: "Enter", bubbles: true, cancelable: true });
textarea.dispatchEvent(enterEvent);
assert.equal(enterEvent.defaultPrevented, true, "Enter on stale morphed composer is prevented");
assert.equal(bubbleSubmits.length, 0, "0 submit events reach window bubble listener after morphed Enter");
assert.equal(docBubbleSubmits.length, 0, "0 submit events reach document bubble listener after morphed Enter");
assert.equal(composer.matches(":popover-open"), false, "stale composer closes on Enter after identity morph");
assert.equal(textarea.value, "", "stale textarea is cleared after morphed Enter");

clickButton(titleBtn);
assert.equal(textarea.value, "", "Doc B Title opens empty after morphed Enter");
dismissComposer();
replaceComposer("doc-a");
clickButton(titleBtn);
assert.equal(textarea.value, "Comment for Doc A", "Doc A draft is preserved after morphed Enter");

// 13b. Send button click and form.requestSubmit() immediately after in-place identity morph:
for (const mode of ["send-click", "requestSubmit"]) {
  dismissComposer();
  replaceComposer("doc-a");
  clickButton(titleBtn);
  textarea.focus();
  typeDraft("Comment for Doc A");

  patchComposerLiveView("doc-b");
  assert.equal(identityInput.value, "doc-b");

  if (mode === "send-click") {
    composer.querySelector('button[type="submit"]').click();
  } else {
    composer.querySelector("form").requestSubmit();
  }

  assert.equal(bubbleSubmits.length, 0, `0 submits reach window bubble listener on ${mode} after morph`);
  assert.equal(docBubbleSubmits.length, 0, `0 submits reach document bubble listener on ${mode} after morph`);
  assert.equal(composer.matches(":popover-open"), false, `composer closes on ${mode} after morph`);
  assert.equal(textarea.value, "", `stale textarea cleared on ${mode} after morph`);

  clickButton(titleBtn);
  assert.equal(textarea.value, "", `Doc B Title opens empty after morphed ${mode}`);
  dismissComposer();
  replaceComposer("doc-a");
  clickButton(titleBtn);
  assert.equal(textarea.value, "Comment for Doc A", `Doc A draft survives morphed ${mode}`);
}

// Verify capture submit handler explicitly calls preventDefault() + stopImmediatePropagation():
dismissComposer();
replaceComposer("doc-a");
clickButton(titleBtn);
textarea.focus();
typeDraft("Comment for Doc A");
patchComposerLiveView("doc-b");
const directSubmit = new window.Event("submit", { bubbles: true, cancelable: true });
composer.querySelector("form").dispatchEvent(directSubmit);
assert.equal(directSubmit.defaultPrevented, true, "capture submit handler calls preventDefault()");
assert.equal(docBubbleSubmits.length, 0, "capture submit handler stops propagation before document bubble");
assert.equal(bubbleSubmits.length, 0, "capture submit handler stops propagation before window bubble");

// 13c. Input dispatched immediately after in-place identity morph must not overwrite Doc B's draft:
dismissComposer();
replaceComposer("doc-b");
clickButton(titleBtn);
typeDraft("Existing Doc B Draft");
dismissComposer();

replaceComposer("doc-a");
clickButton(titleBtn);
textarea.focus();
typeDraft("Comment for Doc A");
patchComposerLiveView("doc-b");
assert.equal(identityInput.value, "doc-b");

textarea.value = "Comment for Doc A (extra key)";
textarea.dispatchEvent(new window.Event("input", { bubbles: true }));
assert.equal(composer.matches(":popover-open"), false, "input after identity morph closes stale composer");
assert.equal(textarea.value, "", "input after identity morph clears stale textarea");

clickButton(titleBtn);
assert.equal(textarea.value, "Existing Doc B Draft", "Doc B draft is NOT overwritten by stale input after morph");
dismissComposer();
replaceComposer("doc-a");
clickButton(titleBtn);
assert.equal(textarea.value, "Comment for Doc A", "Doc A draft remains intact after stale input");

// 13d. MutationObserver microtask on data-desk-comment-identity value change auto-closes stale composer:
dismissComposer();
replaceComposer("doc-a");
clickButton(titleBtn);
textarea.focus();
typeDraft("Comment for Doc A");
assert.equal(composer.matches(":popover-open"), true);

identityInput.setAttribute("value", "doc-b");
identityInput.value = "doc-b";
await Promise.resolve();
await Promise.resolve();

assert.equal(composer.matches(":popover-open"), false, "MutationObserver auto-closes stale composer on identity attr change");
assert.equal(textarea.value, "", "MutationObserver clears stale textarea on identity attr change");
assert.equal(titleBtn.style.getPropertyValue("anchor-name"), "", "MutationObserver clears anchor on identity attr change");

dismissComposer();
replaceComposer("doc-a");
clickButton(titleBtn);
assert.equal(textarea.value, "Comment for Doc A", "MutationObserver keeps Doc A saved draft intact");

// 13e. Legitimate Enter and Send click on Doc A DO reach bubble-phase submit with expected payload:
dismissComposer();
replaceComposer("doc-a");
clickButton(titleBtn);
textarea.focus();
typeDraft("Comment for Doc A");

const legitEnter = new window.KeyboardEvent("keydown", { key: "Enter", bubbles: true, cancelable: true });
textarea.dispatchEvent(legitEnter);
assert.equal(bubbleSubmits.length, 1, "legitimate Enter reaches bubble-phase submit");
assert.deepEqual(bubbleSubmits[0], {
  _bp_doc: "doc-a",
  field: "title",
  message: "Comment for Doc A",
});

composer.querySelector('button[type="submit"]').click();
assert.equal(bubbleSubmits.length, 2, "legitimate Send click reaches bubble-phase submit");
assert.deepEqual(bubbleSubmits[1], {
  _bp_doc: "doc-a",
  field: "title",
  message: "Comment for Doc A",
});

// 14. P2-1: A successful send (delayed phx:desk:comment-posted) must NOT erase
//     edits made while the request was pending.
{
  // 14a. Event includes detail.message matching the submitted text:
  dismissComposer();
  replaceComposer("doc-a");
  bubbleSubmits.length = 0;
  clickButton(titleBtn);
  textarea.focus();
  typeDraft("First message");
  composer.querySelector('button[type="submit"]').click();
  assert.equal(bubbleSubmits.length, 1);

  textarea.focus();
  typeDraft("Follow-up draft");
  assert.equal(document.activeElement, textarea);

  window.dispatchEvent(
    new window.CustomEvent("phx:desk:comment-posted", {
      detail: { field: "title", identity: "doc-a", message: "First message" },
    })
  );
  flushRaf();
  assert.equal(textarea.value, "Follow-up draft", "P2-1: textarea keeps follow-up draft");
  assert.equal(composer.matches(":popover-open"), true, "P2-1: popover stays open on follow-up draft");
  assert.equal(document.activeElement, textarea, "P2-1: focus is not stolen from follow-up draft");

  clickButton(excerptBtn);
  clickButton(titleBtn);
  assert.equal(textarea.value, "Follow-up draft", "P2-1: draft cache keeps follow-up draft across field switch");

  // 14b. Fallback case lacking detail.message where input fired after submit:
  dismissComposer();
  replaceComposer("doc-a");
  bubbleSubmits.length = 0;
  clickButton(titleBtn);
  textarea.focus();
  typeDraft("First message");
  composer.querySelector('button[type="submit"]').click();
  assert.equal(bubbleSubmits.length, 1);

  textarea.focus();
  typeDraft("Follow-up draft");
  assert.equal(document.activeElement, textarea);

  window.dispatchEvent(
    new window.CustomEvent("phx:desk:comment-posted", {
      detail: { field: "title", identity: "doc-a" },
    })
  );
  flushRaf();
  assert.equal(textarea.value, "Follow-up draft", "P2-1 fallback: textarea keeps follow-up draft without detail.message");
  assert.equal(composer.matches(":popover-open"), true, "P2-1 fallback: popover stays open without detail.message");
  assert.equal(document.activeElement, textarea, "P2-1 fallback: focus is not stolen without detail.message");

  clickButton(excerptBtn);
  clickButton(titleBtn);
  assert.equal(textarea.value, "Follow-up draft", "P2-1 fallback: draft cache keeps follow-up draft");

  // 14c. Two consecutive in-flight submits ("First" then "Second"):
  dismissComposer();
  replaceComposer("doc-a");
  bubbleSubmits.length = 0;
  clickButton(titleBtn);
  textarea.focus();
  typeDraft("First");
  composer.querySelector('button[type="submit"]').click();
  assert.equal(bubbleSubmits.length, 1);

  textarea.focus();
  typeDraft("Second");
  composer.querySelector('button[type="submit"]').click();
  assert.equal(bubbleSubmits.length, 2);

  window.dispatchEvent(
    new window.CustomEvent("phx:desk:comment-posted", {
      detail: { field: "title", identity: "doc-a", message: "First" },
    })
  );
  flushRaf();
  assert.equal(textarea.value, "Second", "P2-1 consecutive: First ack keeps Second in textarea");
  assert.equal(composer.matches(":popover-open"), true, "P2-1 consecutive: First ack keeps popover open");

  window.dispatchEvent(
    new window.CustomEvent("phx:desk:comment-posted", {
      detail: { field: "title", identity: "doc-a", message: "Second" },
    })
  );
  assert.equal(textarea.value, "", "P2-1 consecutive: Second ack clears textarea");
  assert.equal(composer.matches(":popover-open"), false, "P2-1 consecutive: Second ack closes popover");
  flushRaf();
  clickButton(titleBtn);
  assert.equal(textarea.value, "", "P2-1 consecutive: Second ack clears draft cache");
}

// 15. P2-2: Opening composer before bp-desk-comments.js loads must adopt and submit
//     the draft rather than erasing it; fieldless open before any script loads cancels
//     submit without erasing textarea.value.
{
  function createDelayedLoadEnv() {
    const subDom = new JSDOM("<!doctype html><html><head></head><body></body></html>", {
      pretendToBeVisual: true,
      runScripts: "outside-only",
      url: "http://localhost/w/acme/p/web/d/production/studio/_desk/post;post-1",
    });
    const subWin = subDom.window;
    const subDoc = subWin.document;
    subWin.HTMLElement.prototype.showPopover = function () {
      this.setAttribute("data-open", "");
    };
    subWin.HTMLElement.prototype.hidePopover = function () {
      this.removeAttribute("data-open");
    };
    const subOrigMatches = subWin.Element.prototype.matches;
    subWin.Element.prototype.matches = function (selector) {
      if (selector === ":popover-open") return this.hasAttribute("data-open");
      return subOrigMatches.call(this, selector);
    };
    subDoc.body.innerHTML =
      `<div class="field"><div class="field-comments">` +
      `<button type="button" id="field-comments-title-button" class="icon-btn comment-add" popovertarget="field-comment-composer" data-desk-comment-field="title" data-desk-comment-title="Title"><svg></svg></button>` +
      `</div></div>` +
      `<div class="field"><div class="field-comments">` +
      `<button type="button" id="field-comments-excerpt-button" class="icon-btn comment-add" popovertarget="field-comment-composer" data-desk-comment-field="excerpt" data-desk-comment-title="Excerpt"><svg></svg></button>` +
      `</div></div>` +
      composerMarkup("doc-a");
    const subSubmits = [];
    const subDocSubmits = [];
    subWin.addEventListener("submit", (event) => {
      event.preventDefault();
      const fd = new subWin.FormData(event.target);
      subSubmits.push({
        _bp_doc: fd.get("_bp_doc"),
        field: fd.get("field"),
        message: fd.get("message"),
      });
    });
    subDoc.addEventListener("submit", (event) => {
      subDocSubmits.push(event);
    });
    const subClick = (target) => {
      const btn = target.closest("button");
      const ev = new subWin.MouseEvent("click", { bubbles: true, cancelable: true });
      target.dispatchEvent(ev);
      if (!ev.defaultPrevented && btn && btn.hasAttribute("popovertarget")) {
        const pop = subDoc.getElementById(btn.getAttribute("popovertarget"));
        if (pop) {
          if (pop.matches(":popover-open")) pop.hidePopover();
          else pop.showPopover();
        }
      }
    };
    const subType = (value) => {
      const ta = subDoc.querySelector("#field-comment-composer textarea");
      ta.focus();
      ta.value = value;
      ta.dispatchEvent(new subWin.Event("input", { bubbles: true }));
    };
    const subPatchIdentity = (identity) => {
      const idEl = subDoc.querySelector("#field-comment-composer [data-desk-comment-identity]");
      idEl.setAttribute("value", identity);
      idEl.value = identity;
    };
    const subRafQueue = [];
    subWin.requestAnimationFrame = (cb) => {
      subRafQueue.push(cb);
      return subRafQueue.length;
    };
    const flushSubRaf = () => {
      while (subRafQueue.length) subRafQueue.shift()();
    };
    return {
      subWin,
      subDoc,
      subSubmits,
      subDocSubmits,
      subClick,
      subType,
      subPatchIdentity,
      flushSubRaf,
      subTitleBtn: subDoc.getElementById("field-comments-title-button"),
      subExcerptBtn: subDoc.getElementById("field-comments-excerpt-button"),
      subComposer: subDoc.getElementById("field-comment-composer"),
      subTextarea: subDoc.querySelector("#field-comment-composer textarea"),
      subFieldInput: subDoc.querySelector("#field-comment-composer [data-desk-comment-for]"),
      subIdentityInput: subDoc.querySelector("#field-comment-composer [data-desk-comment-identity]"),
    };
  }

  // 15a. Delayed bp-desk-comments.js with Send click and Enter:
  for (const trigger of ["send-click", "enter"]) {
    const env = createDelayedLoadEnv();
    env.subWin.eval(FIELD_ACTIONS_SRC);
    env.subClick(env.subTitleBtn);
    assert.equal(env.subComposer.matches(":popover-open"), true, `P2-2 (${trigger}): popover opens natively`);
    env.subTextarea.focus();
    env.subTextarea.value = "First draft before load";
    env.subTextarea.dispatchEvent(new env.subWin.Event("input", { bubbles: true }));

    env.subWin.eval(COMMENTS_SRC);

    if (trigger === "send-click") {
      env.subComposer.querySelector('button[type="submit"]').click();
    } else {
      env.subTextarea.dispatchEvent(
        new env.subWin.KeyboardEvent("keydown", { key: "Enter", bubbles: true, cancelable: true })
      );
    }

    assert.equal(env.subSubmits.length, 1, `P2-2 (${trigger}): submit reaches bubble listener`);
    assert.deepEqual(env.subSubmits[0], {
      _bp_doc: "doc-a",
      field: "title",
      message: "First draft before load",
    });
    assert.equal(env.subTextarea.value, "First draft before load", `P2-2 (${trigger}): draft not erased`);
  }

  // 15b. Opened before any script loads (no field set): server-rendered textarea is
  //      readonly; booting bp-desk-comments.js immediately resets & closes the unbound
  //      composer; any subsequent fieldless Send/Enter also blocks, resets & closes.
  {
    const env = createDelayedLoadEnv();
    env.subClick(env.subTitleBtn);
    assert.equal(env.subComposer.matches(":popover-open"), true);
    assert.equal(env.subFieldInput.value, "", "fieldless composer has empty field");
    assert.equal(env.subTextarea.readOnly, true, "15b: pre-script unbound textarea is readonly");
    // Even if value was programmatically injected before scripts loaded:
    env.subTextarea.value = "Draft injected before any script";

    env.subWin.eval(COMMENTS_SRC);
    assert.equal(env.subComposer.matches(":popover-open"), false, "15b: boot closes open unbound composer");
    assert.equal(env.subTextarea.value, "", "15b: boot clears unbound textarea.value");
    assert.equal(env.subTextarea.readOnly, true, "15b: boot restores readOnly on unbound composer");

    // If programmatically reopened without a field, Send and Enter block, reset & close:
    for (const trigger of ["send-click", "enter"]) {
      env.subComposer.showPopover();
      env.subFieldInput.value = "";
      env.subFieldInput.setAttribute("value", "");
      env.subTextarea.value = "Programmatic unbound text";
      env.subTextarea.readOnly = false;
      env.subTextarea.removeAttribute("readonly");
      env.subTitleBtn.style.setProperty("anchor-name", "--dk-comment");

      if (trigger === "send-click") {
        env.subComposer.querySelector('button[type="submit"]').click();
      } else {
        const ke = new env.subWin.KeyboardEvent("keydown", { key: "Enter", bubbles: true, cancelable: true });
        env.subTextarea.dispatchEvent(ke);
        assert.equal(ke.defaultPrevented, true, "15b: fieldless Enter is defaultPrevented");
      }

      assert.equal(env.subSubmits.length, 0, `15b (${trigger}): cancels fieldless submit`);
      assert.equal(env.subComposer.matches(":popover-open"), false, `15b (${trigger}): closes unbound composer`);
      assert.equal(env.subTextarea.value, "", `15b (${trigger}): clears unbound textarea.value`);
      assert.equal(env.subTextarea.readOnly, true, `15b (${trigger}): restores readOnly`);
      assert.equal(env.subTitleBtn.style.getPropertyValue("anchor-name"), "", `15b (${trigger}): clears anchor`);
    }
  }

  // 15c. Variant 1: field switch (Title -> Excerpt) while bp-desk-comments.js is delayed
  //      must flush Title's draft, clear Excerpt's textarea, never submit Title's draft
  //      under Excerpt, and restore Title's draft when switching back.
  {
    const env = createDelayedLoadEnv();
    env.subWin.eval(FIELD_ACTIONS_SRC);
    env.subClick(env.subTitleBtn);
    assert.equal(env.subComposer.matches(":popover-open"), true, "Variant 1: Title opens");
    env.subType("Title draft before load");

    env.subClick(env.subExcerptBtn);
    assert.equal(env.subComposer.matches(":popover-open"), true, "Variant 1: Excerpt opens");
    assert.equal(env.subFieldInput.value, "excerpt", "Variant 1: field switches to excerpt");
    assert.equal(
      env.subTextarea.value,
      "",
      "Variant 1: switching Title -> Excerpt before comments.js loads clears textarea"
    );

    env.subWin.eval(COMMENTS_SRC);
    env.subComposer.querySelector('button[type="submit"]').click();
    assert.equal(
      env.subSubmits.some((s) => s.field === "excerpt" && s.message === "Title draft before load"),
      false,
      "Variant 1: Title draft must NOT be submitted under field=excerpt"
    );
    assert.equal(
      env.subSubmits.every((s) => s.message === ""),
      true,
      "Variant 1: no stale draft text is submitted under Excerpt"
    );

    env.subClick(env.subTitleBtn);
    assert.equal(
      env.subTextarea.value,
      "Title draft before load",
      "Variant 1: switching back to Title restores early Title draft"
    );
  }

  // 15d. Variant 2: cross-doc in-place morph + click while bp-desk-comments.js is delayed
  //      must clear Doc B's textarea, never submit Doc A's draft under Doc B, and restore
  //      Doc A's draft upon returning to Doc A Title.
  {
    const env = createDelayedLoadEnv();
    env.subWin.eval(FIELD_ACTIONS_SRC);
    env.subClick(env.subTitleBtn);
    assert.equal(env.subComposer.matches(":popover-open"), true, "Variant 2: Doc A Title opens");
    env.subType("Doc A early draft");

    env.subPatchIdentity("doc-b");
    env.subClick(env.subTitleBtn);
    assert.equal(env.subComposer.matches(":popover-open"), true, "Variant 2: Doc B Title opens");
    assert.equal(env.subIdentityInput.value, "doc-b");
    assert.equal(
      env.subTextarea.value,
      "",
      "Variant 2: Doc B Title opens empty instead of carrying Doc A draft"
    );

    env.subWin.eval(COMMENTS_SRC);
    env.subComposer.querySelector('button[type="submit"]').click();
    assert.equal(
      env.subSubmits.some((s) => s._bp_doc === "doc-b" && s.message === "Doc A early draft"),
      false,
      "Variant 2: Doc A draft must NOT be submitted under _bp_doc=doc-b"
    );
    assert.equal(
      env.subSubmits.every((s) => s.message === ""),
      true,
      "Variant 2: no stale Doc A draft text is submitted under Doc B"
    );

    env.subPatchIdentity("doc-a");
    env.subClick(env.subTitleBtn);
    assert.equal(
      env.subTextarea.value,
      "Doc A early draft",
      "Variant 2: returning to Doc A Title restores Doc A early draft"
    );
  }

  // 15e. Variant 3: in-place morph + submit BEFORE bp-desk-comments.js loads must cancel
  //      submit (defaultPrevented + 0 bubble submits), close popover, and preserve Doc A draft.
  for (const mode of ["send-click", "submit-event"]) {
    const env = createDelayedLoadEnv();
    env.subWin.eval(FIELD_ACTIONS_SRC);
    env.subClick(env.subTitleBtn);
    assert.equal(env.subComposer.matches(":popover-open"), true, `Variant 3 (${mode}): Doc A Title opens`);
    env.subType("Doc A early draft");

    env.subPatchIdentity("doc-b");
    assert.equal(env.subIdentityInput.value, "doc-b");

    if (mode === "send-click") {
      env.subComposer.querySelector('button[type="submit"]').click();
    } else {
      const ev = new env.subWin.Event("submit", { bubbles: true, cancelable: true });
      env.subComposer.querySelector("form").dispatchEvent(ev);
      assert.equal(ev.defaultPrevented, true, "Variant 3 (submit-event): early submit is defaultPrevented");
    }

    assert.equal(env.subSubmits.length, 0, `Variant 3 (${mode}): 0 submits reach window bubble listener`);
    assert.equal(env.subDocSubmits.length, 0, `Variant 3 (${mode}): 0 submits reach document bubble listener`);
    assert.equal(env.subComposer.matches(":popover-open"), false, `Variant 3 (${mode}): stale popover closes`);
    assert.equal(env.subTextarea.value, "", `Variant 3 (${mode}): stale textarea clears`);
    assert.equal(
      env.subTitleBtn.style.getPropertyValue("anchor-name"),
      "",
      `Variant 3 (${mode}): anchor clears on stale submit`
    );

    env.subWin.eval(COMMENTS_SRC);
    env.subPatchIdentity("doc-a");
    env.subClick(env.subTitleBtn);
    assert.equal(
      env.subTextarea.value,
      "Doc A early draft",
      `Variant 3 (${mode}): returning to Doc A Title restores Doc A early draft after comments.js loads`
    );
  }

  // 15f. Variant 4: in-place morph + input BEFORE bp-desk-comments.js loads must close
  //      the stale composer, clear textarea, and avoid polluting Doc B's draft.
  {
    const env = createDelayedLoadEnv();
    env.subWin.eval(FIELD_ACTIONS_SRC);
    env.subClick(env.subTitleBtn);
    env.subType("Doc A");

    env.subPatchIdentity("doc-b");
    env.subTextarea.value = "Doc A polluted";
    env.subTextarea.dispatchEvent(new env.subWin.Event("input", { bubbles: true }));

    assert.equal(env.subComposer.matches(":popover-open"), false, "Variant 4: stale composer closes on input");
    assert.equal(env.subTextarea.value, "", "Variant 4: stale textarea clears on input");
    assert.equal(
      env.subTitleBtn.style.getPropertyValue("anchor-name"),
      "",
      "Variant 4: anchor clears on stale input"
    );

    env.subWin.eval(COMMENTS_SRC);
    env.subClick(env.subTitleBtn);
    assert.equal(env.subTextarea.value, "", "Variant 4: Doc B Title draft is NOT polluted");

    env.subPatchIdentity("doc-a");
    env.subClick(env.subTitleBtn);
    assert.equal(env.subTextarea.value, "Doc A", "Variant 4: Doc A draft remains intact");
  }

  // 15g. Booting bp-desk-field-actions.js with an open unbound composer resets & closes it;
  //      and a blocked early fieldless submit or Enter also resets & closes it.
  {
    const env = createDelayedLoadEnv();
    env.subClick(env.subTitleBtn);
    assert.equal(env.subFieldInput.value, "", "15g: fieldless composer has empty field");
    assert.equal(env.subTextarea.readOnly, true, "15g: pre-script textarea starts readonly");
    env.subTextarea.value = "Draft before field binding";
    env.subWin.eval(FIELD_ACTIONS_SRC);

    assert.equal(env.subComposer.matches(":popover-open"), false, "15g: early boot closes unbound composer");
    assert.equal(env.subTextarea.value, "", "15g: early boot clears unbound textarea.value");
    assert.equal(env.subTextarea.readOnly, true, "15g: early boot keeps readOnly");

    for (const trigger of ["submit-event", "enter"]) {
      env.subComposer.showPopover();
      env.subFieldInput.value = "";
      env.subFieldInput.setAttribute("value", "");
      env.subTextarea.value = "Draft before field binding";
      env.subTextarea.readOnly = false;
      env.subTextarea.removeAttribute("readonly");
      env.subTitleBtn.style.setProperty("anchor-name", "--dk-comment");

      if (trigger === "submit-event") {
        const ev = new env.subWin.Event("submit", { bubbles: true, cancelable: true });
        env.subComposer.querySelector("form").dispatchEvent(ev);
        assert.equal(ev.defaultPrevented, true, "15g: early fieldless submit is defaultPrevented");
      } else {
        const ke = new env.subWin.KeyboardEvent("keydown", { key: "Enter", bubbles: true, cancelable: true });
        env.subTextarea.dispatchEvent(ke);
        assert.equal(ke.defaultPrevented, true, "15g: early fieldless Enter is defaultPrevented");
      }

      assert.equal(env.subSubmits.length, 0, `15g (${trigger}): blocked from bubbling`);
      assert.equal(env.subComposer.matches(":popover-open"), false, `15g (${trigger}): closes unbound composer`);
      assert.equal(env.subTextarea.value, "", `15g (${trigger}): clears unbound textarea.value`);
      assert.equal(env.subTextarea.readOnly, true, `15g (${trigger}): restores readOnly`);
      assert.equal(env.subTitleBtn.style.getPropertyValue("anchor-name"), "", `15g (${trigger}): clears anchor`);
    }
  }

  // 15h. In-place morph while open -> bp-desk-comments.js loads directly -> adoptOpenComposer
  //      closes stale composer, clears textarea, and preserves Doc A's draft.
  {
    const env = createDelayedLoadEnv();
    env.subWin.eval(FIELD_ACTIONS_SRC);
    env.subClick(env.subTitleBtn);
    env.subType("Doc A before adopt");

    env.subPatchIdentity("doc-b");
    env.subWin.eval(COMMENTS_SRC);

    assert.equal(env.subComposer.matches(":popover-open"), false, "15h: adoptOpenComposer closes stale composer");
    assert.equal(env.subTextarea.value, "", "15h: adoptOpenComposer clears stale textarea");
    assert.equal(env.subWin.__bpDeskCommentState, undefined, "15h: handoff state deleted on adoption");

    env.subClick(env.subTitleBtn);
    assert.equal(env.subTextarea.value, "", "15h: Doc B Title opens empty");

    env.subPatchIdentity("doc-a");
    env.subClick(env.subTitleBtn);
    assert.equal(env.subTextarea.value, "Doc A before adopt", "15h: Doc A draft preserved across stale adoption");
  }

  // 15i. P2-1: Early send + phx:desk:comment-posted BEFORE bp-desk-comments.js loads
  //      must close popover, clear textarea and draft, restore focus, and never duplicate submit.
  {
    const env = createDelayedLoadEnv();
    env.subWin.eval(FIELD_ACTIONS_SRC);
    env.subClick(env.subTitleBtn);
    env.subType("Early sent msg");
    env.subComposer.querySelector('button[type="submit"]').click();
    assert.equal(env.subSubmits.length, 1, "15i: initial early send submits once");
    assert.deepEqual(env.subSubmits[0], {
      _bp_doc: "doc-a",
      field: "title",
      message: "Early sent msg",
    });

    env.subWin.dispatchEvent(
      new env.subWin.CustomEvent("phx:desk:comment-posted", {
        detail: { field: "title", identity: "doc-a", message: "Early sent msg" },
      })
    );
    assert.equal(env.subComposer.matches(":popover-open"), false, "15i: early ack closes popover");
    assert.equal(env.subTextarea.value, "", "15i: early ack clears textarea");
    assert.equal(
      env.subTitleBtn.style.getPropertyValue("anchor-name"),
      "",
      "15i: early ack clears anchor"
    );
    env.flushSubRaf();
    assert.equal(
      env.subDoc.activeElement,
      env.subTitleBtn,
      "15i: early ack restores focus to field button"
    );

    env.subWin.eval(COMMENTS_SRC);
    env.subClick(env.subTitleBtn);
    assert.equal(env.subTextarea.value, "", "15i: reopening Title after comments.js loads shows empty textarea");
    env.subTextarea.dispatchEvent(
      new env.subWin.KeyboardEvent("keydown", { key: "Enter", bubbles: true, cancelable: true })
    );
    assert.equal(env.subSubmits.length, 1, "15i: zero duplicate submit after comments.js loads");
  }

  // 15j. P2-1(a): Early send + follow-up edit while pending + early ack preserves follow-up edit
  //      (both with detail.message and fallback omitting detail.message).
  for (const includeMessage of [true, false]) {
    const env = createDelayedLoadEnv();
    env.subWin.eval(FIELD_ACTIONS_SRC);
    env.subClick(env.subTitleBtn);
    env.subType("Early sent msg");
    env.subComposer.querySelector('button[type="submit"]').click();
    assert.equal(env.subSubmits.length, 1);

    env.subType("Early follow-up edit");
    assert.equal(env.subDoc.activeElement, env.subTextarea);

    const detail = includeMessage
      ? { field: "title", identity: "doc-a", message: "Early sent msg" }
      : { field: "title", identity: "doc-a" };
    env.subWin.dispatchEvent(new env.subWin.CustomEvent("phx:desk:comment-posted", { detail }));
    env.flushSubRaf();

    assert.equal(
      env.subComposer.matches(":popover-open"),
      true,
      `15j (msg=${includeMessage}): early ack keeps popover open on follow-up edit`
    );
    assert.equal(
      env.subTextarea.value,
      "Early follow-up edit",
      `15j (msg=${includeMessage}): early ack preserves follow-up edit in textarea`
    );
    assert.equal(
      env.subDoc.activeElement,
      env.subTextarea,
      `15j (msg=${includeMessage}): early ack does not steal focus`
    );

    env.subWin.eval(COMMENTS_SRC);
    env.subClick(env.subExcerptBtn);
    env.subClick(env.subTitleBtn);
    assert.equal(
      env.subTextarea.value,
      "Early follow-up edit",
      `15j (msg=${includeMessage}): follow-up draft survives adoption and field switch`
    );
  }

  // 15k. P2-1(b): Early send + bp-desk-comments.js loads BEFORE ack
  //      (without follow-up edit, with follow-up edit + detail.message, and fallback omitting detail.message).
  {
    // Without follow-up edit:
    const env = createDelayedLoadEnv();
    env.subWin.eval(FIELD_ACTIONS_SRC);
    env.subClick(env.subTitleBtn);
    env.subType("Early sent before load");
    env.subComposer.querySelector('button[type="submit"]').click();
    assert.equal(env.subSubmits.length, 1);

    env.subWin.eval(COMMENTS_SRC);
    env.subWin.dispatchEvent(
      new env.subWin.CustomEvent("phx:desk:comment-posted", {
        detail: { field: "title", identity: "doc-a" },
      })
    );
    env.flushSubRaf();
    assert.equal(env.subComposer.matches(":popover-open"), false, "15k (no edit): ack closes popover");
    assert.equal(env.subTextarea.value, "", "15k (no edit): ack clears textarea");
    env.subClick(env.subTitleBtn);
    assert.equal(env.subTextarea.value, "", "15k (no edit): draft cleared");
  }
  for (const scenario of ["edit-before-load-with-msg", "edit-before-load-no-msg", "edit-after-load-no-msg"]) {
    const env = createDelayedLoadEnv();
    env.subWin.eval(FIELD_ACTIONS_SRC);
    env.subClick(env.subTitleBtn);
    env.subType("Early sent before load");
    env.subComposer.querySelector('button[type="submit"]').click();
    assert.equal(env.subSubmits.length, 1);

    if (scenario !== "edit-after-load-no-msg") {
      env.subType("Follow-up after early send");
    }
    env.subWin.eval(COMMENTS_SRC);
    if (scenario === "edit-after-load-no-msg") {
      env.subType("Follow-up after early send");
    }

    const detail =
      scenario === "edit-before-load-with-msg"
        ? { field: "title", identity: "doc-a", message: "Early sent before load" }
        : { field: "title", identity: "doc-a" };
    env.subWin.dispatchEvent(new env.subWin.CustomEvent("phx:desk:comment-posted", { detail }));
    env.flushSubRaf();

    assert.equal(
      env.subComposer.matches(":popover-open"),
      true,
      `15k (${scenario}): popover stays open on follow-up edit`
    );
    assert.equal(
      env.subTextarea.value,
      "Follow-up after early send",
      `15k (${scenario}): follow-up edit preserved via migrated pendingEdited`
    );
    env.subClick(env.subExcerptBtn);
    env.subClick(env.subTitleBtn);
    assert.equal(
      env.subTextarea.value,
      "Follow-up after early send",
      `15k (${scenario}): follow-up edit preserved in draft cache`
    );
  }

  // 15l. P2-1: Unbound pre-script composer cannot leak drafts to another field or morphed doc
  //      across boot, cross-field click, cross-doc morph click, or programmatic unbound open.
  for (const mode of ["early-only", "comments-only", "both-scripts"]) {
    // 15l-i. Open Title pre-script -> inject text -> boot script(s) -> click Excerpt -> submit:
    const envCrossField = createDelayedLoadEnv();
    envCrossField.subClick(envCrossField.subTitleBtn);
    assert.equal(envCrossField.subComposer.matches(":popover-open"), true, `15l cross-field (${mode}): opens pre-script`);
    assert.equal(envCrossField.subFieldInput.value, "", `15l cross-field (${mode}): initially unbound`);
    assert.equal(envCrossField.subTextarea.readOnly, true, `15l cross-field (${mode}): initially readonly`);
    envCrossField.subTextarea.value = "Unbound Title draft";

    if (mode !== "comments-only") envCrossField.subWin.eval(FIELD_ACTIONS_SRC);
    if (mode !== "early-only") envCrossField.subWin.eval(COMMENTS_SRC);

    assert.equal(envCrossField.subComposer.matches(":popover-open"), false, `15l cross-field (${mode}): boot closes unbound composer`);
    assert.equal(envCrossField.subTextarea.value, "", `15l cross-field (${mode}): boot clears unbound draft`);
    assert.equal(envCrossField.subTextarea.readOnly, true, `15l cross-field (${mode}): boot keeps readonly`);

    envCrossField.subClick(envCrossField.subExcerptBtn);
    assert.equal(envCrossField.subComposer.matches(":popover-open"), true, `15l cross-field (${mode}): Excerpt opens cleanly`);
    assert.equal(envCrossField.subFieldInput.value, "excerpt", `15l cross-field (${mode}): binds excerpt`);
    assert.equal(envCrossField.subTextarea.readOnly, false, `15l cross-field (${mode}): clears readOnly once bound`);
    assert.equal(envCrossField.subTextarea.value, "", `15l cross-field (${mode}): Excerpt starts empty (no Title leak)`);
    envCrossField.subComposer.querySelector('button[type="submit"]').click();
    assert.equal(
      envCrossField.subSubmits.some((s) => s.message && s.message.trim() !== ""),
      false,
      `15l cross-field (${mode}): zero non-empty payload emitted under field=excerpt`
    );

    // 15l-ii. Open Title pre-script on Doc A -> inject text -> morph to Doc B -> boot -> click Title -> submit:
    const envCrossDoc = createDelayedLoadEnv();
    envCrossDoc.subClick(envCrossDoc.subTitleBtn);
    envCrossDoc.subTextarea.value = "Doc A unbound draft";
    envCrossDoc.subPatchIdentity("doc-b");

    if (mode !== "comments-only") envCrossDoc.subWin.eval(FIELD_ACTIONS_SRC);
    if (mode !== "early-only") envCrossDoc.subWin.eval(COMMENTS_SRC);

    assert.equal(envCrossDoc.subComposer.matches(":popover-open"), false, `15l cross-doc (${mode}): boot closes morphed unbound composer`);
    assert.equal(envCrossDoc.subTextarea.value, "", `15l cross-doc (${mode}): boot clears morphed unbound draft`);

    envCrossDoc.subClick(envCrossDoc.subTitleBtn);
    assert.equal(envCrossDoc.subIdentityInput.value, "doc-b");
    assert.equal(envCrossDoc.subFieldInput.value, "title");
    assert.equal(envCrossDoc.subTextarea.readOnly, false);
    assert.equal(envCrossDoc.subTextarea.value, "", `15l cross-doc (${mode}): Doc B Title opens empty (no Doc A leak)`);
    envCrossDoc.subComposer.querySelector('button[type="submit"]').click();
    assert.equal(
      envCrossDoc.subSubmits.some((s) => s.message && s.message.trim() !== ""),
      false,
      `15l cross-doc (${mode}): zero Doc A text emitted under _bp_doc=doc-b`
    );

    // 15l-iii. Defense-in-depth: even if an unbound composer with text is open when a field button
    //          is clicked AFTER script boot, click NEVER assigns that text onto nextKey.
    const envClickGuard = createDelayedLoadEnv();
    if (mode !== "comments-only") envClickGuard.subWin.eval(FIELD_ACTIONS_SRC);
    if (mode !== "early-only") envClickGuard.subWin.eval(COMMENTS_SRC);

    envClickGuard.subComposer.showPopover();
    envClickGuard.subFieldInput.value = "";
    envClickGuard.subFieldInput.setAttribute("value", "");
    envClickGuard.subTextarea.value = "Injected unbound text";

    envClickGuard.subClick(envClickGuard.subExcerptBtn);
    assert.equal(envClickGuard.subFieldInput.value, "excerpt");
    assert.equal(envClickGuard.subTextarea.value, "", `15l click-guard (${mode}): unbound text never copied to nextKey`);
    assert.equal(envClickGuard.subTextarea.readOnly, false, `15l click-guard (${mode}): bound field unlocks textarea`);
  }

  // 15m. P2-2: Early submit on Doc A -> morph to Doc B -> Doc A ack -> load bp-desk-comments.js
  //      must NEVER resurrect the acknowledged comment on Doc A, while preserving genuine
  //      follow-up edits made on Doc A before the morph.
  for (const includeMessage of [true, false]) {
    // 15m-i. Acked early comment after morph Doc A -> Doc B must not reappear after handoff:
    const env = createDelayedLoadEnv();
    env.subWin.eval(FIELD_ACTIONS_SRC);
    env.subClick(env.subTitleBtn);
    assert.equal(env.subTextarea.readOnly, false, `15m-i (msg=${includeMessage}): bound textarea unlocked`);
    env.subType("Already sent once");
    env.subComposer.querySelector('button[type="submit"]').click();
    assert.equal(env.subSubmits.length, 1, `15m-i (msg=${includeMessage}): initial submit recorded`);

    env.subPatchIdentity("doc-b");
    assert.equal(env.subComposer.matches(":popover-open"), true, `15m-i (msg=${includeMessage}): composer still open across morph`);
    assert.equal(env.subTextarea.value, "Already sent once", `15m-i (msg=${includeMessage}): stale text still in DOM before ack`);

    const detail = includeMessage
      ? { field: "title", identity: "doc-a", message: "Already sent once" }
      : { field: "title", identity: "doc-a" };
    env.subWin.dispatchEvent(new env.subWin.CustomEvent("phx:desk:comment-posted", { detail }));
    env.flushSubRaf();

    assert.equal(env.subComposer.matches(":popover-open"), false, `15m-i (msg=${includeMessage}): Doc A ack closes stale morphed popover`);
    assert.equal(env.subTextarea.value, "", `15m-i (msg=${includeMessage}): Doc A ack clears stale morphed textarea`);
    assert.equal(env.subTextarea.readOnly, true, `15m-i (msg=${includeMessage}): Doc A ack restores readOnly`);
    assert.equal(env.subTitleBtn.style.getPropertyValue("anchor-name"), "", `15m-i (msg=${includeMessage}): Doc A ack clears anchor`);
    assert.notEqual(env.subDoc.activeElement, env.subTitleBtn, `15m-i (msg=${includeMessage}): Doc A ack does not focus Doc B button`);

    env.subWin.eval(COMMENTS_SRC);
    env.subPatchIdentity("doc-a");
    env.subClick(env.subTitleBtn);
    assert.equal(env.subTextarea.value, "", `15m-i (msg=${includeMessage}): returning to Doc A does NOT resurrect acked comment`);
    env.subTextarea.dispatchEvent(
      new env.subWin.KeyboardEvent("keydown", { key: "Enter", bubbles: true, cancelable: true })
    );
    assert.equal(env.subSubmits.length, 1, `15m-i (msg=${includeMessage}): zero duplicate submit after returning to Doc A`);

    // 15m-ii. Full-script parity: bp-desk-comments.js loaded from start, submit Doc A -> morph Doc B -> ack Doc A:
    const envFull = createDelayedLoadEnv();
    envFull.subWin.eval(COMMENTS_SRC);
    envFull.subClick(envFull.subTitleBtn);
    envFull.subType("Sent in full script");
    envFull.subComposer.querySelector('button[type="submit"]').click();
    assert.equal(envFull.subSubmits.length, 1);

    envFull.subPatchIdentity("doc-b");
    const fullDetail = includeMessage
      ? { field: "title", identity: "doc-a", message: "Sent in full script" }
      : { field: "title", identity: "doc-a" };
    envFull.subWin.dispatchEvent(new envFull.subWin.CustomEvent("phx:desk:comment-posted", { detail: fullDetail }));
    envFull.flushSubRaf();

    assert.equal(envFull.subComposer.matches(":popover-open"), false, `15m-ii (msg=${includeMessage}): full-script ack closes morphed popover`);
    assert.equal(envFull.subTextarea.value, "", `15m-ii (msg=${includeMessage}): full-script ack clears morphed textarea`);
    assert.equal(envFull.subTextarea.readOnly, true, `15m-ii (msg=${includeMessage}): full-script ack restores readOnly`);
    assert.equal(envFull.subTitleBtn.style.getPropertyValue("anchor-name"), "", `15m-ii (msg=${includeMessage}): full-script ack clears anchor`);

    envFull.subPatchIdentity("doc-a");
    envFull.subClick(envFull.subTitleBtn);
    assert.equal(envFull.subTextarea.value, "", `15m-ii (msg=${includeMessage}): Doc A Title stays empty`);

    // 15m-iii. Positive invariant: follow-up edit on Doc A BEFORE morphing to Doc B
    //          is preserved across Doc A's ack and handoff to bp-desk-comments.js.
    const envFollowUp = createDelayedLoadEnv();
    envFollowUp.subWin.eval(FIELD_ACTIONS_SRC);
    envFollowUp.subClick(envFollowUp.subTitleBtn);
    envFollowUp.subType("First sent msg");
    envFollowUp.subComposer.querySelector('button[type="submit"]').click();
    assert.equal(envFollowUp.subSubmits.length, 1);

    // User types a genuine new follow-up edit on Doc A before morphing to Doc B:
    envFollowUp.subType("Follow-up before morph");
    envFollowUp.subPatchIdentity("doc-b");

    const followDetail = includeMessage
      ? { field: "title", identity: "doc-a", message: "First sent msg" }
      : { field: "title", identity: "doc-a" };
    envFollowUp.subWin.dispatchEvent(new envFollowUp.subWin.CustomEvent("phx:desk:comment-posted", { detail: followDetail }));
    envFollowUp.flushSubRaf();

    assert.equal(
      envFollowUp.subComposer.matches(":popover-open"),
      false,
      `15m-iii (msg=${includeMessage}): early sync ack immediately closes stale morphed popover`
    );
    assert.equal(
      envFollowUp.subTextarea.value,
      "",
      `15m-iii (msg=${includeMessage}): early sync ack immediately clears stale morphed textarea`
    );
    assert.equal(
      envFollowUp.subTextarea.readOnly,
      true,
      `15m-iii (msg=${includeMessage}): early sync ack immediately restores readOnly`
    );
    assert.equal(
      envFollowUp.subFieldInput.value,
      "",
      `15m-iii (msg=${includeMessage}): early sync ack immediately clears field input`
    );
    assert.equal(
      envFollowUp.subTitleBtn.style.getPropertyValue("anchor-name"),
      "",
      `15m-iii (msg=${includeMessage}): early sync ack immediately clears anchor`
    );

    envFollowUp.subWin.eval(COMMENTS_SRC);
    assert.equal(envFollowUp.subComposer.matches(":popover-open"), false, `15m-iii (msg=${includeMessage}): handoff keeps stale morphed popover closed`);
    assert.equal(envFollowUp.subTextarea.value, "", `15m-iii (msg=${includeMessage}): handoff keeps stale morphed textarea cleared`);
    assert.equal(envFollowUp.subTextarea.readOnly, true, `15m-iii (msg=${includeMessage}): handoff keeps readOnly`);

    envFollowUp.subClick(envFollowUp.subTitleBtn);
    assert.equal(envFollowUp.subTextarea.value, "", `15m-iii (msg=${includeMessage}): Doc B Title opens empty`);

    envFollowUp.subPatchIdentity("doc-a");
    envFollowUp.subClick(envFollowUp.subTitleBtn);
    assert.equal(
      envFollowUp.subTextarea.value,
      "Follow-up before morph",
      `15m-iii (msg=${includeMessage}): genuine pre-morph follow-up edit survives ack and handoff`
    );

    // 15m-iv. Early submit -> morph Doc B -> load bp-desk-comments.js BEFORE ack -> ack arrives:
    for (const withFollowUp of [false, true]) {
      const envLateAck = createDelayedLoadEnv();
      envLateAck.subWin.eval(FIELD_ACTIONS_SRC);
      envLateAck.subClick(envLateAck.subTitleBtn);
      envLateAck.subType("First sent msg");
      envLateAck.subComposer.querySelector('button[type="submit"]').click();
      if (withFollowUp) envLateAck.subType("Follow-up before morph");
      envLateAck.subPatchIdentity("doc-b");

      envLateAck.subWin.eval(COMMENTS_SRC);
      assert.equal(envLateAck.subComposer.matches(":popover-open"), false);
      assert.equal(envLateAck.subTextarea.value, "");

      const lateDetail = includeMessage
        ? { field: "title", identity: "doc-a", message: "First sent msg" }
        : { field: "title", identity: "doc-a" };
      envLateAck.subWin.dispatchEvent(new envLateAck.subWin.CustomEvent("phx:desk:comment-posted", { detail: lateDetail }));
      envLateAck.flushSubRaf();

      envLateAck.subPatchIdentity("doc-a");
      envLateAck.subClick(envLateAck.subTitleBtn);
      assert.equal(
        envLateAck.subTextarea.value,
        withFollowUp ? "Follow-up before morph" : "",
        `15m-iv (msg=${includeMessage}, followUp=${withFollowUp}): post-handoff ack clears or preserves accurately`
      );
    }
  }

  // 15m-v. Defense-in-depth: adoptOpenComposer() never resurrects text.value from an
  //        already-acked early state or legacy __bpDeskCommentOpened morph fallback.
  for (const fallbackKind of ["early-state", "legacy-opened"]) {
    const envFallback = createDelayedLoadEnv();
    envFallback.subComposer.showPopover();
    envFallback.subFieldInput.value = "title";
    envFallback.subFieldInput.setAttribute("value", "title");
    envFallback.subTextarea.value = "Stale acked DOM text";
    envFallback.subPatchIdentity("doc-b");
    if (fallbackKind === "early-state") {
      envFallback.subWin.__bpDeskCommentState = {
        drafts: Object.create(null),
        pendingEdited: Object.create(null),
        box: envFallback.subComposer,
        activeDoc: "doc-a",
        activeKey: "doc-a\0title",
        activeText: envFallback.subTextarea,
      };
    } else {
      envFallback.subWin.__bpDeskCommentOpened = {
        box: envFallback.subComposer,
        doc: "doc-a",
        field: "title",
      };
    }

    envFallback.subWin.eval(COMMENTS_SRC);
    assert.equal(envFallback.subComposer.matches(":popover-open"), false, `15m-v (${fallbackKind}): closes stale morphed popover`);
    assert.equal(envFallback.subTextarea.value, "", `15m-v (${fallbackKind}): clears stale textarea`);
    assert.equal(envFallback.subTextarea.readOnly, true, `15m-v (${fallbackKind}): restores readOnly`);

    envFallback.subPatchIdentity("doc-a");
    envFallback.subClick(envFallback.subTitleBtn);
    assert.equal(envFallback.subTextarea.value, "", `15m-v (${fallbackKind}): never resurrects stale DOM text into Doc A draft`);
  }

  // 15n. P2: Full-script synchronous morph + ack with follow-up edit, early-only MutationObserver
  //      auto-close on morph without ack, and zero leaked MutationObservers across handoff.
  for (const includeMessage of [true, false]) {
    const envFullFollow = createDelayedLoadEnv();
    envFullFollow.subWin.eval(COMMENTS_SRC);
    envFullFollow.subClick(envFullFollow.subTitleBtn);
    envFullFollow.subType("First sent msg");
    envFullFollow.subComposer.querySelector('button[type="submit"]').click();
    assert.equal(envFullFollow.subSubmits.length, 1);

    envFullFollow.subType("Follow-up before morph");
    envFullFollow.subPatchIdentity("doc-b");

    const detail = includeMessage
      ? { field: "title", identity: "doc-a", message: "First sent msg" }
      : { field: "title", identity: "doc-a" };
    envFullFollow.subWin.dispatchEvent(new envFullFollow.subWin.CustomEvent("phx:desk:comment-posted", { detail }));
    envFullFollow.flushSubRaf();

    assert.equal(
      envFullFollow.subComposer.matches(":popover-open"),
      false,
      `15n full-script (msg=${includeMessage}): sync ack immediately closes morphed popover`
    );
    assert.equal(
      envFullFollow.subTextarea.value,
      "",
      `15n full-script (msg=${includeMessage}): sync ack immediately clears morphed textarea`
    );
    assert.equal(
      envFullFollow.subTextarea.readOnly,
      true,
      `15n full-script (msg=${includeMessage}): sync ack immediately restores readOnly`
    );
    assert.equal(
      envFullFollow.subFieldInput.value,
      "",
      `15n full-script (msg=${includeMessage}): sync ack immediately clears field input`
    );
    assert.equal(
      envFullFollow.subTitleBtn.style.getPropertyValue("anchor-name"),
      "",
      `15n full-script (msg=${includeMessage}): sync ack immediately clears anchor`
    );

    envFullFollow.subClick(envFullFollow.subTitleBtn);
    assert.equal(envFullFollow.subTextarea.value, "", `15n full-script (msg=${includeMessage}): Doc B Title opens empty`);

    envFullFollow.subPatchIdentity("doc-a");
    envFullFollow.subClick(envFullFollow.subTitleBtn);
    assert.equal(
      envFullFollow.subTextarea.value,
      "Follow-up before morph",
      `15n full-script (msg=${includeMessage}): Doc A follow-up draft preserved`
    );
  }

  {
    const installObserverTracker = (win) => {
      const OrigMO = win.MutationObserver;
      const active = new Set();
      win.MutationObserver = class TrackedSubMO extends OrigMO {
        observe(target, opts) {
          active.add(this);
          return super.observe(target, opts);
        }
        disconnect() {
          active.delete(this);
          return super.disconnect();
        }
      };
      return active;
    };

    // 15n-i. Early-only MutationObserver flush on morph WITHOUT ack closes, clears, locks, preserves draft:
    const envEarlyMO = createDelayedLoadEnv();
    const activeMO = installObserverTracker(envEarlyMO.subWin);
    envEarlyMO.subWin.eval(FIELD_ACTIONS_SRC);
    envEarlyMO.subClick(envEarlyMO.subTitleBtn);
    envEarlyMO.subType("Early draft before morph");
    assert.equal(activeMO.size, 1, "15n-i: early identity observer active while open");

    envEarlyMO.subPatchIdentity("doc-b");
    await Promise.resolve();
    await Promise.resolve();

    assert.equal(envEarlyMO.subComposer.matches(":popover-open"), false, "15n-i: early MO closes morphed popover");
    assert.equal(envEarlyMO.subTextarea.value, "", "15n-i: early MO clears morphed textarea");
    assert.equal(envEarlyMO.subTextarea.readOnly, true, "15n-i: early MO restores readOnly");
    assert.equal(envEarlyMO.subFieldInput.value, "", "15n-i: early MO clears field input");
    assert.equal(envEarlyMO.subTitleBtn.style.getPropertyValue("anchor-name"), "", "15n-i: early MO clears anchor");
    assert.equal(activeMO.size, 0, "15n-i: early MO disconnects after resetting stale composer");

    envEarlyMO.subClick(envEarlyMO.subTitleBtn);
    assert.equal(envEarlyMO.subTextarea.value, "", "15n-i: Doc B Title opens empty");
    envEarlyMO.subPatchIdentity("doc-a");
    envEarlyMO.subClick(envEarlyMO.subTitleBtn);
    assert.equal(envEarlyMO.subTextarea.value, "Early draft before morph", "15n-i: Doc A draft preserved");

    // 15n-ii. Handoff to bp-desk-comments.js invokes early.stopWatch() with zero leaked observers:
    const envHandoff = createDelayedLoadEnv();
    const handoffMO = installObserverTracker(envHandoff.subWin);
    envHandoff.subWin.eval(FIELD_ACTIONS_SRC);
    envHandoff.subClick(envHandoff.subTitleBtn);
    envHandoff.subType("Draft across handoff");
    assert.equal(handoffMO.size, 1, "15n-ii: early observer active before handoff");
    assert.equal(typeof envHandoff.subWin.__bpDeskCommentState.stopWatch, "function", "15n-ii: early.stopWatch registered");

    envHandoff.subWin.eval(COMMENTS_SRC);
    assert.equal(handoffMO.size, 1, "15n-ii: handoff stops early observer so only comments.js observer remains");

    envHandoff.subComposer.hidePopover();
    const toggleClose = new envHandoff.subWin.Event("toggle");
    toggleClose.newState = "closed";
    envHandoff.subComposer.dispatchEvent(toggleClose);
    assert.equal(handoffMO.size, 0, "15n-ii: zero leaked MutationObservers after closing post-handoff composer");

    // 15n-iii. Early-only toggle closed and ancestor removal disconnect early observer cleanly:
    const envEarlyClose = createDelayedLoadEnv();
    const closeMO = installObserverTracker(envEarlyClose.subWin);
    envEarlyClose.subWin.eval(FIELD_ACTIONS_SRC);
    envEarlyClose.subClick(envEarlyClose.subTitleBtn);
    assert.equal(closeMO.size, 1, "15n-iii: early observer active");
    envEarlyClose.subComposer.hidePopover();
    const earlyToggleClose = new envEarlyClose.subWin.Event("toggle");
    earlyToggleClose.newState = "closed";
    envEarlyClose.subComposer.dispatchEvent(earlyToggleClose);
    assert.equal(closeMO.size, 0, "15n-iii: early observer disconnects on toggle closed");

    const panel = envEarlyClose.subDoc.createElement("div");
    panel.appendChild(envEarlyClose.subComposer);
    envEarlyClose.subDoc.body.appendChild(panel);
    envEarlyClose.subClick(envEarlyClose.subTitleBtn);
    assert.equal(closeMO.size, 1, "15n-iii: early observer re-arms inside ancestor panel");
    panel.remove();
    await Promise.resolve();
    await Promise.resolve();
    assert.equal(closeMO.size, 0, "15n-iii: early observer disconnects on ancestor removal");
  }

  // 15o. P3: Early-only Enter submits bound non-empty draft, ignores Shift+Enter,
  //      cancels blank Enter without submitting, and resets/closes morphed or unbound Enter.
  {
    const envEnter = createDelayedLoadEnv();
    envEnter.subWin.eval(FIELD_ACTIONS_SRC);
    envEnter.subClick(envEnter.subTitleBtn);
    envEnter.subType("Early Enter comment");

    // Shift+Enter does not submit or preventDefault:
    const shiftEnter = new envEnter.subWin.KeyboardEvent("keydown", {
      key: "Enter",
      shiftKey: true,
      bubbles: true,
      cancelable: true,
    });
    envEnter.subTextarea.dispatchEvent(shiftEnter);
    assert.equal(shiftEnter.defaultPrevented, false, "15o: Shift+Enter is not prevented");
    assert.equal(envEnter.subSubmits.length, 0, "15o: Shift+Enter does not submit");

    // Bound non-empty Enter submits once and cancels key event:
    const boundEnter = new envEnter.subWin.KeyboardEvent("keydown", {
      key: "Enter",
      bubbles: true,
      cancelable: true,
    });
    envEnter.subTextarea.dispatchEvent(boundEnter);
    assert.equal(boundEnter.defaultPrevented, true, "15o: bound Enter cancels key event");
    assert.equal(envEnter.subSubmits.length, 1, "15o: bound Enter submits once");
    assert.deepEqual(envEnter.subSubmits[0], {
      _bp_doc: "doc-a",
      field: "title",
      message: "Early Enter comment",
    });

    // Blank Enter cancels key event without submitting:
    envEnter.subType("   ");
    const blankEnter = new envEnter.subWin.KeyboardEvent("keydown", {
      key: "Enter",
      bubbles: true,
      cancelable: true,
    });
    envEnter.subTextarea.dispatchEvent(blankEnter);
    assert.equal(blankEnter.defaultPrevented, true, "15o: blank Enter cancels key event");
    assert.equal(envEnter.subSubmits.length, 1, "15o: blank Enter does not submit");
    assert.equal(envEnter.subComposer.matches(":popover-open"), true, "15o: blank Enter keeps composer open");

    // Morphed Enter resets & closes without submitting while preserving Doc A's draft:
    envEnter.subType("Doc A draft before morph");
    envEnter.subPatchIdentity("doc-b");
    const morphedEnter = new envEnter.subWin.KeyboardEvent("keydown", {
      key: "Enter",
      bubbles: true,
      cancelable: true,
    });
    envEnter.subTextarea.dispatchEvent(morphedEnter);
    assert.equal(morphedEnter.defaultPrevented, true, "15o: morphed Enter cancels key event");
    assert.equal(envEnter.subSubmits.length, 1, "15o: morphed Enter does not submit");
    assert.equal(envEnter.subComposer.matches(":popover-open"), false, "15o: morphed Enter closes popover");
    assert.equal(envEnter.subTextarea.value, "", "15o: morphed Enter clears textarea");
    assert.equal(envEnter.subTextarea.readOnly, true, "15o: morphed Enter restores readOnly");
    assert.equal(envEnter.subFieldInput.value, "", "15o: morphed Enter clears field input");
    assert.equal(envEnter.subTitleBtn.style.getPropertyValue("anchor-name"), "", "15o: morphed Enter clears anchor");

    envEnter.subPatchIdentity("doc-a");
    envEnter.subClick(envEnter.subTitleBtn);
    assert.equal(envEnter.subTextarea.value, "Doc A draft before morph", "15o: morphed Enter preserves Doc A draft");

    // Unbound (closed or fieldless) Enter resets & closes without submitting:
    envEnter.subComposer.hidePopover();
    envEnter.subComposer.showPopover();
    envEnter.subFieldInput.value = "";
    envEnter.subFieldInput.setAttribute("value", "");
    envEnter.subTextarea.value = "Unbound text";
    envEnter.subTextarea.readOnly = false;
    const unboundEnter = new envEnter.subWin.KeyboardEvent("keydown", {
      key: "Enter",
      bubbles: true,
      cancelable: true,
    });
    envEnter.subTextarea.dispatchEvent(unboundEnter);
    assert.equal(unboundEnter.defaultPrevented, true, "15o: unbound Enter cancels key event");
    assert.equal(envEnter.subSubmits.length, 1, "15o: unbound Enter does not submit");
    assert.equal(envEnter.subComposer.matches(":popover-open"), false, "15o: unbound Enter closes popover");
    assert.equal(envEnter.subTextarea.value, "", "15o: unbound Enter clears textarea");
    assert.equal(envEnter.subTextarea.readOnly, true, "15o: unbound Enter restores readOnly");
  }

  // 15p. P2: IME candidate confirmation (compositionend + keydown Enter with isComposing:false, keyCode:229)
  //      must neither cancel the key event nor submit in both early-only and loaded handlers.
  for (const mode of ["early", "loaded"]) {
    const envIme = createDelayedLoadEnv();
    envIme.subWin.eval(mode === "early" ? FIELD_ACTIONS_SRC : COMMENTS_SRC);
    envIme.subClick(envIme.subTitleBtn);
    envIme.subType("日本語");

    const CompEvent = envIme.subWin.CompositionEvent || envIme.subWin.Event;
    envIme.subTextarea.dispatchEvent(new CompEvent("compositionend", { bubbles: true, data: "日本語" }));

    const imeEnter = new envIme.subWin.KeyboardEvent("keydown", {
      key: "Enter",
      isComposing: false,
      keyCode: 229,
      bubbles: true,
      cancelable: true,
    });
    envIme.subTextarea.dispatchEvent(imeEnter);
    assert.equal(imeEnter.defaultPrevented, false, `15p (${mode}): IME keyCode 229 Enter is not canceled`);
    assert.equal(envIme.subSubmits.length, 0, `15p (${mode}): IME keyCode 229 Enter does not submit`);
    assert.equal(envIme.subComposer.matches(":popover-open"), true, `15p (${mode}): IME Enter keeps composer open`);
    assert.equal(envIme.subTextarea.value, "日本語", `15p (${mode}): IME Enter preserves textarea text`);

    const plainEnter = new envIme.subWin.KeyboardEvent("keydown", {
      key: "Enter",
      isComposing: false,
      keyCode: 13,
      bubbles: true,
      cancelable: true,
    });
    envIme.subTextarea.dispatchEvent(plainEnter);
    assert.equal(plainEnter.defaultPrevented, true, `15p (${mode}): plain Enter after IME cancels key event`);
    assert.equal(envIme.subSubmits.length, 1, `15p (${mode}): plain Enter after IME submits once`);
    assert.deepEqual(envIme.subSubmits[0], {
      _bp_doc: "doc-a",
      field: "title",
      message: "日本語",
    });
  }

  // 15q. P3: Replacing only [data-desk-comment-identity] inside composer (Doc A -> Doc B)
  //      immediately closes, clears, and locks (readOnly) the stale composer in early-only,
  //      loaded, and post-handoff paths while preserving Doc A's draft and leaking zero observers.
  {
    const trackObservers = (win) => {
      const OrigMO = win.MutationObserver;
      const active = new Set();
      win.MutationObserver = class TrackedIdentityReplaceMO extends OrigMO {
        observe(target, opts) {
          active.add(this);
          return super.observe(target, opts);
        }
        disconnect() {
          active.delete(this);
          return super.disconnect();
        }
      };
      return active;
    };

    const replaceIdentityNode = (env, identity) => {
      const oldId = env.subComposer.querySelector("[data-desk-comment-identity]");
      const freshId = env.subDoc.createElement("input");
      freshId.type = "hidden";
      freshId.name = "_bp_doc";
      freshId.setAttribute("value", identity);
      freshId.value = identity;
      freshId.setAttribute("data-desk-comment-identity", "");
      oldId.replaceWith(freshId);
      return freshId;
    };

    for (const mode of ["early", "loaded", "handoff"]) {
      const envRep = createDelayedLoadEnv();
      const activeMO = trackObservers(envRep.subWin);
      if (mode === "loaded") {
        envRep.subWin.eval(COMMENTS_SRC);
      } else {
        envRep.subWin.eval(FIELD_ACTIONS_SRC);
      }
      envRep.subClick(envRep.subTitleBtn);
      envRep.subType(`Doc A draft (${mode})`);
      if (mode === "handoff") {
        envRep.subWin.eval(COMMENTS_SRC);
      }
      assert.equal(activeMO.size, 1, `15q (${mode}): single identity observer active while open`);
      assert.equal(envRep.subTextarea.readOnly, false, `15q (${mode}): textarea unlocked while open`);

      replaceIdentityNode(envRep, "doc-b");
      await Promise.resolve();
      await Promise.resolve();

      assert.equal(envRep.subComposer.matches(":popover-open"), false, `15q (${mode}): replacing identity node closes composer`);
      assert.equal(envRep.subTextarea.value, "", `15q (${mode}): replacing identity node clears textarea`);
      assert.equal(envRep.subTextarea.readOnly, true, `15q (${mode}): replacing identity node locks readOnly`);
      assert.equal(envRep.subTextarea.hasAttribute("readonly"), true, `15q (${mode}): replacing identity node sets readonly attr`);
      assert.equal(envRep.subFieldInput.value, "", `15q (${mode}): replacing identity node clears field input`);
      assert.equal(envRep.subTitleBtn.style.getPropertyValue("anchor-name"), "", `15q (${mode}): replacing identity node clears anchor`);
      assert.equal(activeMO.size, 0, `15q (${mode}): replacing identity node disconnects observer cleanly`);

      // Doc B opens empty, Doc A draft stays preserved:
      envRep.subClick(envRep.subTitleBtn);
      assert.equal(envRep.subTextarea.value, "", `15q (${mode}): Doc B Title opens empty`);
      assert.equal(activeMO.size, 1, `15q (${mode}): observer re-arms on Doc B`);

      // Toggle close disconnects cleanly:
      envRep.subComposer.hidePopover();
      const toggleClose = new envRep.subWin.Event("toggle");
      toggleClose.newState = "closed";
      envRep.subComposer.dispatchEvent(toggleClose);
      assert.equal(activeMO.size, 0, `15q (${mode}): zero leaked observers after toggle close`);

      // Switch back to Doc A via identity node replacement and verify draft preserved:
      replaceIdentityNode(envRep, "doc-a");
      envRep.subClick(envRep.subTitleBtn);
      assert.equal(envRep.subTextarea.value, `Doc A draft (${mode})`, `15q (${mode}): Doc A draft preserved`);
      assert.equal(activeMO.size, 1, `15q (${mode}): observer active on Doc A reopen`);

      // Ancestor removal disconnects cleanly:
      envRep.subComposer.hidePopover();
      const panel = envRep.subDoc.createElement("div");
      panel.appendChild(envRep.subComposer);
      envRep.subDoc.body.appendChild(panel);
      envRep.subClick(envRep.subTitleBtn);
      assert.equal(envRep.subComposer.matches(":popover-open"), true, `15q (${mode}): composer open inside ancestor panel`);
      assert.equal(activeMO.size, 1, `15q (${mode}): observer armed inside ancestor panel`);
      panel.remove();
      await Promise.resolve();
      await Promise.resolve();
      assert.equal(activeMO.size, 0, `15q (${mode}): zero leaked observers after ancestor removal`);
    }
  }
}

// 16. P3-1: Removing an open composer or closing via toggle disconnects identityObserver cleanly.
{
  const OrigMutationObserver = window.MutationObserver;
  const activeObservers = new Set();
  let callbackInvocations = 0;
  window.MutationObserver = class TrackedMutationObserver extends OrigMutationObserver {
    constructor(cb) {
      super((records, obs) => {
        callbackInvocations += 1;
        return cb(records, obs);
      });
    }
    observe(target, opts) {
      activeObservers.add(this);
      return super.observe(target, opts);
    }
    disconnect() {
      activeObservers.delete(this);
      return super.disconnect();
    }
  };

  try {
    // 16a. Removing open composer from DOM disconnects identityObserver:
    dismissComposer();
    replaceComposer("doc-a");
    clickButton(titleBtn);
    typeDraft("Draft before removal");
    assert.equal(activeObservers.size, 1, "P3-1 removal: identityObserver active while open");

    const detachedBox = composer;
    const detachedIdentity = identityInput;
    const detachedText = textarea;
    detachedBox.remove();
    await Promise.resolve();
    await Promise.resolve();

    assert.equal(activeObservers.size, 0, "P3-1 removal: identityObserver disconnected when composer removed");
    const callsAfterRemove = callbackInvocations;
    detachedIdentity.setAttribute("value", "doc-b");
    await Promise.resolve();
    await Promise.resolve();
    assert.equal(callbackInvocations, callsAfterRemove, "P3-1 removal: detached identity mutation triggers nothing");
    assert.equal(detachedText.value, "Draft before removal", "P3-1 removal: detached textarea untouched");

    // Re-insert composer and ensure saved draft was NOT deleted by removal:
    const tpl = document.createElement("template");
    tpl.innerHTML = composerMarkup("doc-a");
    composer = tpl.content.firstElementChild;
    document.body.appendChild(composer);
    identityInput = composer.querySelector("[data-desk-comment-identity]");
    fieldInput = composer.querySelector("[data-desk-comment-for]");
    textarea = composer.querySelector("textarea");
    clickButton(titleBtn);
    assert.equal(textarea.value, "Draft before removal", "P3-1 removal: cached draft preserved after DOM removal");

    // 16b. Closing via toggle (newState === "closed") disconnects identityObserver:
    assert.equal(activeObservers.size, 1, "P3-1 toggle: identityObserver active while open");
    composer.hidePopover();
    const toggleClose = new window.Event("toggle");
    toggleClose.newState = "closed";
    composer.dispatchEvent(toggleClose);

    assert.equal(activeObservers.size, 0, "P3-1 toggle: identityObserver disconnected on toggle closed");
    const callsAfterClose = callbackInvocations;
    identityInput.setAttribute("value", "doc-b");
    await Promise.resolve();
    await Promise.resolve();
    assert.equal(callbackInvocations, callsAfterClose, "P3-1 toggle: identity mutation after close triggers nothing");
    assert.equal(textarea.value, "Draft before removal", "P3-1 toggle: textarea untouched after close");

    // 16c. P3: Removing an outer ancestor panel containing the open composer disconnects identityObserver:
    dismissComposer();
    composer.remove();
    const deskPanel = document.createElement("div");
    deskPanel.id = "desk-panel";
    const innerWrapper = document.createElement("div");
    innerWrapper.innerHTML = composerMarkup("doc-a");
    deskPanel.appendChild(innerWrapper);
    document.body.appendChild(deskPanel);
    composer = document.getElementById("field-comment-composer");
    identityInput = composer.querySelector("[data-desk-comment-identity]");
    fieldInput = composer.querySelector("[data-desk-comment-for]");
    textarea = composer.querySelector("textarea");

    clickButton(titleBtn);
    typeDraft("Draft inside outer panel");
    assert.equal(activeObservers.size, 1, "P3 ancestor removal: identityObserver active while open");

    const detachedPanelIdentity = identityInput;
    deskPanel.remove();
    await Promise.resolve();
    await Promise.resolve();

    assert.equal(
      activeObservers.size,
      0,
      "P3 ancestor removal: identityObserver disconnected when outer #desk-panel removed"
    );
    const callsAfterPanelRemove = callbackInvocations;
    detachedPanelIdentity.setAttribute("value", "doc-b");
    await Promise.resolve();
    await Promise.resolve();
    assert.equal(
      callbackInvocations,
      callsAfterPanelRemove,
      "P3 ancestor removal: detached identity mutation triggers zero observer callbacks"
    );

    // Restore composer directly under body for subsequent tests:
    const restoreTpl = document.createElement("template");
    restoreTpl.innerHTML = composerMarkup("doc-a");
    composer = restoreTpl.content.firstElementChild;
    document.body.appendChild(composer);
    identityInput = composer.querySelector("[data-desk-comment-identity]");
    fieldInput = composer.querySelector("[data-desk-comment-for]");
    textarea = composer.querySelector("textarea");
  } finally {
    window.MutationObserver = OrigMutationObserver;
  }
}

// 17. P3-2: Moving focus elsewhere after phx:desk:comment-posted before rAF flushes
//     must NOT steal focus back to the field button.
{
  dismissComposer();
  replaceComposer("doc-a");
  bubbleSubmits.length = 0;

  const otherInput = document.createElement("input");
  otherInput.id = "other-desk-input";
  document.body.appendChild(otherInput);

  clickButton(titleBtn);
  textarea.focus();
  typeDraft("Ready to post");
  composer.querySelector('button[type="submit"]').click();
  assert.equal(bubbleSubmits.length, 1);

  window.dispatchEvent(
    new window.CustomEvent("phx:desk:comment-posted", {
      detail: { field: "title", identity: "doc-a", message: "Ready to post" },
    })
  );
  assert.equal(composer.matches(":popover-open"), false, "P3-2: popover closed on ack");

  otherInput.focus();
  assert.equal(document.activeElement, otherInput, "P3-2: user moved focus to other input before rAF");

  flushRaf();
  assert.equal(document.activeElement, otherInput, "P3-2: rAF does NOT steal focus back to field button");
  otherInput.remove();
}

// Comments uses the BarkUI palette and square or stitched corners.
{
  const panel = fs.readFileSync(
    path.join(API, "lib/barkpark_web/live/studio/desk/comments_panel.ex"), "utf8"
  );
  const deskStyle = fs.readFileSync(
    path.join(API, "lib/barkpark_web/live/studio/desk/style.ex"), "utf8"
  );
  for (const source of [panel, FIELD_COMMENTS_EX]) {
    const css = source.split("def css do")[1];
    assert.doesNotMatch(css, /var\(--dk-/);
    assert.doesNotMatch(css, /border-radius:\s*(?!0;|var\(--bark-corner\);)\S/);
    assert.doesNotMatch(css, /outline(?:-offset)?:\s*\d+px/);
  }
  assert.match(panel, /clip-path: var\(--bark-desk-comment-clip\)/);
  assert.match(deskStyle, /\.dk \.dk-comments-menu, \.dk \.dk-composer,[^{}]+\{\s*--bark-desk-focus-ink: var\(--bark-raised-ring-border\)/);
  assert.match(deskStyle, /:focus-visible\s*\{\s*outline: var\(--bark-desk-focus-width\) solid var\(--bark-desk-focus-ink\);\s*outline-offset: var\(--bark-desk-focus-offset\);/);
}

// A phone jump waits while the overlay hides the form, then focuses the field.
function phoneJump(pathToField, fieldId) {
  const phone = new JSDOM('<div id="desk-panes" data-skin="fjord" data-pane-editing data-pane="doc">' +
    `<form><input id="${fieldId}"></form><aside data-desk-comments-panel><button>Excerpt</button></aside></div>`,
    { runScripts: "outside-only", pretendToBeVisual: true });
  const { window: win } = phone;
  const { document: doc } = win;
  const field = doc.getElementById(fieldId);
  const overlay = doc.querySelector("[data-desk-comments-panel]");
  const frames = [];
  win.matchMedia = (query) => ({ matches: query === "(max-width: 599px)" });
  win.setTimeout = (cb) => frames.push(cb);
  field.getClientRects = () => overlay.isConnected ? [] : [{}];

  win.eval(fs.readFileSync(path.join(ASSETS, "bp-desk-validation.js"), "utf8"));
  const button = overlay.querySelector("button");
  button.focus();
  button.dispatchEvent(new win.CustomEvent("desk:goto-field", {
    bubbles: true, detail: { path: pathToField, closeComments: true },
  }));
  assert.equal(doc.activeElement, button, "focus stays on the visible control during the patch");
  assert.equal(frames.length, 1, "the jump waits for the overlay to close");
  overlay.remove();
  frames.shift()();
  assert.equal(doc.activeElement, field, `${pathToField} takes focus once the form is visible`);
  return { win, doc, overlay, frames };
}

{
  const { win, doc, overlay, frames } = phoneJump("excerpt", "excerpt");

  win.eval(FIELD_ACTIONS_SRC);
  const title = "Could not update the comment";
  const warn = () => win.dispatchEvent(new win.CustomEvent("phx:desk:field-toast", {
    detail: { tone: "warning", target: "comments", title },
  }));
  overlay.insertAdjacentHTML("beforeend", '<div data-desk-comments-warning role="alert"></div>');
  doc.getElementById("desk-panes").append(overlay);
  warn();
  const inline = overlay.querySelector("[role=alert]");
  assert.equal(inline.textContent, title);
  assert.equal(doc.querySelector(".dk-field-toast"), null);
  frames.shift()();
  assert.equal(inline.textContent, "");

  overlay.remove();
  warn();
  const warning = doc.querySelector(".dk-field-toast");
  assert.equal(warning.dataset.tone, "warning");
  assert.equal(warning.dataset.skin, "fjord");
  assert.equal(warning.getAttribute("role"), "alert");
  win.close();
}

phoneJump("excerpt.note", "excerpt%2Enote").win.close();

console.log(
  "desk comments: ok (per-field drafts across dismiss, direct switch, DOM replacement, LiveView patch & morph; stale morphed composer blocked on Enter/submit/input/MutationObserver; delayed posted scoped by doc & field without stealing focus; comment-count[popovertarget] opens & anchors)"
);
process.exit(0);
