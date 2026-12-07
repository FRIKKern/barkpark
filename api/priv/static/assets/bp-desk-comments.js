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
  var activeDoc = null;
  var activeText = null;
  var identityObserver = null;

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

  function boundToActive(box, text) {
    return (
      Boolean(activeKey) &&
      activeDoc !== null &&
      text === activeText &&
      box.matches(":popover-open") &&
      docKey(box) === activeDoc &&
      currentField(box) !== "" &&
      draftKey(box, currentField(box)) === activeKey
    );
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

  function resetStaleComposer(box) {
    if (identityObserver) {
      identityObserver.disconnect();
      identityObserver = null;
    }
    var text = box && box.querySelector("textarea");
    if (text) text.value = "";
    if (box && box.matches(":popover-open")) box.hidePopover();
    anchorOn(null);
    activeKey = null;
    activeDoc = null;
    activeText = null;
  }

  function watchIdentity(box) {
    if (identityObserver) {
      identityObserver.disconnect();
      identityObserver = null;
    }
    if (!window.MutationObserver || !box) return;
    var identity = box.querySelector("[data-desk-comment-identity]");
    if (!identity) return;
    identityObserver = new window.MutationObserver(function () {
      var liveBox = composer();
      if (activeDoc !== null && (!liveBox || docKey(liveBox) !== activeDoc)) {
        resetStaleComposer(liveBox || box);
      }
    });
    identityObserver.observe(identity, { attributes: true, attributeFilter: ["value"] });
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
      if (boundToActive(box, text) && text.value !== "") saveDraft(activeKey, text.value);
      if (box.matches(":popover-open") && activeKey !== nextKey) box.hidePopover();
      activeDoc = docKey(box);
      activeKey = nextKey;
      activeText = text;
      watchIdentity(box);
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
    if (activeDoc !== null && docKey(box) !== activeDoc) {
      resetStaleComposer(box);
      return;
    }
    var field = currentField(box);
    var key = field ? draftKey(box, field) : null;
    if (!key) return;
    activeDoc = docKey(box);
    activeKey = key;
    activeText = text;
    saveDraft(key, text.value);
  });

  doc.addEventListener("keydown", function (event) {
    var text = event.target;
    if (event.key !== "Enter" || event.shiftKey || event.isComposing) return;
    if (!text.closest || !text.closest("[data-desk-comment-composer] textarea")) return;
    var box = composer();
    if (!box || !boundToActive(box, text)) {
      event.preventDefault();
      resetStaleComposer(box);
      return;
    }
    event.preventDefault();
    if (text.value.trim() && text.form) text.form.requestSubmit();
  });

  doc.addEventListener(
    "submit",
    function (event) {
      var form = event.target;
      if (!form || !form.matches || !form.matches("[data-desk-comment-composer] form")) return;
      var box = composer();
      var text = box && box.querySelector("textarea");
      if (!box || !text || !boundToActive(box, text)) {
        event.preventDefault();
        event.stopImmediatePropagation();
        resetStaleComposer(box);
        return;
      }
    },
    true
  );

  window.addEventListener("phx:desk:comment-posted", function (event) {
    var box = composer();
    var detail = event.detail || {};
    var name = detail.field;
    var postedDoc = typeof detail.identity === "string" ? detail.identity : box ? docKey(box) : "";
    var postedKey = name ? postedDoc + "\0" + name : null;
    if (postedKey) delete drafts[postedKey];
    if (!box) return;
    var sameDoc = typeof detail.identity !== "string" || docKey(box) === detail.identity;
    var sameField = sameDoc && (!name || currentField(box) === name);
    if (!sameField) return;
    var text = box.querySelector("textarea");
    if (text) text.value = "";
    if (postedKey && activeKey === postedKey) {
      if (identityObserver) {
        identityObserver.disconnect();
        identityObserver = null;
      }
      activeKey = null;
      activeDoc = null;
      activeText = null;
    }
    var wasOpen = box.matches(":popover-open");
    if (wasOpen) box.hidePopover();
    anchorOn(null);
    // After the patch that drew the count in the button's place.
    if (wasOpen && name) {
      window.requestAnimationFrame(function () {
        var liveBox = composer();
        if (!liveBox || liveBox.matches(":popover-open")) return;
        if (typeof detail.identity === "string" && docKey(liveBox) !== detail.identity) return;
        var button = doc.getElementById("field-comments-" + name + "-button");
        if (button) button.focus();
      });
    }
  });
})();
