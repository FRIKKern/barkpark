// bp-desk-array-menu.js: the browser half of an object array's items on the
// desk (`BarkparkWeb.Components.Fields.ArrayItemDialog`, `ArrayItemMenu`),
// as the TanStack Studio's (SortableRows.tsx, ObjectArrayInput.tsx).
//
// THE ITEM MENU. Each item's "…" is an HTML popover menu. Opened, it is
// placed by its button, the button says it is expanded, and the first item
// takes the focus; the arrows, Home and End move between the items, and Tab
// closes it. A typed array's add opens a type menu nested in it: ArrowRight
// opens it, ArrowLeft closes it back to its add, and Tab closes both.
// Escape and a click outside are the popover's own.
//
// THE ITEM DIALOG. The preview opens the item's <dialog> with showModal().
// Its fields are the form's own inputs (they sit inside the form wherever the
// dialog is drawn), so nothing here posts or saves. Tab and Shift+Tab go
// round inside it. Escape closes it, except while a list, a menu or a
// combobox inside it is open: that Escape is the inner control's. The close
// button and the field's crumb close it too. Closed, the focus goes back to
// the item's preview. The server opens a new item's dialog with the event
// `desk:item-open` (the array's input path and the item's place).
//
// THE HANDLE. Space or Enter picks the item up; the arrows move it; Space or
// Enter drops it; Escape puts it back. A pointer drag moves it too. While it
// moves only the rows' order on screen changes (`order`); the drop sends one
// `array_op` `move_row`, pressed on a button made for it, so it carries the
// document's mark as any other press (bp-array-focus.js).
//
// A document-level listener, no phx-hook: bp-desk.js loads it when the desk
// mounts (the address is on the desk's root, `data-desk-array-menu`).
(function () {
  "use strict";

  var doc = window.document;
  var MENU = "[data-desk-item-menu]";
  var ITEM = '[role="menuitem"]:not([disabled])';
  var SUBMENU = "[data-desk-item-submenu]";
  var DIALOG = "dialog[data-desk-item-dialog]";
  var FOCUSABLE =
    'a[href], button:not([disabled]), input:not([disabled]):not([type="hidden"]), select:not([disabled]), ' +
    'textarea:not([disabled]), [tabindex]:not([tabindex="-1"]), [contenteditable="true"]';
  var opener = null;

  // ── The menu ──────────────────────────────────────────────────────────

  // A menu's own items, not those of a menu nested in it.
  function itemsOf(menu) {
    return Array.prototype.filter.call(menu.querySelectorAll(ITEM), function (el) {
      return el.closest(MENU) === menu;
    });
  }

  function buttonOf(menu) {
    return doc.getElementById(menu.getAttribute("aria-labelledby") || "");
  }

  doc.addEventListener(
    "toggle",
    function (e) {
      var menu = e.target;
      if (!menu || !menu.matches || !menu.matches(MENU)) return;
      var button = buttonOf(menu);
      var open = e.newState === "open";
      if (button) button.setAttribute("aria-expanded", open ? "true" : "false");
      // A typed array's add asks for the type in a menu nested in the
      // item's (#26961): it is placed by its own item, under its own anchor
      // name, so the item's menu stays where it is.
      if (menu.matches(SUBMENU)) {
        if (!button) return;
        if (!open) return button.style.removeProperty("anchor-name");
        button.style.setProperty("anchor-name", "--dk-item-submenu");
        var head = itemsOf(menu)[0];
        if (head) head.focus();
        return;
      }
      if (!open) return;
      if (opener && opener !== button) opener.style.removeProperty("anchor-name");
      opener = button;
      if (button) button.style.setProperty("anchor-name", "--dk-item-menu");
      var first = itemsOf(menu)[0];
      if (first) first.focus();
    },
    true
  );

  // The item's menu a menu is nested in (itself, for the item's menu).
  function outermost(menu) {
    var up = menu.parentElement && menu.parentElement.closest(MENU);
    return up ? outermost(up) : menu;
  }

  // The type menu an add item opens (#26961), or null.
  function submenuOf(item) {
    if (!item || item.getAttribute("aria-haspopup") !== "menu") return null;
    var sub = doc.getElementById(item.getAttribute("popovertarget") || "");
    return sub && sub.matches(SUBMENU) ? sub : null;
  }

  doc.addEventListener("keydown", function (e) {
    var menu = e.target && e.target.closest ? e.target.closest(MENU) : null;
    if (!menu || e.metaKey || e.ctrlKey || e.altKey) return;
    // Tab leaves the whole menu: the item's menu and any type menu in it.
    if (e.key === "Tab") return outermost(menu).hidePopover();
    // ArrowRight on an add that asks for the type opens its type menu (the
    // toggle above focuses its first type); ArrowLeft in a type menu closes
    // it and gives the focus back to its add.
    if (e.key === "ArrowRight") {
      var sub = submenuOf(e.target);
      if (!sub) return;
      e.preventDefault();
      if (!isOpen(sub)) return sub.showPopover();
      var head = itemsOf(sub)[0];
      if (head) head.focus();
      return;
    }
    if (e.key === "ArrowLeft") {
      if (!menu.matches(SUBMENU)) return;
      e.preventDefault();
      var back = buttonOf(menu);
      menu.hidePopover();
      if (back) back.focus();
      return;
    }
    var step = { ArrowDown: 1, ArrowUp: -1, Home: -Infinity, End: Infinity }[e.key];
    if (step === undefined) return;
    var items = itemsOf(menu);
    if (!items.length) return;
    e.preventDefault();
    var at = items.indexOf(doc.activeElement);
    var to = Math.abs(step) === Infinity ? (step < 0 ? 0 : items.length - 1) : (at + step + items.length) % items.length;
    items[to].focus();
  });

  // A read-only document's menu (`ArrayItemMenu`, #26963): its fields sit in
  // a disabled fieldset, where no button can be pressed, so its "…" is a
  // `role="button"` span (`data-desk-item-menu-opener`, the menu's id) and its
  // Copy a `role="menuitem"` div. A click, Enter or Space opens and closes
  // it; an item's own click (Copy's phx-click) runs, then the menu closes.
  var OPENER = "[data-desk-item-menu-opener]";
  var shutBy = null;

  function menuOf(el) {
    return doc.getElementById(el.getAttribute("data-desk-item-menu-opener") || "");
  }

  function isOpen(menu) {
    try {
      return menu.matches(":popover-open");
    } catch (_e) {
      return false;
    }
  }

  // The press that light-dismisses an open menu is on its opener: that
  // press's click must not open it again.
  doc.addEventListener(
    "pointerdown",
    function (e) {
      var o = e.target && e.target.closest ? e.target.closest(OPENER) : null;
      var menu = o && menuOf(o);
      shutBy = menu && isOpen(menu) ? o : null;
    },
    true
  );

  doc.addEventListener("click", function (e) {
    var t = e.target && e.target.closest ? e.target : null;
    if (!t) return;
    var o = t.closest(OPENER);
    if (o) {
      var menu = menuOf(o);
      var shut = shutBy === o;
      shutBy = null;
      if (!menu || !menu.showPopover) return;
      if (isOpen(menu)) menu.hidePopover();
      else if (!shut) menu.showPopover();
      return;
    }
    var item = t.closest('[role="menuitem"]');
    var owner = item && !item.matches("button, a") ? item.closest(MENU) : null;
    if (owner && isOpen(owner)) {
      setTimeout(function () {
        owner.hidePopover();
        var back = buttonOf(owner);
        if (back && back.isConnected) back.focus();
      }, 0);
    }
  });

  doc.addEventListener("keydown", function (e) {
    if (e.key !== "Enter" && e.key !== " ") return;
    var t = e.target;
    if (!t || !t.matches || !(t.matches(OPENER) || (t.matches('[role="menuitem"]') && !t.matches("button, a"))))
      return;
    e.preventDefault();
    t.click();
  });

  // ── The dialog ────────────────────────────────────────────────────────

  function shown(el) {
    if (typeof el.checkVisibility === "function") return el.checkVisibility();
    return el.getClientRects().length > 0;
  }

  function stops(dialog) {
    return Array.prototype.filter.call(dialog.querySelectorAll(FOCUSABLE), function (el) {
      return el.tabIndex >= 0 && shown(el);
    });
  }

  function previewOf(dialog) {
    var row = dialog.closest("li");
    return row ? row.querySelector(":scope > [data-desk-item-open]") : null;
  }

  function open(dialog) {
    if (!dialog || dialog.open || !dialog.showModal) return;
    dialog.showModal();
    var first = stops(dialog)[0];
    if (first) first.focus();
  }

  function toPreview(dialog) {
    var preview = previewOf(dialog);
    if (preview && preview.isConnected) preview.focus();
  }

  // The focus goes back to the preview at once: the dialog's `close` event
  // comes a task later, after the person (or a script) may have moved on.
  function close(dialog) {
    if (!dialog || !dialog.open) return;
    dialog.close();
    toPreview(dialog);
  }

  // A dialog closed some other way: its preview takes the focus only when
  // nothing has taken it since.
  doc.addEventListener(
    "close",
    function (e) {
      var dialog = e.target;
      if (!dialog || !dialog.matches || !dialog.matches(DIALOG)) return;
      var at = doc.activeElement;
      if (at && at !== doc.body && !dialog.contains(at)) return;
      toPreview(dialog);
    },
    true
  );

  // The browser's own close on Escape is not used: the keydown below decides.
  doc.addEventListener(
    "cancel",
    function (e) {
      if (e.target && e.target.matches && e.target.matches(DIALOG)) e.preventDefault();
    },
    true
  );

  // An Escape that belongs to a control inside the dialog: an open list, menu
  // or combobox.
  function inner(el) {
    if (!el || !el.closest) return false;
    if (el.getAttribute("aria-expanded") === "true") return true;
    if (el.closest('[role="menu"], [role="listbox"], [popover]')) return true;
    var widget = el.closest("bp-reference-picker, bp-media-picker");
    return !!(widget && widget.querySelector('[aria-expanded="true"]'));
  }

  doc.addEventListener(
    "keydown",
    function (e) {
      var dialog = e.target && e.target.closest ? e.target.closest(DIALOG) : null;
      if (!dialog || !dialog.open) return;
      if (e.key === "Escape") {
        e.preventDefault();
        if (!inner(doc.activeElement)) close(dialog);
        return;
      }
      if (e.key !== "Tab") return;
      var list = stops(dialog);
      if (!list.length) return;
      var first = list[0];
      var last = list[list.length - 1];
      var at = doc.activeElement;
      if (!dialog.contains(at)) {
        e.preventDefault();
        (e.shiftKey ? last : first).focus();
      } else if (e.shiftKey && at === first) {
        e.preventDefault();
        last.focus();
      } else if (!e.shiftKey && at === last) {
        e.preventDefault();
        first.focus();
      }
    },
    true
  );

  // Where the last press began: the dialog itself is its dimmed page.
  var downOn = null;
  doc.addEventListener(
    "pointerdown",
    function (e) {
      downOn = e.target;
    },
    true
  );

  doc.addEventListener("click", function (e) {
    var t = e.target && e.target.closest ? e.target : null;
    if (!t) return;
    var opens = t.closest("[data-desk-item-open]");
    if (opens) return open(doc.getElementById(opens.getAttribute("data-desk-item-open")));
    var closes = t.closest("[data-desk-item-close]");
    if (closes) return close(closes.closest(DIALOG));
    // A press on the dimmed page round the dialog closes it: one that began
    // there too, not a text selection begun inside that ended outside.
    var began = downOn;
    downOn = null;
    if (t.matches(DIALOG) && t.open && began === t) {
      var r = t.getBoundingClientRect();
      if (e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom) close(t);
    }
  });

  function rowAt(path, index) {
    var sets = doc.querySelectorAll("fieldset[data-array-path]");
    for (var i = 0; i < sets.length; i++) {
      if (sets[i].getAttribute("data-array-path") !== path) continue;
      var rows = sets[i].querySelectorAll(":scope > ol > li[data-row-index]");
      for (var j = 0; j < rows.length; j++) {
        if (rows[j].getAttribute("data-row-index") === String(index)) return rows[j];
      }
    }
    return null;
  }

  // An object item opens its dialog; a string row (ArrayStringRow) has none,
  // and its input takes the caret, so what is typed next lands there. A new
  // reference row (ArrayRefRow) is its reference search: the search takes it.
  window.addEventListener("phx:desk:item-open", function (e) {
    var detail = e.detail || {};
    var row = rowAt(detail.path, detail.index);
    if (!row) return;
    var dialog = row.querySelector(":scope > " + DIALOG);
    if (dialog) return open(dialog);
    var input = row.querySelector(
      ':scope > .dk-string-value :is(input, textarea):not([type="hidden"]), :scope > .dk-ref-search input[role="combobox"]'
    );
    if (input) input.focus();
  });

  // ── The handle ────────────────────────────────────────────────────────

  var moving = null;

  function rowsOf(handle) {
    var list = handle.closest("ol");
    return list ? Array.prototype.slice.call(list.querySelectorAll(":scope > li[data-row-index]")) : [];
  }

  // The rows drawn in their order with the moving one at `to`.
  function place(m) {
    var order = m.rows.map(function (_row, i) {
      return i;
    });
    order.splice(m.to, 0, order.splice(m.from, 1)[0]);
    order.forEach(function (orig, at) {
      m.rows[orig].style.order = String(at);
    });
  }

  function pickUp(handle) {
    var rows = rowsOf(handle);
    var from = rows.indexOf(handle.closest("li"));
    if (from < 0) return;
    moving = { handle: handle, rows: rows, from: from, to: from };
    handle.setAttribute("aria-pressed", "true");
    rows[from].setAttribute("data-moving", "");
  }

  function settle() {
    if (!moving) return;
    moving.rows.forEach(function (row) {
      row.style.removeProperty("order");
      row.removeAttribute("data-moving");
    });
    moving.handle.setAttribute("aria-pressed", "false");
    moving = null;
  }

  // The drop: one press of `array_op` `move_row`, then the moved item's
  // handle has the focus once the rows are drawn again.
  function drop() {
    var m = moving;
    settle();
    if (!m || m.to === m.from) return;
    var h = m.handle;
    var press = doc.createElement("button");
    press.type = "button";
    press.hidden = true;
    press.setAttribute("phx-click", h.getAttribute("data-move-event") || "array_op");
    press.setAttribute("phx-value-action", "move_row");
    press.setAttribute("phx-value-field", h.getAttribute("data-move-field") || "");
    press.setAttribute("phx-value-path", h.getAttribute("data-move-path") || "");
    press.setAttribute("phx-value-index", String(m.from));
    press.setAttribute("phx-value-to", String(m.to));
    // The moved row and the row it lands next to, by `_key`: a press sent
    // before the page drew another editor's insert or removal moves that
    // row there (task-5511cbc0ab5e6011). A keyless row goes by the index.
    var key = h.getAttribute("data-move-key");
    var toKey = m.rows[m.to] && m.rows[m.to].getAttribute("data-row-key");
    if (key) press.setAttribute("phx-value-key", key);
    if (toKey) press.setAttribute("phx-value-to_key", toKey);
    var list = h.closest("ol");
    list.parentNode.insertBefore(press, list);
    press.click();
    press.remove();
    var path = h.getAttribute("data-move-path");
    var tries = 0;
    var refocus = function () {
      var row = rowAt(path, m.to);
      var moved = row && row.getAttribute("data-row-key") === m.rows[m.from].getAttribute("data-row-key");
      if (moved || ++tries > 60) {
        var to = row && row.querySelector(":scope > [data-desk-item-handle]");
        if (to) to.focus();
        return;
      }
      window.requestAnimationFrame(refocus);
    };
    window.requestAnimationFrame(refocus);
  }

  doc.addEventListener("keydown", function (e) {
    var handle = e.target && e.target.closest ? e.target.closest("[data-desk-item-handle]") : null;
    if (!handle || e.metaKey || e.ctrlKey || e.altKey) return;
    if (e.key === " " || e.key === "Enter") {
      e.preventDefault();
      if (!moving) return pickUp(handle);
      return drop();
    }
    if (!moving || moving.handle !== handle) return;
    if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      e.preventDefault();
      moving.to = Math.max(0, Math.min(moving.rows.length - 1, moving.to + (e.key === "ArrowDown" ? 1 : -1)));
      place(moving);
      handle.scrollIntoView({ block: "nearest" });
    } else if (e.key === "Escape") {
      e.preventDefault();
      settle();
    }
  });

  // A keyboard move the focus leaves is put back.
  doc.addEventListener("focusout", function (e) {
    if (moving && !moving.pointer && e.target === moving.handle) settle();
  });

  // A pointer drag: the row takes the place given by how many other rows'
  // middles are above the pointer.
  doc.addEventListener("pointerdown", function (e) {
    var handle = e.target && e.target.closest ? e.target.closest("[data-desk-item-handle]") : null;
    if (!handle || handle.disabled || e.button !== 0) return;
    e.preventDefault();
    pickUp(handle);
    if (!moving) return;
    moving.pointer = true;
    var move = function (ev) {
      var m = moving;
      if (!m) return;
      var others = m.rows.filter(function (_row, i) {
        return i !== m.from;
      });
      var above = others.filter(function (row) {
        var r = row.getBoundingClientRect();
        return r.top + r.height / 2 < ev.clientY;
      }).length;
      if (above !== m.to) {
        m.to = above;
        place(m);
      }
    };
    var finish = function (ev) {
      window.removeEventListener("pointermove", move);
      window.removeEventListener("pointerup", finish);
      window.removeEventListener("pointercancel", finish);
      if (ev.type === "pointercancel") return settle();
      drop();
    };
    window.addEventListener("pointermove", move);
    window.addEventListener("pointerup", finish);
    window.addEventListener("pointercancel", finish);
  });

  window.BarkparkDeskArrayMenu = { open: open, close: close };
})();
