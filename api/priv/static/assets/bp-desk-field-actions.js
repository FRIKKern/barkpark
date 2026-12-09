// bp-desk-field-actions.js: the browser half of a field's "Field actions"
// menu on the desk (`BarkparkWeb.Studio.Desk.FieldActions`).
//
// COPY. The menu's "Copy field" sends `desk-field-copy` itself (phx-click).
// The server answers with `desk:field-copied`: the field's value as the
// three clipboard types (Sanity's item as JSON under a web custom type, the
// same in text/html, the words in text/plain), or `empty`, the words that
// refuse an empty field. Only the browser can write the clipboard, and some
// browsers only inside the click, so the write starts in the click with a
// promise for each type and the answer settles them. An empty field rejects
// them: the clipboard keeps what it held.
//
// PASTE. Only the browser can read the clipboard, and only the server may
// write the document. So "Paste field" reads the clipboard first: Sanity's
// item under its web custom type, else the one in text/html. Anything else
// is "Nothing to paste". The item's JSON is then put on the menu item as
// `phx-value-clip` and the click is handed on, so LiveView sends
// `desk-field-paste` with it. The server checks it against the field's
// schema and saves it as a typed edit, or answers `desk:field-toast` with
// the words that refuse it. Nothing is written to the form here.
//
// A browser that will not let the page read the clipboard (permission
// denied, or no `clipboard.read` at all) is told so, and nothing is sent.
// The TanStack Studio pastes the last field copied in that browser instead
// (clipboard.ts `readKept`); that writes a value the person may have copied
// over since and cannot see, so it is not done here.
//
// The words are shown in a toast on the page's body (`.dk-field-toast`,
// `Desk.DocStyle`): a status, or an alert when something was refused. A
// copy that lands, and a paste handed to the server, take an earlier toast
// down: its words were about something else. A copy the server never
// answers says it failed.
//
// A document-level listener, no phx-hook, as bp-array-focus.js. Only the
// desk needs it, so bp-desk.js loads it when the desk mounts (the address is
// on the desk's root, `data-desk-field-actions`); the root layout has no
// script tag for it.
(function () {
  "use strict";

  var SANITY_TYPE = "web application/vnd.sanity-clipboard-item+json";
  // How long the server may take to answer a copy.
  var ANSWER_MS = 5000;
  var TOAST_MS = 5000;

  // More than the server takes (`FieldPaste`): not sent at all.
  var MAX_CLIP = 262144;

  var pending = null;
  var toastTimer = null;
  var commentsWarningTimer = null;
  // The click handed on to LiveView is this script's own.
  var passing = false;

  function toast(tone, title, description) {
    var doc = window.document;
    var el = doc.querySelector(".dk-field-toast");
    if (!el) {
      el = doc.createElement("div");
      el.className = "dk-field-toast";
      el.setAttribute("popover", "manual");
      doc.body.appendChild(el);
    }
    el.setAttribute("data-tone", tone);
    if (tone === "warning") {
      var desk = doc.getElementById("desk-panes");
      el.setAttribute("data-skin", desk?.dataset.skin || "evergreen");
    } else {
      el.removeAttribute("data-skin");
    }
    el.setAttribute("role", tone === "critical" || tone === "warning" ? "alert" : "status");
    // Shown first, then filled: the change is what a screen reader reads.
    if (el.showPopover && !el.matches(":popover-open")) el.showPopover();
    el.textContent = "";
    var strong = doc.createElement("strong");
    strong.textContent = title;
    el.appendChild(strong);
    if (description) {
      var span = doc.createElement("span");
      span.textContent = description;
      el.appendChild(span);
    }
    window.clearTimeout(toastTimer);
    toastTimer = window.setTimeout(function () {
      el.textContent = "";
      if (el.hidePopover && el.matches(":popover-open")) el.hidePopover();
    }, TOAST_MS);
  }

  function hideToast() {
    var el = window.document.querySelector(".dk-field-toast");
    window.clearTimeout(toastTimer);
    if (!el) return;
    el.textContent = "";
    if (el.hidePopover && el.matches(":popover-open")) el.hidePopover();
  }

  function blob(type, body) {
    return new Blob([body], { type: type.replace(/^web /, "") });
  }

  // The three types at once; a browser without web custom types gets the
  // item in text/html, as Sanity's; one without `write`, the words.
  function writeAll(copy) {
    var clipboard = window.navigator.clipboard;
    if (!clipboard) return Promise.reject(new Error("no clipboard"));
    var plain = function () {
      return clipboard.writeText(copy.text);
    };
    if (!clipboard.write || typeof window.ClipboardItem !== "function") return plain();
    var two = { "text/html": blob("text/html", copy.html), "text/plain": blob("text/plain", copy.text) };
    var three = { "text/html": two["text/html"], "text/plain": two["text/plain"] };
    three[SANITY_TYPE] = blob(SANITY_TYPE, copy.json);
    var write = function (types) {
      try {
        return clipboard.write([new window.ClipboardItem(types)]);
      } catch (error) {
        return Promise.reject(error);
      }
    };
    return write(three).catch(function () {
      return write(two).catch(plain);
    });
  }

  // The form has one menu for all its fields. The field it was opened for is
  // on the menu (`data-desk-field`, written by bp-desk.js); it is put on the
  // item as the item is pressed, for LiveView to send. False when the menu
  // names no field: nothing to act on.
  function named(item) {
    var menu = item.closest("[data-desk-field]");
    var field = menu ? menu.getAttribute("data-desk-field") : "";
    if (!field) return false;
    item.setAttribute("phx-value-field", field);
    return true;
  }

  // In the click: a write whose three types wait for the server's answer.
  function startCopy(item) {
    if (pending) pending.reject(new Error("superseded"));
    var answer = { field: item.getAttribute("phx-value-field"), failed: failedWords(item) };
    var data = new Promise(function (resolve, reject) {
      answer.resolve = resolve;
      answer.reject = reject;
    });
    // Settled by hand below; never an unhandled rejection.
    data.catch(function () {});
    // No answer (the server is away): the copy did not happen, and says so.
    answer.timer = window.setTimeout(function () {
      if (pending === answer) pending = null;
      answer.reject(new Error("no answer"));
      if (answer.failed) toast("critical", answer.failed);
    }, ANSWER_MS);
    answer.written = null;
    var clipboard = window.navigator.clipboard;
    if (clipboard && clipboard.write && typeof window.ClipboardItem === "function") {
      try {
        // A refused copy rejects all three; the write reads only the first.
        var part = function (type, key) {
          var body = data.then(function (copy) {
            return blob(type, copy[key]);
          });
          body.catch(function () {});
          return body;
        };
        var types = { "text/html": part("text/html", "html"), "text/plain": part("text/plain", "text") };
        types[SANITY_TYPE] = part(SANITY_TYPE, "json");
        answer.written = clipboard.write([new window.ClipboardItem(types)]);
        answer.written.catch(function () {});
      } catch (_error) {
        answer.written = null;
      }
    }
    pending = answer;
  }

  function failedWords(item) {
    var menu = item.closest("[data-desk-copy-failed]");
    return menu ? menu.getAttribute("data-desk-copy-failed") : "";
  }

  // The server's answer to the copy in flight.
  function finishCopy(detail) {
    var answer = pending;
    if (!answer || !detail || detail.field !== answer.field) return;
    pending = null;
    window.clearTimeout(answer.timer);
    if (detail.empty) {
      answer.reject(new Error("empty"));
      toast("caution", detail.empty);
      return;
    }
    answer.resolve(detail);
    // An earlier refusal ("Empty value…") is not this copy's.
    hideToast();
    // The write begun in the click, else (it was refused, or never begun) one now.
    var written = answer.written || Promise.reject(new Error("not begun"));
    written
      .catch(function () {
        return writeAll(detail);
      })
      .catch(function () {
        if (answer.failed) toast("critical", answer.failed);
      });
  }

  // The text when it is a Sanity clipboard item, else null.
  function sanityItem(json) {
    try {
      var item = JSON.parse(json);
      return item && item.type === "sanityClipboardItem" ? json : null;
    } catch (_error) {
      return null;
    }
  }

  function fromBase64(text) {
    var bytes = Uint8Array.from(window.atob(text), function (c) {
      return c.charCodeAt(0);
    });
    return new TextDecoder().decode(bytes);
  }

  function textOf(item, type) {
    return item.getType(type).then(function (body) {
      return body.text();
    });
  }

  // One clipboard item's Sanity item: under its own type, else in text/html.
  function itemJson(item) {
    var types = Array.prototype.slice.call(item.types || []);
    var own = types.indexOf(SANITY_TYPE) >= 0 ? textOf(item, SANITY_TYPE).then(sanityItem) : Promise.resolve(null);
    return own.then(function (json) {
      if (json || types.indexOf("text/html") < 0) return json;
      return textOf(item, "text/html").then(function (html) {
        var found = /data-sanity-clipboard-base64="([^"]+)"/.exec(html);
        try {
          return found ? sanityItem(fromBase64(found[1])) : null;
        } catch (_error) {
          return null;
        }
      });
    });
  }

  // What the system clipboard holds now, as a Sanity item's JSON, or null
  // for anything else. Rejects when the page may not read the clipboard.
  function readClip() {
    var clipboard = window.navigator.clipboard;
    if (!clipboard || !clipboard.read) return Promise.reject(new Error("no clipboard to read"));
    return clipboard.read().then(function (items) {
      var list = Array.prototype.slice.call(items || []);
      var next = function (at) {
        if (at >= list.length) return null;
        return itemJson(list[at]).then(function (json) {
          return json || next(at + 1);
        });
      };
      return next(0);
    });
  }

  // The click is held back, the clipboard read, and the click handed on with
  // the item on it. The menu closes by itself: the click's default is kept.
  //
  // The paste names the document of the form it was pressed in, read now:
  // the pane may open another one while the clipboard is read, and the
  // server refuses a paste pressed in another document (`PostIdentity`).
  function startPaste(item, event) {
    event.stopPropagation();
    var form = window.document.getElementById("editor-form");
    var doc = form ? form.getAttribute("phx-value-_bp_doc") : null;
    readClip().then(
      function (json) {
        if (!json) return toast("default", item.getAttribute("data-desk-nothing") || "");
        if (json.length > MAX_CLIP) return toast("critical", item.getAttribute("data-desk-invalid") || "");
        if (!item.isConnected) return;
        hideToast();
        item.setAttribute("phx-value-clip", json);
        if (doc) item.setAttribute("phx-value-_bp_doc", doc);
        passing = true;
        try {
          item.click();
        } finally {
          passing = false;
          item.removeAttribute("phx-value-clip");
          item.removeAttribute("phx-value-_bp_doc");
        }
      },
      function () {
        toast("critical", item.getAttribute("data-desk-denied") || "");
      }
    );
  }

  window.document.addEventListener(
    "click",
    function (event) {
      if (passing || !event.target || !event.target.closest) return;
      var copy = event.target.closest("[data-desk-field-copy]");
      if (copy && !copy.disabled) return named(copy) && startCopy(copy);
      var paste = event.target.closest("[data-desk-field-paste]");
      if (paste && !paste.disabled && named(paste)) startPaste(paste, event);
    },
    true
  );

  // ── The open menu follows its field ─────────────────────────────────────
  //
  // The form has one menu, opened for one field. While it is open a save can
  // patch the form: a rule may lock that field (Paste goes off), or hide it,
  // or its fieldset may fold. A menu left open for a field that is no longer
  // drawn has nothing to be placed by. So while the menu is open the form is
  // watched: Paste follows the field's button, and when the button is gone
  // or not drawn the menu is closed and the focus is put on the control of
  // the nearest field that is still there, else on the pane's selected view
  // tab (`landing`). Never left on the page's body.
  var watch = null;

  function drawn(el) {
    if (!el || !el.isConnected) return false;
    if (typeof el.checkVisibility === "function") return el.checkVisibility();
    return !el.closest("[hidden]");
  }

  function openerOf(menu) {
    return buttonOf(menu, menu.getAttribute("data-desk-field"));
  }

  // The "…" of the field of that name. Fields are found by name each time: a
  // patch that takes a field out reuses its element for the one after it.
  function buttonOf(menu, field) {
    var buttons = window.document.querySelectorAll(".field-actions > button[data-desk-field]");
    for (var i = 0; i < buttons.length; i++) {
      if (buttons[i].getAttribute("data-desk-field") === field && buttons[i].getAttribute("popovertarget") === menu.id) return buttons[i];
    }
    return null;
  }

  // The field's first control a person can use; a "…" button is not one.
  function control(field) {
    if (!drawn(field)) return null;
    var all = field.querySelectorAll("input, textarea, select, button, [tabindex], [contenteditable='true']");
    for (var i = 0; i < all.length; i++) {
      var el = all[i];
      if (el.type !== "hidden" && !el.disabled && el.tabIndex >= 0 && !el.closest(".field-actions") && drawn(el)) return el;
    }
    return null;
  }

  function stopWatch() {
    if (watch) watch.observer.disconnect();
    watch = null;
  }

  function follow() {
    if (!watch) return;
    var menu = watch.menu;
    var opener = openerOf(menu);
    if (drawn(opener)) {
      var paste = menu.querySelector("[data-desk-field-paste]");
      var off = opener.hasAttribute("data-desk-paste-off");
      if (paste && paste.disabled !== off) paste.disabled = off;
      return;
    }
    var to = landing(menu, watch);
    stopWatch();
    try {
      menu.hidePopover();
    } catch (_error) {
      /* already closed */
    }
    if (to) to.focus();
  }

  // Where the focus goes when the menu's field is gone: the control of the
  // nearest field still there (after it, else before it), else the pane's
  // selected view tab, else the pane's first control. Each is focusable as
  // the server draws it. Nothing is made focusable here: the next patch
  // takes a `tabindex` the server did not draw away again, and the focus
  // would fall to the page's body with it.
  function landing(menu, watching) {
    var names = watching.after.concat(watching.before);
    for (var i = 0; i < names.length; i++) {
      var button = buttonOf(menu, names[i]);
      var found = button && control(button.closest(".field"));
      if (found) return found;
    }
    var pane = watching.scope.closest("[data-pane-editing]") || watching.scope;
    var tab = pane.querySelector('[role="tab"][aria-selected="true"]');
    if (tab && tab.tabIndex >= 0 && drawn(tab)) return tab;
    return control(pane);
  }

  function startWatch(menu) {
    stopWatch();
    var opener = openerOf(menu);
    var scope = opener && (opener.closest("form") || opener.closest("[data-pane-index]"));
    if (!scope || typeof window.MutationObserver !== "function") return;
    // The fields after this one, by name, in the form's order.
    var buttons = Array.prototype.slice.call(scope.querySelectorAll(".field-actions > button[data-desk-field]"));
    var name = function (button) {
      return button.getAttribute("data-desk-field");
    };
    var at = buttons.indexOf(opener);
    var after = buttons.slice(at + 1).map(name);
    // The fields before it, nearest first.
    var before = buttons.slice(0, at).map(name).reverse();
    var queued = false;
    var observer = new window.MutationObserver(function () {
      if (queued) return;
      queued = true;
      Promise.resolve().then(function () {
        queued = false;
        follow();
      });
    });
    observer.observe(scope, { childList: true, subtree: true, attributes: true });
    watch = { menu: menu, observer: observer, after: after, before: before, scope: scope };
  }

  window.document.addEventListener(
    "toggle",
    function (event) {
      var menu = event.target;
      if (!menu || !menu.matches || !menu.matches('[role="menu"][data-desk-field]')) return;
      if (event.newState === "open") startWatch(menu);
      else if (watch && watch.menu === menu) stopWatch();
    },
    true
  );

  window.addEventListener("phx:desk:field-toast", function (event) {
    var detail = event.detail || {};
    if (!detail.title) return;

    // A composer can also send while the inspector is closed.
    var warning = detail.target === "comments" &&
      document.querySelector("[data-desk-comments-warning]");
    if (warning) {
      window.clearTimeout(commentsWarningTimer);
      warning.textContent = detail.title;
      commentsWarningTimer = window.setTimeout(function () {
        warning.textContent = "";
      }, TOAST_MS);
      return;
    }

    var tone = ["critical", "warning"].includes(detail.tone) ? detail.tone : "default";
    toast(tone, detail.title, detail.description);
  });

  window.addEventListener("phx:desk:field-copied", function (event) {
    finishCopy(event.detail);
  });

  // A field's Add comment (bp-desk-comments.js) comes with this script: bp-desk.js has no room.
  // While bp-desk-comments.js is still loading, mirror field/doc draft handoff and stale-doc
  // guards in window.__bpDeskCommentState so clicks, input, and submits before adoption never
  // leak drafts across fields or documents.
  var early = window.BarkparkDeskComments
    ? null
    : window.__bpDeskCommentState ||
      (window.__bpDeskCommentState = {
        drafts: Object.create(null),
        pendingEdited: Object.create(null),
        box: null,
        activeDoc: null,
        activeKey: null,
        activeText: null,
      });
  if (early && !early.pendingEdited) early.pendingEdited = Object.create(null);
  var earlyIdentityObserver = null;

  function stopWatchingEarlyIdentity() {
    if (earlyIdentityObserver) {
      earlyIdentityObserver.disconnect();
      earlyIdentityObserver = null;
    }
  }
  if (early) early.stopWatch = stopWatchingEarlyIdentity;

  function earlyDocKey(box) {
    var idEl = box && box.querySelector("[data-desk-comment-identity]");
    return idEl ? idEl.value || "" : "";
  }

  function clearEarlyAnchor() {
    var old = window.document.querySelectorAll("[data-desk-comment-field][style*='--dk-comment']");
    for (var i = 0; i < old.length; i++) old[i].style.removeProperty("anchor-name");
  }

  function unlockEarlyTextarea(text) {
    if (!text) return;
    text.readOnly = false;
    text.removeAttribute("readonly");
  }

  function lockEarlyTextarea(text) {
    if (!text) return;
    text.readOnly = true;
    text.setAttribute("readonly", "");
  }

  function resetEarlyStale(box) {
    stopWatchingEarlyIdentity();
    var text = box && box.querySelector("textarea");
    var input = box && box.querySelector("[data-desk-comment-for]");
    if (text) {
      text.value = "";
      lockEarlyTextarea(text);
    }
    if (input) {
      input.value = "";
      input.setAttribute("value", "");
    }
    if (box && box.matches(":popover-open")) box.hidePopover();
    clearEarlyAnchor();
    early.box = null;
    early.activeDoc = null;
    early.activeKey = null;
    early.activeText = null;
  }

  function watchEarlyIdentity(box) {
    stopWatchingEarlyIdentity();
    if (!early || window.BarkparkDeskComments || !window.MutationObserver || !box) return;
    earlyIdentityObserver = new window.MutationObserver(function () {
      if (window.BarkparkDeskComments || !early) {
        stopWatchingEarlyIdentity();
        return;
      }
      if (!box.isConnected) {
        stopWatchingEarlyIdentity();
        early.box = null;
        early.activeDoc = null;
        early.activeKey = null;
        early.activeText = null;
        return;
      }
      var liveBox = window.document.querySelector("[data-desk-comment-composer]");
      if (early.activeDoc !== null && (!liveBox || earlyDocKey(liveBox) !== early.activeDoc)) {
        resetEarlyStale(liveBox || box);
      }
    });
    earlyIdentityObserver.observe(box, {
      childList: true,
      subtree: true,
      attributes: true,
      attributeFilter: ["value"],
    });
    for (var p = box.parentNode; p && p.nodeType === 1; p = p.parentNode) {
      earlyIdentityObserver.observe(p, { childList: true });
    }
  }

  if (early) {
    var bootBox = window.document.querySelector("[data-desk-comment-composer]");
    if (bootBox && bootBox.matches(":popover-open")) {
      var bootInput = bootBox.querySelector("[data-desk-comment-for]");
      var bootField = (bootInput && (bootInput.value || bootInput.getAttribute("value"))) || "";
      if (!bootField) resetEarlyStale(bootBox);
    }
  }

  window.document.addEventListener(
    "click",
    function (event) {
      if (window.BarkparkDeskComments || !early) return;
      var button =
        event.target && event.target.closest
          ? event.target.closest(".field-comments > button[popovertarget][data-desk-comment-field]")
          : null;
      var box = button && window.document.querySelector("[data-desk-comment-composer]");
      if (!box) return;
      var form = box.querySelector("form");
      var input = box.querySelector("[data-desk-comment-for]");
      var text = box.querySelector("textarea");
      var name = button.getAttribute("data-desk-comment-field") || "";
      if (!name || !input) return;
      var docNow = earlyDocKey(box);
      var nextKey = docNow + "\0" + name;
      if (
        early.activeKey &&
        early.activeDoc === docNow &&
        text &&
        text === early.activeText &&
        box.matches(":popover-open") &&
        text.value !== ""
      ) {
        early.drafts[early.activeKey] = text.value;
      }
      if (box.matches(":popover-open") && early.activeKey !== nextKey) {
        box.hidePopover();
      }
      early.box = box;
      early.activeDoc = docNow;
      early.activeKey = nextKey;
      early.activeText = text;
      watchEarlyIdentity(box);
      unlockEarlyTextarea(text);
      var saved = early.drafts[nextKey] || "";
      if (text && text.value !== saved) text.value = saved;
      input.setAttribute("value", name);
      input.value = name;
      if (text && form) {
        var label = (form.getAttribute("data-desk-label") || "%{field}").replace(
          "%{field}",
          button.getAttribute("data-desk-comment-title") || name
        );
        text.setAttribute("aria-label", label);
        text.setAttribute("placeholder", label);
      }
      clearEarlyAnchor();
      button.style.setProperty("anchor-name", "--dk-comment");
    },
    true
  );

  window.document.addEventListener(
    "toggle",
    function (event) {
      if (window.BarkparkDeskComments || !early) return;
      var box = event.target;
      if (!box || !box.matches || !box.matches("[data-desk-comment-composer]")) return;
      if (event.newState === "closed") stopWatchingEarlyIdentity();
      else if (event.newState === "open" && early.activeDoc !== null) watchEarlyIdentity(box);
    },
    true
  );

  window.document.addEventListener("input", function (event) {
    if (window.BarkparkDeskComments || !early) return;
    var text = event.target;
    if (!text || !text.closest || !text.closest("[data-desk-comment-composer] textarea")) return;
    var box = window.document.querySelector("[data-desk-comment-composer]");
    if (!box) return;
    var docNow = earlyDocKey(box);
    if (early.activeDoc !== null && docNow !== early.activeDoc) {
      resetEarlyStale(box);
      return;
    }
    if (early.activeKey && text === early.activeText) {
      if (Object.prototype.hasOwnProperty.call(early.pendingEdited, early.activeKey)) {
        early.pendingEdited[early.activeKey] = true;
      }
      if (text.value === "") delete early.drafts[early.activeKey];
      else early.drafts[early.activeKey] = text.value;
    }
  });

  window.document.addEventListener("keydown", function (event) {
    if (window.BarkparkDeskComments || !early) return;
    if (event.key !== "Enter" || event.shiftKey || event.isComposing || event.keyCode === 229 || event.which === 229) {
      return;
    }
    var text = event.target;
    if (!text || !text.closest || !text.closest("[data-desk-comment-composer] textarea")) return;
    var box = window.document.querySelector("[data-desk-comment-composer]");
    if (!box) {
      event.preventDefault();
      return;
    }
    var docNow = earlyDocKey(box);
    var input = box.querySelector("[data-desk-comment-for]");
    var fieldNow = (input && (input.value || input.getAttribute("value"))) || "";
    if (
      (early.activeDoc !== null && docNow !== early.activeDoc) ||
      !fieldNow ||
      !early.activeKey ||
      docNow + "\0" + fieldNow !== early.activeKey ||
      text !== early.activeText ||
      !box.matches(":popover-open")
    ) {
      event.preventDefault();
      resetEarlyStale(box);
      return;
    }
    event.preventDefault();
    if (text.value.trim() && text.form) text.form.requestSubmit();
  });

  window.document.addEventListener(
    "submit",
    function (event) {
      if (window.BarkparkDeskComments || !early) return;
      var form = event.target;
      if (!form || !form.matches || !form.matches("[data-desk-comment-composer] form")) return;
      var box = window.document.querySelector("[data-desk-comment-composer]");
      if (!box) return;
      var docNow = earlyDocKey(box);
      if (early.activeDoc !== null && docNow !== early.activeDoc) {
        event.preventDefault();
        event.stopImmediatePropagation();
        resetEarlyStale(box);
        return;
      }
      var input = box.querySelector("[data-desk-comment-for]");
      var fieldNow = (input && (input.value || input.getAttribute("value"))) || "";
      if (!fieldNow) {
        event.preventDefault();
        event.stopImmediatePropagation();
        resetEarlyStale(box);
        return;
      }
      var text = box.querySelector("textarea");
      if (text && text.value.trim() && early.activeKey) {
        early.pendingEdited[early.activeKey] = false;
      }
    },
    true
  );

  window.addEventListener("phx:desk:comment-posted", function (event) {
    if (window.BarkparkDeskComments || !early) return;
    var box = window.document.querySelector("[data-desk-comment-composer]");
    var detail = event.detail || {};
    var name = detail.field;
    var postedDoc = typeof detail.identity === "string" ? detail.identity : box ? earlyDocKey(box) : "";
    var postedKey = name ? postedDoc + "\0" + name : null;
    var sameDoc = Boolean(box) && (typeof detail.identity !== "string" || earlyDocKey(box) === detail.identity);
    var input = box && box.querySelector("[data-desk-comment-for]");
    var fieldNow = (input && (input.value || input.getAttribute("value"))) || "";
    var sameField = sameDoc && (!name || fieldNow === name);
    var text = box && box.querySelector("textarea");
    var postedMsg = typeof detail.message === "string" ? detail.message.trim() : null;
    var savedVal = postedKey && typeof early.drafts[postedKey] === "string" ? early.drafts[postedKey].trim() : "";
    var liveVal = sameField && text ? text.value.trim() : "";
    var hasUnsentEdits =
      postedMsg !== null
        ? (savedVal !== "" && savedVal !== postedMsg) || (liveVal !== "" && liveVal !== postedMsg)
        : Boolean(postedKey && early.pendingEdited[postedKey]);
    if (box && early.activeDoc !== null && earlyDocKey(box) !== early.activeDoc) {
      resetEarlyStale(box);
    }
    if (hasUnsentEdits) return;
    if (postedKey) {
      delete early.pendingEdited[postedKey];
      delete early.drafts[postedKey];
    }
    if (postedKey && early.activeKey === postedKey) {
      var staleMorphed = Boolean(box && !sameDoc && text && text === early.activeText);
      stopWatchingEarlyIdentity();
      if (text && text === early.activeText) {
        text.value = "";
        lockEarlyTextarea(text);
      } else if (early.activeText) {
        early.activeText.value = "";
        lockEarlyTextarea(early.activeText);
      }
      early.box = null;
      early.activeDoc = null;
      early.activeKey = null;
      early.activeText = null;
      if (staleMorphed) {
        if (input) {
          input.value = "";
          input.setAttribute("value", "");
        }
        if (box.matches(":popover-open")) box.hidePopover();
        clearEarlyAnchor();
        return;
      }
    }
    if (!box || !sameField) return;
    if (text) {
      text.value = "";
      lockEarlyTextarea(text);
    }
    if (input) {
      input.value = "";
      input.setAttribute("value", "");
    }
    stopWatchingEarlyIdentity();
    early.box = null;
    early.activeDoc = null;
    early.activeKey = null;
    early.activeText = null;
    var wasOpen = box.matches(":popover-open");
    var hadFocus = Boolean(window.document.activeElement && box.contains(window.document.activeElement));
    if (wasOpen) {
      stopWatchingEarlyIdentity();
      box.hidePopover();
    }
    var afterCloseFocus = window.document.activeElement;
    clearEarlyAnchor();
    if (
      wasOpen &&
      name &&
      (hadFocus ||
        !afterCloseFocus ||
        afterCloseFocus === window.document.body ||
        afterCloseFocus === window.document.documentElement)
    ) {
      window.requestAnimationFrame(function () {
        var liveBox = window.document.querySelector("[data-desk-comment-composer]");
        if (!liveBox || liveBox.matches(":popover-open")) return;
        if (typeof detail.identity === "string" && earlyDocKey(liveBox) !== detail.identity) return;
        var nowFocus = window.document.activeElement;
        if (
          nowFocus &&
          nowFocus !== window.document.body &&
          nowFocus !== window.document.documentElement &&
          nowFocus !== afterCloseFocus &&
          !liveBox.contains(nowFocus)
        ) {
          return;
        }
        var button = window.document.getElementById("field-comments-" + name + "-button");
        if (button) button.focus();
      });
    }
  });

  var deskRoot = window.document.querySelector("[data-desk-comments]");
  if (deskRoot && !window.BarkparkDeskComments && !window.document.querySelector("script[data-desk-comments]")) {
    var comments = window.document.createElement("script");
    comments.src = deskRoot.getAttribute("data-desk-comments");
    comments.async = true;
    comments.setAttribute("data-desk-comments", "");
    window.document.head.appendChild(comments);
  }

  window.BarkparkDeskFieldActions = { toast: toast, writeAll: writeAll, readClip: readClip };
})();
