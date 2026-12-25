// bp-rejoin-words.js — what was written while the connection was down is
// still there when it is back (task-293499f7e5ae7607), and is saved
// (task-39a0fec32d005c71).
//
// A dropped socket rejoins with one patch of the whole page (RejoinForm draws
// the same form generation). LiveView leaves the value of the input that has
// the focus as the browser holds it, but every other input takes the value
// the server drew. Words A typed into a field while the socket was down, then
// left the field (a click elsewhere, a collapsed row), were drawn over with
// the stored value: gone from the page, never posted, no banner. A's next key
// built on the stored text.
//
// The editor form opts out of LiveView's form recovery (`phx-auto-recover=
// "ignore"`, editor.ex: a rejoin re-posted the whole form, a draft with no
// keystroke). So the page keeps the fields typed in while the socket was down
// itself:
//
//   * a field typed in while the socket was down, or in the last moments
//     before it dropped (a debounced post that never left), or whose post the
//     server never answered (a line that died unnoticed), is remembered;
//   * the rejoin's patch (root.html.heex's `onBeforeElUpdated` hands each
//     patched element here before LiveView's rule runs) leaves such a field
//     showing what was typed, as LiveView leaves the focused one;
//   * once the page is patched, each is sent. The post carries the number and
//     the digest of the value it was typed from (`_bp_seen`), so the server
//     reads it as typed on that value: written when nobody else changed the
//     field, merged or held with the banner when somebody did.
//
// A rich text sits in a phx-update="ignore" wrapper: the patch leaves its
// words on the page, but the post its hidden input made went nowhere, so the
// words were shown and not stored. It is sent too, with its own number and
// digest (bp-rt-remote.js).
//
// One post is one field (`phx-value-_bp_only`): only what was changed here. The
// rest of the form shows values from before the drop, or from before the answer
// to the field sent first, and would be written over what others saved meanwhile.
//
// The server can tell whether somebody else changed the fields the form names in
// `data-bp-words` (`RejoinWords`), and the rich texts of objects and rows. Any
// other field kept (a date, a number, a slug, a language) is written as it is.
// A reference, a picture or a language's rich text sits in an ignored wrapper as
// the rich texts do. One changed while the line was down goes with a field that
// is kept, as it did when that field's post carried the whole form; without one
// nothing is sent, as before. So does a choice in a drop-down the page still
// shows: LiveView leaves it there while it has the focus.
//
// The line is back when LiveView says so for the main view
// (`phx:page-loading-stop`, after the rejoin's patch and its events), on a page
// with no editor form as well. The posts wait for the microtasks the patch
// left: bp-rt-rename.js gives the inputs of a moved row their new names in one.
// They leave before the next message is read. LiveView then holds the form
// until the server answers, so a redraw as the desk loads cannot put the stored
// value back first.
//
// Only the rejoin's patch is read this way, and only for the document the
// editor held when the socket dropped. Any other patch draws the server's
// value as before.
(function () {
  "use strict";

  // Inputs whose `value` is not what the person sees or types.
  var NOT_TEXT = /^(checkbox|radio|file|hidden|submit|button|reset|image|range|color)$/;
  // A keystroke this recent when the socket drops may still sit in its
  // debounce (500 ms on the editor) or in a post that got no answer.
  var RECENT_MS = 1500;
  var ONLY = "phx-value-_bp_only";

  var down = false; // the socket dropped, and is not back
  var doc = null; // the editor's document when it dropped
  var last = new Map(); // an input of the form -> when it last changed
  var typed = new Set(); // those changed while down, just before, or unanswered
  var kept = []; // fields the rejoin's patch left showing what was typed
  var chosen = new WeakMap(); // a drop-down -> what was last chosen in it here
  var asked = new Set(); // those of `typed` that are a choice posted long ago, unanswered

  function form() {
    return document.getElementById("editor-form");
  }

  function docOf(f) {
    return f ? f.getAttribute("phx-value-_bp_doc") : null;
  }

  // An input of the document in the editor form.
  function ours(el) {
    if (!el || el.nodeType !== 1 || !el.name || el.name.indexOf("doc[") !== 0) return false;
    var f = el.form || (el.closest && el.closest("form"));
    return !!f && f.id === "editor-form";
  }

  function field(el) {
    if (!ours(el)) return false;
    return el.tagName === "TEXTAREA" || (el.tagName === "INPUT" && !NOT_TEXT.test(el.type));
  }

  function shape(name) {
    return name.replace(/\[\d+\]/g, "[]");
  }

  // Whether the form names this field as one the server can tell about.
  function named(el) {
    try {
      return JSON.parse(form().getAttribute("data-bp-words") || "[]").indexOf(shape(el.name)) >= 0;
    } catch (_e) {
      return false;
    }
  }

  // Each row on the way to the input has a `_key`: a string deeper than a
  // row's own is found again by those only (`RowPath`).
  function keyed(el) {
    var rows = el.name.match(/\[\d+\]/g) || [];
    if (!rows.length || (rows.length === 1 && /\[\d+\]\.[^.[]+$/.test(el.name))) return true;
    var at = /\[\d+\]/g;
    while (at.exec(el.name)) {
      var key = el.form.elements.namedItem(el.name.slice(0, at.lastIndex) + "._key");
      if (!key || !key.value) return false;
    }
    return true;
  }

  // The hidden input a rich text editor writes its words to.
  function richField(el) {
    if (!ours(el) || el.type !== "hidden") return false;
    var wrap = el.closest('[phx-update="ignore"]');
    if (!wrap || !wrap.querySelector("bp-rich-text-editor")) return false;
    return wrap.hasAttribute("data-pt-subfield") || named(el);
  }

  function told(el) {
    return richField(el) || (field(el) && named(el) && keyed(el));
  }

  // A hidden input no patch draws again: it holds what was chosen or written.
  function carried(el) {
    return ours(el) && el.type === "hidden" && !!el.closest('[phx-update="ignore"]');
  }

  // A drop-down that shows what was chosen in it here, not what the server drew.
  function choice(el) {
    return ours(el) && el.tagName === "SELECT" && !el.disabled && chosen.get(el) === el.value;
  }

  // What the server drew as chosen; LiveView sets the value over it.
  function drawn(el) {
    var option = el.querySelector("option[selected]");
    return option && option.value;
  }

  // LiveView marks an input from its post until the server's answer.
  function unanswered(el) {
    return el.hasAttribute("data-phx-ref-lock");
  }

  function now() {
    return Date.now();
  }

  document.addEventListener(
    "input",
    function (e) {
      if (!ours(e.target)) return;
      last.forEach(function (_at, el) {
        if (!el.isConnected) last.delete(el);
      });
      last.set(e.target, now());
      if (e.target.tagName === "SELECT") chosen.set(e.target, e.target.value);
      if (down) typed.add(e.target);
      asked.delete(e.target);
    },
    true,
  );

  // LiveView's main view announces a dropped channel this way (`displayError`),
  // and again for each attempt that fails.
  window.addEventListener("phx:page-loading-start", function (e) {
    if (!e.detail || e.detail.kind !== "error" || down) return;
    down = true;
    doc = docOf(form());
    var t = now();
    last.forEach(function (at, el) {
      if (!el.isConnected || !ours(el)) return;
      if (t - at <= RECENT_MS || (unanswered(el) && (told(el) || carried(el)))) typed.add(el);
      else if (unanswered(el) && choice(el)) {
        typed.add(el);
        asked.add(el);
      }
    });
  });

  // It is back, whatever page is open: the next drop is a new one.
  window.addEventListener("phx:page-loading-stop", function (e) {
    if (!down || !e.detail || e.detail.kind !== "initial") return;
    queueMicrotask(settle);
  });

  // As a keystroke would, but alone and without the field's delay: LiveView
  // posts a waiting input when it blurs.
  function send(el) {
    var f = el.form;
    f.setAttribute(ONLY, "1");
    try {
      el.dispatchEvent(new Event("input", { bubbles: true }));
      el.dispatchEvent(new Event("blur"));
    } finally {
      f.removeAttribute(ONLY);
    }
  }

  function settle() {
    var same = docOf(form()) === doc;
    var fields = kept;
    var others = same ? Array.from(typed).filter(function (el) {
      return richField(el) || (fields.length > 0 && (carried(el) || choice(el)));
    }) : [];
    down = false;
    doc = null;
    typed.clear();
    asked.clear();
    kept = [];

    fields.concat(others).forEach(function (el) {
      if (document.body.contains(el) && ours(el)) send(el);
    });
  }

  // The same input in the patch. A row that moved gives its inputs the name
  // of its new place; its id names the row.
  function sameInput(fromEl, toEl) {
    if (!toEl || toEl.tagName !== fromEl.tagName || !toEl.name) return false;
    if (toEl.name === fromEl.name) return true;
    return !!fromEl.id && fromEl.id === toEl.id && shape(fromEl.name) === shape(toEl.name);
  }

  // Called for each patched element, before LiveView's own rule. Each view
  // rejoins with its own patch (a nested one, like the server vitals, may
  // come first), and what came for the page meanwhile is drawn after it.
  function keep(fromEl, toEl) {
    // Somebody else chose since: a choice from long ago is not sent over theirs.
    if (asked.has(fromEl) && toEl.tagName === "SELECT") {
      if (drawn(toEl) !== drawn(fromEl) && drawn(toEl) !== chosen.get(fromEl)) typed.delete(fromEl);
    }
    if (!down || !field(fromEl) || !sameInput(fromEl, toEl)) return;
    if (!typed.has(fromEl) || fromEl.readOnly || toEl.readOnly || toEl.disabled) return;
    if (docOf(form()) !== doc) return;
    if (fromEl.value === toEl.value) return;
    toEl.value = fromEl.value;
    if (kept.indexOf(fromEl) < 0) kept.push(fromEl);
  }

  window.BarkparkRejoinWords = keep;
})();
