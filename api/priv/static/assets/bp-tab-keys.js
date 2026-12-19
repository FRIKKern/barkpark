// bp-tab-keys.js — arrow keys for Studio tab strips (task-9bf415c3d78b42d6).
//
// Three strips render role=tab buttons with a roving tabindex (only the
// selected tab is a Tab stop): the document editor's group tab bar and its
// view bar (editor.ex, .bp-tab-bar / .bp-view-bar, server round-trips), and an
// object field's groups (composite_field.ex, .bp-obj-tabs, switched client-side
// by the BarkparkFieldGroups hook). The role promises arrow keys, and a round-trip LiveView button
// cannot keep that promise on its own. A document-level listener (no phx-hook,
// the bp-array-focus.js pattern) does: ArrowLeft / ArrowRight / Home / End move
// focus to a tab and select it through the tab's own click, so the server's
// select-group stays the one path and the patch moves aria-selected/tabindex.
(function () {
  "use strict";

  var STRIP = '.bp-tab-bar[role="tablist"], .bp-view-bar[role="tablist"], .bp-obj-tabs[role="tablist"]';

  function target(tabs, from, key) {
    var n = tabs.length;
    if (key === "ArrowRight") return (from + 1) % n;
    if (key === "ArrowLeft") return (from - 1 + n) % n;
    if (key === "Home") return 0;
    if (key === "End") return n - 1;
    return -1;
  }

  document.addEventListener("keydown", function (e) {
    var tab = e.target && e.target.closest ? e.target.closest('[role="tab"]') : null;
    if (!tab) return;
    var strip = tab.closest(STRIP);
    if (!strip) return;
    var tabs = Array.prototype.slice.call(strip.querySelectorAll('[role="tab"]'));
    var to = target(tabs, tabs.indexOf(tab), e.key);
    if (to < 0) return;
    e.preventDefault();
    var next = tabs[to];
    // Focus first: a patch keeps this button, so focus survives it.
    next.focus();
    if (next.getAttribute("aria-selected") !== "true") next.click();
  });

  // A desk document takes the focus into its form as it opens, as the
  // TanStack Studio's and Sanity's do (keyboard.spec.ts J19, panes.spec.ts
  // J01 J02): the first group tab, All fields, whichever group is selected,
  // or with no groups its form's first control (the first field's actions).
  //
  // Opened by its URL (a page load): only a focus nobody holds (the page's)
  // is taken. Opened inside the desk (a list row clicked or Entered, a
  // reference followed, Back to another document, Forward): the pane the new
  // URL ends on takes it from a row or a link too, but a focus in that pane,
  // in a box being typed in (an input, a textarea, a select, an editable), or
  // in a dialog, menu or listbox stays. A pane closed (including Back closing
  // a split), a save, a presence change, a revision or an inspector of the
  // same document open nothing, so move nothing (and cancel any pending open).
  // A key or a press ends it, and so do OPEN_FOCUS_MS. Until then a patch
  // that re-draws the form and drops the focus gets it placed again, and the
  // control the open started from (the desk hands a followed row its focus
  // back) gives it to the form again. A focus a script puts anywhere else
  // ends it: that script wanted it there.
  //
  // A focus moved away after the Enter or the click, before the server
  // answered with the new URL, is the user's: the open moves nothing.
  var OPEN_FOCUS_MS = 5000;
  var CONTROL = 'button, a[href], input:not([type="hidden"]), select, textarea, [tabindex]:not([tabindex="-1"])';
  var KEEPS = '[role="dialog"], [role="menu"], [role="listbox"], dialog';

  // The control a document's form starts with: the bar's first enabled group
  // tab while the bar is drawn (All fields is never disabled; while History is
  // open the others wait, disabled), else the form's first control outside a
  // menu or dialog it holds.
  function formStart(pane) {
    if (!pane) return null;
    var bar = pane.querySelector('.bp-tab-bar[role="tablist"]');
    if (bar) return bar.querySelector('[role="tab"]:not([disabled])');
    var form = pane.querySelector("form#editor-form");
    if (!form) return null;
    var controls = Array.prototype.filter.call(form.querySelectorAll(CONTROL), function (el) {
      return !el.disabled && !el.closest("[hidden], [popover], " + KEEPS);
    });
    return controls[0] || null;
  }

  // `id`: the document the desk opened (its pane's `data-pane` is doc:<id>);
  // none for a page load, which takes the first edit pane's.
  // `from`: the control the open started from (none: the focus it found).
  function openFocus(doc, win, id, from) {
    var observer = null;
    var timer = null;
    var live = true;
    var opened = id !== undefined && id !== null;
    if (from === undefined || from === null) from = doc.activeElement;

    function pane() {
      var all = doc.querySelectorAll("[data-pane-editing]");
      if (!opened) return all[0] || null;
      return Array.prototype.filter.call(all, function (el) {
        return el.getAttribute("data-pane") === "doc:" + id;
      })[0] || null;
    }
    function free(a) {
      return !a || a === doc.body || a === doc.documentElement;
    }
    // A focus that stays where it is (TanStack's `stays`).
    function keeps(a, at) {
      if (free(a)) return false;
      if (!opened) return true;
      if (at && a !== at && at.contains(a)) return true;
      return !!(a.matches && a.matches("input, textarea, select")) || a.isContentEditable || !!(a.closest && a.closest(KEEPS));
    }
    function place() {
      if (!live) return;
      var at = pane();
      var start = formStart(at);
      var a = doc.activeElement;
      if (!start || a === start || keeps(a, at)) return;
      start.focus({ preventScroll: true });
    }
    function stop() {
      live = false;
      if (observer) observer.disconnect();
      if (timer) win.clearTimeout(timer);
      doc.removeEventListener("keydown", stop, true);
      doc.removeEventListener("pointerdown", stop, true);
      doc.removeEventListener("focusin", elsewhere, true);
    }
    // A focus placed elsewhere ends it. Inside the desk a followed row can
    // take the focus back (bp-desk.js, a re-drawn row with the same href)
    // before the form is in: that one does not stay.
    function elsewhere(e) {
      var at = pane();
      if (e.target === formStart(at)) return;
      if (opened && !keeps(e.target, at) && same(e.target, from)) win.setTimeout(place, 0);
      else stop();
    }

    doc.addEventListener("keydown", stop, true);
    doc.addEventListener("pointerdown", stop, true);
    doc.addEventListener("focusin", elsewhere, true);
    if (win.MutationObserver) {
      observer = new win.MutationObserver(place);
      observer.observe(doc.documentElement, { childList: true, subtree: true, attributes: true, attributeFilter: ["disabled"] });
    }
    timer = win.setTimeout(stop, OPEN_FOCUS_MS);
    place();
    return stop;
  }

  // The control the focus left from is the same one when it is that element,
  // or a link re-drawn with its href.
  function same(a, b) {
    if (!a || !b) return false;
    if (a === b) return true;
    var href = a.getAttribute && a.getAttribute("href");
    return href !== null && href !== undefined && !!b.getAttribute && href === b.getAttribute("href");
  }

  function segId(seg) {
    var raw = seg.split("|")[0].split(",")[0];
    try {
      return decodeURIComponent(raw);
    } catch (_e) {
      return raw;
    }
  }

  // The document a desk URL change opened: the id its last pane names, when
  // the URL before named another (or nothing) there, or the same one with one
  // more split pane (`|`, Split pane right: the editor moves to the new pane).
  // A shorter URL (a pane closed), a split pane closed, the same document with
  // other parameters (a revision, an inspector) or a list open nothing.
  function openedBy(was, now) {
    var before = String(was || "").split("/").pop().split(";");
    var after = String(now || "").split("/").pop().split(";");
    var seg = after[after.length - 1];
    var prev = before[after.length - 1];
    var last = segId(seg);
    if (!last) return null;
    var split = prev !== undefined && last === segId(prev) && seg.split("|").length > prev.split("|").length;
    // A one-part URL is a list or a root singleton: only its split opens here
    // (`settings` → `settings|,view=editor`); a new one is soleOpened's.
    if (after.length < 2) return split ? last : null;
    return prev === undefined || last !== segId(prev) || split ? last : null;
  }

  // A singleton on the root opens as a one-part URL (`/_desk/settings`), as a
  // list does: the part, when it changed. Only a doc pane it draws with that
  // id takes the focus, so a list opened this way moves nothing.
  function soleOpened(was, now) {
    var before = String(was || "").split("/").pop().split(";");
    var after = String(now || "").split("/").pop().split(";");
    if (after.length !== 1 || !after[0]) return null;
    var sole = segId(after[0]);
    return sole && sole !== segId(before[0]) ? sole : null;
  }

  // What held the focus at the user's last Enter or click on a link (a row,
  // a reference, Split pane right): the open that follows starts from it.
  // An Enter or a click on anything else (a button, a box) leaves it be, so a
  // control the user turned to before the server answered keeps the focus.
  var acted = null;
  function opener(e) {
    var t = e && e.target;
    return !!(t && t.closest && t.closest("a[href], [data-phx-link]"));
  }
  document.addEventListener("keydown", function (e) {
    if (e.key === "Enter" && opener(e)) acted = document.activeElement;
  }, true);
  document.addEventListener("click", function (e) {
    if (opener(e)) acted = document.activeElement;
  }, true);

  var current = null;
  var path = window.location.pathname;
  function arm(id, from) {
    if (current) current();
    current = openFocus(document, window, id, from);
  }
  window.addEventListener("phx:navigate", function (e) {
    var d = (e && e.detail) || {};
    var from = acted;
    acted = null;
    var was = path;
    try {
      path = new URL(d.href || window.location.href, window.location.href).pathname;
    } catch (_e) {
      path = window.location.pathname;
    }
    // Back and Forward open as a click does: Back to another document (or a
    // singleton) takes the focus into its form; a Back that closes a pane
    // opens nothing.
    var id = openedBy(was, path) || soleOpened(was, path);
    if (!id) {
      if (current) current();
      current = null;
      return;
    }
    var a = document.activeElement;
    var free = !a || a === document.body || a === document.documentElement;
    // The user moved the focus on before the server answered: it stays.
    if (from && !free && !same(a, from)) {
      if (current) current();
      current = null;
      return;
    }
    arm(id, from);
  });

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", function () { arm(); }, { once: true });
  } else {
    arm();
  }

  window.BarkparkTabKeys = { target: target, openFocus: openFocus, openedBy: openedBy, soleOpened: soleOpened, formStart: formStart };
})();
