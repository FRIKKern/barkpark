// bp-desk-comments.js: the browser half of a field's comments on the desk
// (`BarkparkWeb.Studio.Desk.FieldComments`).
//
// ONE COMPOSER. Every field's "Add comment" opens the form's one composer
// (popovertarget, the browser's). Before it opens, this writes the field it
// is for on it (the hidden `field` input), names its text box "Add comment
// to <field>", and places it under that button (CSS anchor). The server
// trusts none of it: the send names a field, checked against the schema.
//
// SEND. Enter sends, Shift+Enter is a new line, as TanStack's composer. An
// empty text sends nothing. The server answers `desk:comment-posted` with
// the field: the composer closes and empties, and the focus goes to the
// field's button, which is now the count of its open threads.
//
// A document-level listener, no phx-hook. bp-desk-field-actions.js loads it
// (the address is on the desk's root, `data-desk-comments`).
(function () {
  "use strict";
  if (window.BarkparkDeskComments) return;
  window.BarkparkDeskComments = true;

  var ANCHOR = "--dk-comment";
  var doc = window.document;
  var drafts = Object.create(null);
  var activeKey = null;

  function composer() {
    return doc.querySelector("[data-desk-comment-composer]");
  }

  function docKey(box) {
    var el = box && box.querySelector("[data-desk-comment-identity]");
    return el ? el.value || "" : "";
  }

  function currentField(box) {
    var input = box && box.querySelector("[data-desk-comment-for]");
    return (input && (input.value || input.getAttribute("value"))) || "";
  }

  function draftKey(box, field) {
    return docKey(box) + "\0" + field;
  }

  function saveDraft(key, value) {
    if (!key) return;
    if (value === "") delete drafts[key];
    else drafts[key] = value;
  }

  function anchorOn(button) {
    var old = doc.querySelectorAll("[data-desk-comment-field][style*='" + ANCHOR + "']");
    for (var i = 0; i < old.length; i++) old[i].style.removeProperty("anchor-name");
    if (button) button.style.setProperty("anchor-name", ANCHOR);
  }

  // Before the browser toggles the composer: open for another field, it is
  // closed first, so this click opens it for that one.
  doc.addEventListener(
    "click",
    function (event) {
      var button = event.target.closest ? event.target.closest(".field-comments > button[popovertarget][data-desk-comment-field]") : null;
      var box = button && composer();
      if (!box) return;
      var form = box.querySelector("form");
      var input = box.querySelector("[data-desk-comment-for]");
      var text = box.querySelector("textarea");
      var name = button.getAttribute("data-desk-comment-field");
      var nextKey = draftKey(box, name);
      if (activeKey) saveDraft(activeKey, text.value);
      if (box.matches(":popover-open") && activeKey !== nextKey) box.hidePopover();
      activeKey = nextKey;
      var saved = drafts[nextKey] || "";
      if (text.value !== saved) text.value = saved;
      input.setAttribute("value", name);
      input.value = name;
      var label = (form.getAttribute("data-desk-label") || "%{field}").replace("%{field}", button.getAttribute("data-desk-comment-title") || name);
      text.setAttribute("aria-label", label);
      text.setAttribute("placeholder", label);
      anchorOn(button);
    },
    true
  );

  doc.addEventListener("input", function (event) {
    var text = event.target;
    if (!text || !text.closest || !text.closest("[data-desk-comment-composer] textarea")) return;
    var box = composer();
    if (!box) return;
    var key = activeKey || (currentField(box) ? draftKey(box, currentField(box)) : null);
    saveDraft(key, text.value);
  });

  doc.addEventListener("keydown", function (event) {
    var text = event.target;
    if (event.key !== "Enter" || event.shiftKey || event.isComposing) return;
    if (!text.closest || !text.closest("[data-desk-comment-composer] textarea")) return;
    event.preventDefault();
    if (text.value.trim() && text.form) text.form.requestSubmit();
  });

  window.addEventListener("phx:desk:comment-posted", function (event) {
    var box = composer();
    var name = event.detail && event.detail.field;
    if (!box) return;
    var postedKey = name ? draftKey(box, name) : null;
    if (postedKey) delete drafts[postedKey];
    var text = box.querySelector("textarea");
    if (text && (!name || currentField(box) === name)) text.value = "";
    if (postedKey && activeKey === postedKey) activeKey = null;
    if (box.matches(":popover-open")) box.hidePopover();
    anchorOn(null);
    // After the patch that drew the count in the button's place.
    window.requestAnimationFrame(function () {
      var button = doc.getElementById("field-comments-" + name + "-button");
      if (button) button.focus();
    });
  });
})();
