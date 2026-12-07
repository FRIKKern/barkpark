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
import { JSDOM } from "./jsdom.mjs";

const dom = new JSDOM("<!doctype html><html><head></head><body></body></html>", {
  pretendToBeVisual: true,
  url: "http://localhost/w/acme/p/web/d/production/studio/_desk/post;post-1",
});
const { window } = dom;
globalThis.window = window;
globalThis.document = window.document;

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
  return (
    `<div id="field-comment-composer" popover class="dk-comment-popover" data-desk-comment-composer>` +
    `<form phx-submit="desk-comment-post" class="dk-composer" data-desk-label="Add comment to %{field}">` +
    `<input type="hidden" name="_bp_doc" value="${identity}" data-desk-comment-identity />` +
    `<input type="hidden" name="field" value="" data-desk-comment-for />` +
    `<textarea name="message" rows="1" aria-label="Add comment"></textarea>` +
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

console.log(
  "desk comments: ok (per-field drafts across dismiss, direct switch, DOM replacement & morph; delayed posted scoped by doc & field without stealing focus; comment-count[popovertarget] opens & anchors)"
);
process.exit(0);
