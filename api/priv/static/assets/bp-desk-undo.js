// bp-desk-undo.js: the desk document's undo and redo (F7,
// task-c25c112913859b11), as the TanStack Studio's (DocumentPane.tsx): Mod+Z
// takes back this editor's last own change, Shift+Mod+Z or Mod+Y puts it
// back, across fields, and another editor's words stay. The server keeps
// the changes and writes the undo (`BarkparkWeb.Studio.Desk.DocUndo`).
//
// THE KEY. Mod+Z anywhere in the editing pane, or with nothing focused, is
// the document's, as the TanStack Studio's (its pane's onKeyDown): a field
// the server keeps an undo for (the form's `data-desk-undo-keys`: free text,
// a select, a list, an object, and the text inputs and selects nested in
// them), its header, a label, a button, a checkbox or a radio, and a
// widget's own box (a tree codelist's search: not the document's text).
// One kind of box keeps the browser's own undo: a document field typed in
// (a slug, a url, a number) whose undo the server does not keep. Taking the
// key there would undo another field and leave this one's typing with no
// undo at all. A read-only or disabled field is the browser's too (a locked
// view: TanStack's undo is off there).
// Rich text and a canvas keep their own undo: a key one of them took
// (defaultPrevented) or one pressed in a contenteditable is left alone, and
// so is a key in a dialog. The browser's own undo of a kept field (the Edit
// menu, `historyUndo`) is the document's too: the field would otherwise save
// the browser's undo as a new edit, and the next Mod+Z put it back. None of
// it while the editor form is not drawn (its pane folded to a strip, or
// hidden by focus mode or the narrow layout): the key stays the browser's.
// While a modal is open (Delete, Unpublish) the key is no one's but a modal
// field's (task-c291650f9285acb5): the browser's own undo is the page's, so
// it would take back a field behind the modal, and the autosave write it.
// With nothing focused the key is the document's, as the TanStack Studio's
// Edit-menu undo is: the browser's own undo has nothing to give there once a
// script has set a field's value.
//
// THE PUSH. Typing still in a field's delay is sent first
// (`BarkparkFormLeave`, bp-array-focus.js); the socket keeps order, so the
// undo reads it. `desk-undo` names the document the page shows
// (`BarkparkDocMark`) and goes through the desk's hook (`bpPush`, bp-desk.js).
//
// THE ANSWER. `desk:undone` names the input (a list or an object: the field's
// wrapper, by `path`, its name), its new value and the value it showed (none
// for a list: the server's render draws it). A field in an object item's
// closed dialog has the dialog opened first, as a click on the item does; a
// dialog that cannot be opened leaves the page as it is (no write, no
// focus). The field takes the new value only while it still shows that one
// (a LiveView patch leaves the focused input alone), the caret goes to the
// end of what changed, and the focus goes into the field, as TanStack's. A
// field on a group tab that was not shown arrives drawn, on its tab, with the
// new value (the server switched the tab first). A field in a folded fieldset
// or object (folded by the schema, or by the user) has its folds opened first.
// A field whose pane was folded to a strip while the undo was on its way has
// the strip opened first, as a click on it does. An open desk menu (the "…"
// Doc menu, Share, List options) closes as the focus goes into the field
// (task-a8e403cee723e5f6).
// A focus the user moved while the undo was on its way (into another
// control, or by a press of a focus mode button, which a click need not
// focus) stays where they put it, as TanStack's undo, done before the next
// key, leaves it (task-3fb0efdfc94a7ad6): focus mode stays on, the pressed
// button keeps the focus, and the server's render draws the value. Only the
// field the user is in is set, as a patch leaves a focused input alone.
// Focus mode on another pane hides the editor: the page is left as it is.
//
// A document-level listener, no phx-hook: bp-desk.js loads it when the desk
// mounts (the address is on the desk's root, `data-desk-undo`).
(function () {
  "use strict";

  if (window.BarkparkDeskUndo) return;

  var TEXT = /^(text|search|url|tel|password)$/;

  function form() {
    var f = document.getElementById("editor-form");
    var desk = document.getElementById("desk-panes");
    return f && desk && desk.contains(f) ? f : null;
  }

  var FIELD = /^(INPUT|TEXTAREA|SELECT)$/;

  // Whether `el` is a field of one the server keeps an undo for (its own
  // input, or one nested in it: an object's, a list item's), and one the
  // user can write in now (a read-only one is the browser's).
  function kept(f, el) {
    if (el.readOnly || el.disabled) return false;
    var keys = (f.getAttribute("data-desk-undo-keys") || "").split(/\s+/);
    var top = /^doc\[[^\]]+\]/.exec(el.name || "");
    return valued(el) && !!top && keys.indexOf(top[0]) !== -1;
  }

  // A field whose value the user types or picks: a text input, a textarea,
  // a select.
  function valued(el) {
    return el.tagName === "TEXTAREA" || el.tagName === "SELECT" || (el.tagName === "INPUT" && TEXT.test(el.type));
  }

  var TYPED = /^(text|search|url|tel|password|email|number)$/;

  // Mod+Z stays with the browser for the document's own text
  // (a `doc[...]` field, or an image's part, which is named for its image)
  // typed in a box the server keeps no undo for. A checkbox, a radio or a
  // select has no undo of the browser's to keep, and a widget's own box (a
  // search) holds no document text.
  function ownTyping(el) {
    // The nameless date box holds local edits until Enter or blur. Once it
    // shows the hidden instant again, undo belongs to the document.
    if (el.hasAttribute("data-datetime-text")) {
      var field = el.closest(".bp-datetime-field");
      var hidden = field && field.querySelector("input[data-datetime-value]");
      return !hidden || !window.BarkparkDatetime || el.value !== window.BarkparkDatetime.toText(hidden.value);
    }
    var typed = el.tagName === "TEXTAREA" || (el.tagName === "INPUT" && TYPED.test(el.type));
    return typed && (/^doc\[/.test(el.name || "") || el.hasAttribute("data-desk-image-part"));
  }

  // Whether `el` is drawn where the user can see it: not in a pane folded to
  // a strip (`data-pane-collapsed`), not under a hidden pane or panel, not in
  // a shut fold, and not under anything else display:none.
  function drawn(el) {
    if (!el || !el.closest || el.closest("[data-pane-collapsed], [hidden]")) return false;
    if (folds(el).length) return false;
    return typeof el.checkVisibility !== "function" || el.checkVisibility();
  }

  // The modals open anywhere in the page (Delete, Unpublish: a
  // `role=dialog aria-modal=true`, or a <dialog> opened with showModal): the
  // page under one is not the user's to change.
  function modals() {
    var open = [];
    var all = document.querySelectorAll('[role=dialog][aria-modal=true], dialog[open]');
    for (var i = 0; i < all.length; i++) {
      var m = all[i];
      if (m.closest("[hidden]")) continue;
      if (m.tagName === "DIALOG" && m.getAttribute("aria-modal") !== "true" && !isModal(m)) continue;
      if (typeof m.checkVisibility === "function" && !m.checkVisibility()) continue;
      open.push(m);
    }
    return open;
  }

  function modal() {
    return modals().length > 0;
  }

  // Whether `el` is under an open modal: one is open, and `el` is in none.
  function behind(el) {
    var open = modals();
    for (var i = 0; i < open.length; i++) if (el && open[i].contains(el)) return false;
    return open.length > 0;
  }

  // A field of a modal, whose own undo the browser keeps: typed in the modal.
  function modalField(el) {
    return !!el && !behind(el) && (el.isContentEditable || (FIELD.test(el.tagName) && !el.readOnly && !el.disabled));
  }

  function isModal(dialog) {
    try {
      return dialog.matches(":modal");
    } catch (_) {
      return false;
    }
  }

  // Whether a key or a browser undo at `el` is the document's. Never while the
  // editor form is not drawn (its pane a strip, or hidden): the change would
  // land out of sight, and the browser keeps the key, as with no desk undo.
  function ours(el) {
    var f = form();
    if (!f || !drawn(f) || modal()) return false;
    if (!el || el === document.body || el === document.documentElement) return true;
    if (!el.closest || el.isContentEditable) return false;
    if (el.closest("[contenteditable], bp-paper-canvas, dialog")) return false;
    if (FIELD.test(el.tagName)) {
      if (!inPane(f, el) || el.readOnly || el.disabled) return false;
      return kept(f, el) || !ownTyping(el);
    }
    return inPane(f, el);
  }

  function inPane(f, el) {
    if (f.contains(el)) return true;
    var pane = el.closest("[data-pane-editing]");
    return !!pane && pane.contains(f);
  }

  // The order of the last undo key and of the last focus the user moved
  // while an undo was on its way, the undos on their way (the server sends
  // no answer when there is nothing to undo, so it may stay above), the
  // focus at the last key, and whether the answer is moving the focus itself.
  var clock = 0;
  var pressedAt = 0;
  var movedAt = 0;
  var waiting = 0;
  var from = null;
  var self = false;

  function run(redo) {
    var desk = document.getElementById("desk-panes");
    if (!desk || typeof desk.bpPush !== "function") return;
    pressedAt = ++clock;
    waiting++;
    from = document.activeElement;
    if (typeof window.BarkparkFormLeave === "function") window.BarkparkFormLeave();
    var mark = typeof window.BarkparkDocMark === "function" ? window.BarkparkDocMark() : "";
    desk.bpPush("desk-undo", { redo: redo, _bp_doc: mark });
  }

  function onKey(e) {
    if (e.defaultPrevented || e.altKey || e.isComposing || !(e.metaKey || e.ctrlKey)) return;
    var key = String(e.key).toLowerCase();
    if (key !== "z" && key !== "y") return;
    // With a modal open the key is no one's but a modal field's: the
    // browser's own undo is the page's, so from anywhere else it would take
    // back a field behind the modal, and its autosave write it.
    if (modal()) {
      if (!modalField(e.target)) e.preventDefault();
      return;
    }
    if (!ours(e.target)) return;
    e.preventDefault();
    run(key === "y" || e.shiftKey);
  }

  function onBeforeInput(e) {
    if (e.inputType !== "historyUndo" && e.inputType !== "historyRedo") return;
    // The browser's own undo of a field behind an open modal (the Edit menu,
    // or the key in a modal field with nothing of its own to take back).
    if (behind(e.target)) {
      e.preventDefault();
      return;
    }
    var f = form();
    if (!f || !e.target || !f.contains(e.target) || !ours(e.target)) return;
    e.preventDefault();
    run(e.inputType === "historyRedo");
  }

  function lf(text) {
    return String(text).replace(/\r\n?/g, "\n");
  }

  // Where the change between `was` and `now` ends in `now`.
  function end(was, now) {
    var p = 0;
    while (p < was.length && p < now.length && was[p] === now[p]) p++;
    var s = 0;
    while (s < was.length - p && s < now.length - p && was[was.length - 1 - s] === now[now.length - 1 - s]) s++;
    return now.length - s;
  }

  // The title button of a fold (a fieldset, or an object, folded by it).
  function toggleOf(fold) {
    for (var c = fold.firstElementChild; c; c = c.nextElementSibling) {
      if (c.tagName !== "LEGEND") continue;
      for (var b = c.firstElementChild; b; b = b.nextElementSibling) {
        if (b.classList && b.classList.contains("object-toggle")) return b;
      }
    }
    return null;
  }

  // The shut folds around `el`, outermost first: a fieldset or an object
  // folded by its title button (`Desk.Fieldsets`: the state is the button's
  // `aria-expanded`, kept in the page), and a closed <details>.
  function folds(el) {
    var shut = [];
    for (var n = el.parentElement; n && n !== document.body; n = n.parentElement) {
      if (n.tagName === "DETAILS" && !n.open) shut.unshift(n);
      if (n.tagName === "FIELDSET" && n.hasAttribute("data-collapsible")) {
        var t = toggleOf(n);
        if (t && t.getAttribute("aria-expanded") === "false") shut.unshift(t);
      }
    }
    return shut;
  }

  // A strip is 52 px drawn (bp-desk.js `STRIP_DRAWN`); a pane this narrow or
  // narrower is one, whatever its attributes say yet.
  var STRIP_MAX = 60;

  // Opens the pane around `el` when it is folded to a strip (it may have
  // folded while the undo was on its way), as a click on the strip does
  // (bp-desk.js `_openStrip`, which opens only a pane marked a strip). The
  // patch that brings the answer drops that mark until the desk lays the
  // panes out again, so a pane drawn a strip wide is marked again first.
  function unstrip(el) {
    var pane = el.closest("#desk-panes > [data-pane-index]");
    if (!pane) return;
    var wide = pane.getBoundingClientRect().width;
    if (wide > 0 && wide <= STRIP_MAX) pane.setAttribute("data-pane-collapsed", "");
    if (pane.hasAttribute("data-pane-collapsed")) pane.click();
  }

  // Opens every fold around `el`, a fold by its own button, so LiveView's fold
  // command runs as on a click.
  function unfold(el) {
    folds(el).forEach(function (f) {
      if (f.tagName === "DETAILS") f.open = true;
      else f.click();
    });
  }

  // What the answer names: the input itself; for a list, or an object with
  // no input of its own, the field's wrapper (`path`, its name), found
  // whether or not an input is left in it (an undo can empty a list); with
  // no wrapper, the first input inside it.
  function named(f, d) {
    var el = typeof d.field === "string" ? f.elements.namedItem(d.field) : null;
    if (el && el.tagName) return el;
    var w = typeof d.path === "string" ? wrapper(f, d.path) : null;
    if (w) return w;
    for (var i = 0; typeof d.field === "string" && i < f.elements.length; i++) {
      var x = f.elements[i];
      if (x.name && x.name.indexOf(d.field + "[") === 0) return x;
    }
    return null;
  }

  // A top-level field's wrapper (`data-field-name`, under no other field).
  function wrapper(f, name) {
    var all = f.querySelectorAll("[data-field-name]");
    for (var i = 0; i < all.length; i++) {
      var w = all[i];
      if (w.getAttribute("data-field-name") !== name) continue;
      var up = w.parentElement && w.parentElement.closest(".bp-field");
      if (!up || !f.contains(up)) return w;
    }
    return null;
  }

  // Where the focus goes for `el`: the input itself, or in a wrapper the
  // first control the user can reach (not one in a shut item dialog), else
  // the wrapper.
  function focusable(el) {
    if (FIELD.test(el.tagName) || el.tagName === "BUTTON") return el;
    var all = el.querySelectorAll("input, select, textarea, button");
    for (var i = 0; i < all.length; i++) {
      var c = all[i];
      var box = c.closest("dialog");
      if (!c.disabled && c.type !== "hidden" && (!box || box.open)) return c;
    }
    if (!el.hasAttribute("tabindex")) el.setAttribute("tabindex", "-1");
    return el;
  }

  // The shut item dialogs around `el`, outermost first (`ArrayItemDialog`:
  // an object item's fields stay in the form inside its <dialog>).
  function shutDialogs(el) {
    var shut = [];
    for (var n = el.closest("dialog"); n; n = n.parentElement && n.parentElement.closest("dialog")) {
      if (!n.open && n.hasAttribute("data-desk-item-dialog")) shut.unshift(n);
    }
    return shut;
  }

  // Opens each as a click on the item's preview does (bp-desk-array-menu.js);
  // whether they all opened.
  function openDialogs(f, el) {
    return shutDialogs(el).every(function (dialog) {
      var preview = f.querySelector('[data-desk-item-open="' + dialog.id + '"]');
      if (preview) preview.click();
      if (!dialog.open && typeof dialog.showModal === "function") {
        try {
          dialog.showModal();
        } catch (_) {
          // Not in the document's tree, or already open elsewhere.
        }
      }
      return dialog.open;
    });
  }

  // The desk's popover menus (bp-desk.js `MENU`). Hidden, each fires its own
  // `toggle`, so its button says it is collapsed again.
  var MENU = ".dk-doc-menu-list[popover], .dk-list-menu[popover]";

  function closeMenus() {
    var all = document.querySelectorAll(MENU);
    for (var i = 0; i < all.length; i++) {
      var m = all[i];
      var open = false;
      try {
        open = m.matches(":popover-open");
      } catch (_) {
        // No popover support: nothing is open.
      }
      if (open && typeof m.hidePopover === "function") m.hidePopover();
    }
  }

  // Whether focus mode shows a pane other than the editor's (FocusMode: the
  // desk marked, and the shown pane marked focused).
  function focusedAway(f) {
    var desk = document.getElementById("desk-panes");
    var pane = f.closest("#desk-panes > [data-pane-index]");
    return !!desk && !!pane && desk.hasAttribute("data-focus-mode") && !pane.hasAttribute("data-desk-focused");
  }

  // A focus the user moved while an undo is on its way: into a control
  // other than the one the key was pressed in (the answer's own moves left
  // out), or a press of a focus mode button (`FocusMode.button`, `.dk-focus`).
  function onMoved(e) {
    if (!waiting || self || !e.target || !e.target.closest) return;
    if (e.type === "focusin" ? e.target === from : !e.target.closest("#desk-panes .dk-focus")) return;
    movedAt = ++clock;
  }

  // The answer once the user has moved the focus, or while focus mode hides
  // the editor: the focus stays, and only the field the user is in takes the
  // value (a LiveView patch leaves a focused input alone).
  function keep(el, d) {
    if (el !== document.activeElement || !valued(el)) return;
    if (typeof d.value === "string" && typeof d.was === "string" && lf(el.value) === lf(d.was)) el.value = d.value;
  }

  function onUndone(e) {
    var d = (e && e.detail) || {};
    var stay = movedAt > pressedAt;
    if (waiting > 0 && --waiting === 0) movedAt = 0;
    var f = form();
    var el = f ? named(f, d) : null;
    if (!el || !el.tagName) return;
    if (stay || focusedAway(f)) return keep(el, d);
    self = true;
    try {
      reveal(f, el, d);
    } finally {
      self = false;
    }
  }

  function reveal(f, el, d) {
    unstrip(el);
    // A field in an item dialog that cannot be opened is left as it is: not
    // set and not focused. A redo here would write again, and its own answer
    // would name the same dialog.
    if (!openDialogs(f, el)) return;
    var text = valued(el);
    var set = text && typeof d.value === "string" && typeof d.was === "string" && lf(el.value) === lf(d.was);
    if (set) el.value = d.value;
    unfold(el);
    closeMenus();
    var to = focusable(el);
    if (document.activeElement !== to && typeof to.focus === "function") to.focus();
    // Drawn with the new value already (the undo switched to its tab): the
    // caret still goes to the change.
    if (set || (text && typeof d.value === "string" && typeof d.was === "string" && lf(el.value) === lf(d.value))) {
      var at = end(lf(d.was), lf(d.value));
      if (typeof el.setSelectionRange === "function") {
        try {
          el.setSelectionRange(at, at);
        } catch (_) {
          // A type with no caret.
        }
      }
    }
  }

  document.addEventListener("focusin", onMoved, true);
  document.addEventListener("click", onMoved, true);
  document.addEventListener("keydown", onKey);
  document.addEventListener("beforeinput", onBeforeInput, true);
  window.addEventListener("phx:desk:undone", onUndone);
  window.BarkparkDeskUndo = { onKey: onKey, onUndone: onUndone, ours: ours, unfold: unfold, drawn: drawn, unstrip: unstrip };
})();
