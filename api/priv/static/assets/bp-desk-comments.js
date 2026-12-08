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
  var pendingEdited = Object.create(null);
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

  function stopWatchingIdentity() {
    if (identityObserver) {
      identityObserver.disconnect();
      identityObserver = null;
    }
  }

  function unlockTextarea(text) {
    if (!text) return;
    text.readOnly = false;
    text.removeAttribute("readonly");
  }

  function lockTextarea(text) {
    if (!text) return;
    text.readOnly = true;
    text.setAttribute("readonly", "");
  }

  function resetStaleComposer(box) {
    stopWatchingIdentity();
    var text = box && box.querySelector("textarea");
    var input = box && box.querySelector("[data-desk-comment-for]");
    if (text) {
      text.value = "";
      lockTextarea(text);
    }
    if (input) {
      input.value = "";
      input.setAttribute("value", "");
    }
    if (box && box.matches(":popover-open")) box.hidePopover();
    anchorOn(null);
    activeKey = null;
    activeDoc = null;
    activeText = null;
  }

  function watchIdentity(box) {
    stopWatchingIdentity();
    if (!window.MutationObserver || !box) return;
    identityObserver = new window.MutationObserver(function () {
      if (!box.isConnected) {
        stopWatchingIdentity();
        activeKey = null;
        activeDoc = null;
        activeText = null;
        return;
      }
      var liveBox = composer();
      if (activeDoc !== null && (!liveBox || docKey(liveBox) !== activeDoc)) {
        resetStaleComposer(liveBox || box);
      }
    });
    identityObserver.observe(box, {
      childList: true,
      subtree: true,
      attributes: true,
      attributeFilter: ["value"],
    });
    for (var p = box.parentNode; p && p.nodeType === 1; p = p.parentNode) {
      identityObserver.observe(p, { childList: true });
    }
  }

  function tryAdoptOpen(box, text) {
    var field = box && currentField(box);
    if (!box || !text || !field || activeDoc !== null || !box.matches(":popover-open")) return false;
    unlockTextarea(text);
    activeDoc = docKey(box);
    activeKey = draftKey(box, field);
    activeText = text;
    watchIdentity(box);
    if (text.value !== "") saveDraft(activeKey, text.value);
    return true;
  }

  function adoptOpenComposer() {
    var early = window.__bpDeskCommentState;
    if (early && typeof early.stopWatch === "function") early.stopWatch();
    if (early) delete window.__bpDeskCommentState;
    var pending = window.__bpDeskCommentOpened;
    if (pending) delete window.__bpDeskCommentOpened;
    if (early && early.drafts) {
      for (var k in early.drafts) {
        if (Object.prototype.hasOwnProperty.call(early.drafts, k)) {
          saveDraft(k, early.drafts[k]);
        }
      }
    }
    if (early && early.pendingEdited) {
      for (var p in early.pendingEdited) {
        if (Object.prototype.hasOwnProperty.call(early.pendingEdited, p)) {
          pendingEdited[p] = Boolean(early.pendingEdited[p]);
        }
      }
    }
    var box = composer();
    if (!box || !box.matches(":popover-open")) return;
    var docNow = docKey(box);
    var text = box.querySelector("textarea");
    if (early && early.box === box && early.activeDoc !== null && early.activeDoc !== docNow) {
      resetStaleComposer(box);
      return;
    }
    var field = currentField(box) || (pending && pending.box === box ? pending.field : "");
    var input = box.querySelector("[data-desk-comment-for]");
    if (!field || !text) {
      resetStaleComposer(box);
      return;
    }
    if (pending && pending.box === box && pending.doc !== docNow) {
      resetStaleComposer(box);
      return;
    }
    if (input) {
      input.value = field;
      input.setAttribute("value", field);
    }
    unlockTextarea(text);
    activeDoc = docNow;
    activeKey = draftKey(box, field);
    activeText = text;
    watchIdentity(box);
    if (text.value !== "" && (!early || early.activeKey === activeKey)) saveDraft(activeKey, text.value);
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
      unlockTextarea(text);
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

  doc.addEventListener(
    "toggle",
    function (event) {
      var box = event.target;
      if (!box || !box.matches || !box.matches("[data-desk-comment-composer]")) return;
      if (event.newState === "closed") stopWatchingIdentity();
      else if (event.newState === "open" && activeDoc !== null) watchIdentity(box);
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
    if (Object.prototype.hasOwnProperty.call(pendingEdited, key)) pendingEdited[key] = true;
    saveDraft(key, text.value);
  });

  doc.addEventListener("keydown", function (event) {
    var text = event.target;
    if (event.key !== "Enter" || event.shiftKey || event.isComposing || event.keyCode === 229 || event.which === 229) {
      return;
    }
    if (!text.closest || !text.closest("[data-desk-comment-composer] textarea")) return;
    var box = composer();
    if (!box) {
      event.preventDefault();
      return;
    }
    if (!boundToActive(box, text) && !tryAdoptOpen(box, text)) {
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
      if (!box || !text) {
        event.preventDefault();
        event.stopImmediatePropagation();
        return;
      }
      if (!boundToActive(box, text) && !tryAdoptOpen(box, text)) {
        event.preventDefault();
        event.stopImmediatePropagation();
        resetStaleComposer(box);
        return;
      }
      if (text.value.trim()) pendingEdited[activeKey] = false;
    },
    true
  );

  // The inspector may arrive in the patch after the click or post event.
  function reveal(name, identity, tries) {
    if (docKey(composer()) !== identity) return;
    var group = doc.querySelector("[data-desk-comments-panel] .dk-comment-group[data-focused]");
    if (group && group.getAttribute("data-field") === name) {
      group.scrollIntoView({ block: "nearest" });
    } else if (tries > 0) {
      window.setTimeout(function () { reveal(name, identity, tries - 1); }, 50);
    }
  }

  doc.addEventListener("click", function (event) {
    var count = event.target.closest ? event.target.closest(".field-comments > .comment-count[data-desk-comment-field]:not([popovertarget])") : null;
    if (count) reveal(count.getAttribute("data-desk-comment-field"), docKey(composer()), 20);
  });

  window.addEventListener("phx:desk:comment-posted", function (event) {
    var box = composer();
    var detail = event.detail || {};
    var name = detail.field;
    var postedDoc = typeof detail.identity === "string" ? detail.identity : box ? docKey(box) : "";
    var postedKey = name ? postedDoc + "\0" + name : null;
    var sameDoc = Boolean(box) && (typeof detail.identity !== "string" || docKey(box) === detail.identity);
    var sameField = sameDoc && (!name || currentField(box) === name);
    if (sameDoc && name) reveal(name, postedDoc, 20);
    var text = box && box.querySelector("textarea");
    var input = box && box.querySelector("[data-desk-comment-for]");
    var postedMsg = typeof detail.message === "string" ? detail.message.trim() : null;
    var savedVal = postedKey && typeof drafts[postedKey] === "string" ? drafts[postedKey].trim() : "";
    var liveVal = sameField && text ? text.value.trim() : "";
    var hasUnsentEdits =
      postedMsg !== null
        ? (savedVal !== "" && savedVal !== postedMsg) || (liveVal !== "" && liveVal !== postedMsg)
        : Boolean(postedKey && pendingEdited[postedKey]);
    if (box && activeDoc !== null && docKey(box) !== activeDoc) {
      resetStaleComposer(box);
    }
    if (hasUnsentEdits) return;
    if (postedKey) {
      delete pendingEdited[postedKey];
      delete drafts[postedKey];
    }
    if (postedKey && activeKey === postedKey) {
      var staleMorphed = Boolean(box && !sameDoc && text && text === activeText);
      stopWatchingIdentity();
      if (text && text === activeText) {
        text.value = "";
        lockTextarea(text);
      } else if (activeText) {
        activeText.value = "";
        lockTextarea(activeText);
      }
      activeKey = null;
      activeDoc = null;
      activeText = null;
      if (staleMorphed) {
        if (input) {
          input.value = "";
          input.setAttribute("value", "");
        }
        if (box.matches(":popover-open")) box.hidePopover();
        anchorOn(null);
        return;
      }
    }
    if (!box || !sameField) return;
    if (text) {
      text.value = "";
      lockTextarea(text);
    }
    if (input) {
      input.value = "";
      input.setAttribute("value", "");
    }
    stopWatchingIdentity();
    activeKey = null;
    activeDoc = null;
    activeText = null;
    var wasOpen = box.matches(":popover-open");
    var hadFocus = Boolean(doc.activeElement && box.contains(doc.activeElement));
    if (wasOpen) {
      stopWatchingIdentity();
      box.hidePopover();
    }
    var afterCloseFocus = doc.activeElement;
    anchorOn(null);
    // After the patch that drew the count in the button's place.
    if (wasOpen && name && (hadFocus || !afterCloseFocus || afterCloseFocus === doc.body || afterCloseFocus === doc.documentElement)) {
      window.requestAnimationFrame(function () {
        var liveBox = composer();
        if (!liveBox || liveBox.matches(":popover-open")) return;
        if (typeof detail.identity === "string" && docKey(liveBox) !== detail.identity) return;
        var nowFocus = doc.activeElement;
        if (
          nowFocus &&
          nowFocus !== doc.body &&
          nowFocus !== doc.documentElement &&
          nowFocus !== afterCloseFocus &&
          !liveBox.contains(nowFocus)
        ) {
          return;
        }
        var button = doc.getElementById("field-comments-" + name + "-button");
        if (button) button.focus();
      });
    }
  });

  adoptOpenComposer();
})();
