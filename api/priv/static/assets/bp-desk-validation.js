// The desk's Validation panel: the jump to a problem's field, and where the
// focus goes when the panel closes
// (`BarkparkWeb.Studio.Desk.ValidationPanel`, the TanStack Studio's `goTo`).
//
// THE JUMP. A problem's button dispatches `desk:goto-field` with the field's
// path, and the row's index when the field sits in an array item. The same
// press may have asked the server for the field's group, so the field may
// not be drawn yet: the jump waits until it is (5 s at most, and only while
// the same document is open). Then, once: every folded fieldset, object and
// array row around it is opened, and the focus goes to it.
//
// A fold is opened by pressing its own title button, never by setting the
// attribute here: the button's LiveView command is what keeps the fold open
// across the next patch. An array row is a <details>, opened by its `open`.
//
// A field inside an array item is looked for in its row: by the path as its
// id, else by the field's name at the end of an input's id. With no such
// input the focus goes to the row's summary (or its preview), and with no
// such row to the array's add button. Nothing hidden is ever asked to take
// the focus. A field in an item's dialog opens the dialog first, as the
// item's preview does.
//
// UNDER 600 PX the open panel hides the form, as the TanStack Studio's
// does: a pick keeps it open (the group and path= still follow), and the
// focus stays on the problem picked, as TanStack's jump finds the field
// hidden. Closing the panel brings the form back.
//
// THE CLOSE. The close button, and the header's Validation button while the
// panel is open, dispatch `desk:validation-close`. Once the
// panel is gone the focus goes to the header's Validation button; that
// button is not drawn for a document with no problem, so then to the field
// last jumped to, else the "Show document actions" button, else the form's
// first field. Never the page's body.
//
// THE WORDS. The pane's status region carries what a screen reader should
// hear (`data-desk-validation-status`); they are written into it only when
// they change, so opening a document says nothing.
(function () {
  "use strict";
  if (window.BarkparkDeskValidation) return;

  var FOCUSABLE = "input:not([type=hidden]):not([disabled]), textarea:not([disabled]), select:not([disabled]), button:not([disabled]), summary, [contenteditable=true], [tabindex]:not([tabindex='-1'])";
  var WAIT_MS = 5000;
  var STEP_MS = 50;
  var jump = 0;
  var lastField = null;
  var picking = null;

  // The pane that edits: the form's fields are in it.
  function pane() {
    return document.querySelector("[data-pane-editing]") || document;
  }

  function byId(id) {
    var found = pane().querySelectorAll("[id]");
    var escaped = null;
    for (var i = 0; i < found.length; i++) {
      var candidate = found[i].id;
      if (candidate === id) return found[i];
      // Desk field ids escape punctuation within a literal field name.
      if (!escaped && candidate.replace(/%(?:25|2E|5B|5D)/g, decodeURIComponent) === id) escaped = found[i];
    }
    return escaped;
  }

  function shown(el) {
    return !!el && el.isConnected && el.getClientRects().length > 0;
  }

  // The first thing in `el` (or `el`) that is drawn and takes the focus.
  function focusable(el) {
    if (!el) return null;
    if (el.matches(FOCUSABLE) && shown(el)) return el;
    var inside = el.querySelectorAll(FOCUSABLE);
    for (var i = 0; i < inside.length; i++) if (shown(inside[i])) return inside[i];
    return null;
  }

  // Every folded fieldset or object, every closed array row, and every shut
  // item dialog around `el`.
  function open(el) {
    var around = [];
    for (var node = el; node; node = node.parentElement) around.unshift(node);
    around.forEach(function (node) {
      if (!node.matches) return;
      if (node.matches("details") && node !== el.closest("details[data-add-member-menu]")) node.open = true;
      if (node.matches("dialog[data-desk-item-dialog]") && !node.open) openDialog(node);
      if (node.matches("fieldset[data-collapsible]")) {
        var toggle = node.querySelector(":scope > legend > .object-toggle");
        if (toggle && toggle.getAttribute("aria-expanded") === "false") toggle.click();
      }
    });
  }

  // An array item's dialog opens as its preview opens it (bp-desk-array-menu.js:
  // modal, the focus kept inside), so the jump lands in it the same way.
  function openDialog(dialog) {
    var row = dialog.closest("li[data-row-index]");
    var preview = row && row.querySelector(":scope > [data-desk-item-open]");
    if (preview) preview.click();
    if (!dialog.open && dialog.showModal) dialog.showModal();
  }

  // What the jump aims at, in order of preference, or null while nothing of
  // the field is drawn yet. `item`: the index of the field's outermost row.
  // The field itself, by its id; when it is not drawn (a kind that hides
  // it, or a typed array's field, which the form names its own way), the
  // deepest row on its path, then its array's Add.
  function targets(path, item) {
    var exact = byId(path);
    if (exact) return [exact];
    var cut = path.indexOf("[");
    if (cut < 0) return null;
    var list = byId(path.slice(0, cut));
    if (!list) return null;
    var row = rowOf(list, path) || outerRow(list, item);
    var add = (list.closest(".field") || list.parentElement || list).querySelector(".bp-array-btn-add, [data-add-member-menu] > summary, button[phx-value-op='add']");
    return [row && row.querySelector(":scope > summary, :scope > [data-desk-item-open]"), add, list].filter(Boolean);
  }

  var ROW = "details.bp-array-item, li[data-row-index]";
  var STEP = /([^.[\]]+)|\[(?:_key=="([^"]*)"|(\d+))\]/g;

  // A typed array draws each row twice, an `li[data-row-index]` holding the
  // item's `details[data-row-index]`: one row, and the details opens it.
  function own(row) {
    return (row && row.matches("li[data-row-index]") && row.querySelector(":scope > .bp-array-row-body > details.bp-array-item")) || row;
  }

  // The row a node sits in, at its own level.
  function rowAround(node) {
    var up = node && node.parentElement && node.parentElement.closest(ROW);
    return up && up.matches("details.bp-array-item") ? up : own(up);
  }

  // The deepest drawn row on the path, walked step by step from the array:
  // a row by its `_key` (`data-row-key`) or its index, an array inside it by
  // its field's name, at that row's own level. Never a row of an array
  // inside it, never one of the same index in another array, and a typed
  // array's row counts once.
  function rowOf(list, path) {
    var steps = [];
    var m;
    STEP.lastIndex = 0;
    while ((m = STEP.exec(path))) steps.push(m);
    var row = null;
    for (var i = 1; i < steps.length; i++) {
      var step = steps[i];
      // A field's name: the array of that name in this row, if it is one
      // (an object's name is passed, its arrays sit at the row's level).
      // Before the first row, the array is the one found by its id.
      if (step[1]) {
        if (row) list = arrayIn(row, step[1]) || list;
        continue;
      }
      var next = null;
      var rows = list ? list.children : [];
      for (var j = 0; j < rows.length && !next; j++) {
        if (!rows[j].matches("li[data-row-index]")) continue;
        var hit = step[2] !== undefined ? rows[j].getAttribute("data-row-key") === step[2] : rows[j].getAttribute("data-row-index") === step[3];
        if (hit) next = own(rows[j]);
      }
      if (!next) return row;
      row = next;
      list = null;
    }
    return row;
  }

  // The list of rows of the array named `name` directly in `row`.
  function arrayIn(row, name) {
    var found = row.querySelectorAll("fieldset[data-field-name]");
    for (var i = 0; i < found.length; i++) {
      if (found[i].getAttribute("data-field-name") !== name || rowAround(found[i]) !== row) continue;
      return found[i].querySelector(":scope > ol.bp-array-rows");
    }
    return null;
  }

  // The array's own row at `item`, not a row of an array inside one.
  function outerRow(list, item) {
    var rows = list.children;
    for (var i = 0; i < rows.length; i++) {
      if (rows[i].matches("li[data-row-index]") && rows[i].getAttribute("data-row-index") === String(item)) return own(rows[i]);
    }
    return null;
  }

  function focusOn(list) {
    for (var i = 0; i < list.length; i++) {
      open(list[i]);
      var el = focusable(list[i]);
      if (el) {
        el.focus();
        if (document.activeElement === el) {
          if (el.scrollIntoView) el.scrollIntoView({block: "nearest"});
          lastField = el;
          return true;
        }
      }
    }
    return false;
  }

  function narrow() {
    return window.matchMedia("(max-width: 599px)").matches;
  }

  function panel() {
    return document.querySelector("aside[data-desk-validation]");
  }

  // Runs `then` once `ready()` answers something, for as long as the same
  // document is in the editing pane and no later jump has started.
  function wait(ready, then) {
    var mine = ++jump;
    var doc = pane().getAttribute && pane().getAttribute("data-pane");
    var started = Date.now();
    var step = function () {
      if (mine !== jump) return;
      if ((pane().getAttribute && pane().getAttribute("data-pane")) !== doc) return;
      var got = ready();
      if (got) return then(got);
      if (Date.now() - started < WAIT_MS) setTimeout(step, STEP_MS);
    };
    step();
  }

  function goTo(path, item, closeComments) {
    picking = path;
    wait(
      function () {
        // On a phone the patch must remove the overlay before the form can take focus.
        if (closeComments && pane().querySelector("aside[data-desk-comments-panel]")) return null;
        return targets(path, item);
      },
      function (found) {
        // Under 600 px the open panel hides the form, as TanStack's
        // (`.panes[data-narrow] .doc-split:has(> .inspector) > .doc-column`):
        // a pick keeps it open, and its jump finds the field hidden, so the
        // focus stays on the problem picked. Never a hidden field, never the body.
        if (narrow() && panel()) return keepOnPick();
        return focusOn(found);
      }
    );
  }

  // The picked problem keeps the focus. A patch that drew its button again
  // left the focus on the body: the button with the same path takes it.
  function keepOnPick() {
    var active = document.activeElement;
    if (active && active !== document.body && shown(active)) return;
    var picked = picking && panel() && panel().querySelectorAll("button.problem");
    for (var i = 0; picked && i < picked.length; i++) {
      if (picked[i].getAttribute("data-desk-problem") === picking && shown(picked[i])) return picked[i].focus();
    }
  }

  // The panel is closing: once it is gone, the focus is somewhere drawn.
  function closed(buttonId) {
    wait(
      function () {
        return !panel();
      },
      function () {
        var active = document.activeElement;
        if (active && active !== document.body && shown(active)) return;
        var root = pane();
        var places = [
          byId(buttonId),
          shown(lastField) ? lastField : null,
          root.querySelector(".pane-header [id$='-actions-button']"),
          root.querySelector("#editor-form"),
          root.querySelector(".pane-header"),
        ];
        for (var i = 0; i < places.length; i++) {
          var el = focusable(places[i]);
          if (el) {
            el.focus();
            if (document.activeElement === el) return;
          }
        }
      }
    );
  }

  // A pick dispatches it; a document opened with path= in its pane has the
  // server ask for it (`Desk.FieldPath`).
  var gotoField = function (e) {
    var detail = e.detail || {};
    if (typeof detail.path === "string" && detail.path) goTo(detail.path, detail.item, detail.closeComments);
  };
  window.addEventListener("desk:goto-field", gotoField);
  window.addEventListener("phx:desk-goto-field", gotoField);

  window.addEventListener("desk:validation-close", function (e) {
    closed((e.detail && e.detail.button) || "");
  });

  // The errors changed: the pane's status region says the new words. A
  // document that opens brings a new region, which says nothing.
  new MutationObserver(function (changes) {
    changes.forEach(function (change) {
      var el = change.target;
      if (el.getAttribute("role") === "status") el.textContent = el.getAttribute("data-desk-validation-status") || "";
    });
  }).observe(document.documentElement, {subtree: true, attributes: true, attributeFilter: ["data-desk-validation-status"]});

  window.BarkparkDeskValidation = {goTo: goTo, closed: closed};
})();
