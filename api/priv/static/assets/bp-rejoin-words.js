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
// What is sent, and how:
//
//   * One post is one field (`phx-value-_bp_only`, `RejoinWords`). The rest of
//     the form can show values from before the drop, in widgets no patch draws
//     again, and would be written over what others saved meanwhile.
//   * Free text and rich text (`data-bp-words`, and the rich texts of objects
//     and rows): the server can tell that somebody else saved meanwhile, and
//     merges or holds.
//   * Any other input the patch draws, a switch, a choice, a date, a number, a
//     slug, an address, a language's plain text (task-f52ddf06af07cceb): the
//     page tells it itself. What the field showed as the line went is what the
//     change was made from. The rejoin's patch draws what is stored now. The
//     same: nobody else changed it, and the change is put back and sent.
//     Another: theirs is shown, and the person is told what they had chosen
//     (`phx-value-_bp_told`; nothing is written).
//   * A widget no patch draws (a picture, a reference, a language's rich text, a
//     date with a time, a colour) goes along with the whole form when a text was
//     typed in too, as before. If not, the person is told that it is not saved.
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
  var TOLD = "phx-value-_bp_told";

  var down = false; // the socket dropped, and is not back
  var doc = null; // the editor's document when it dropped
  var last = new Map(); // an input of the form -> when it last changed
  var typed = new Set(); // those changed while down, just before, or unanswered
  var kept = []; // fields the rejoin's patch left showing what was typed
  var mine = new Map(); // a plain input -> what the person last gave it
  var base = new Map(); // what each plain input showed as the line went
  var theirs = new Map(); // what the rejoin's patch draws in one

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

  // LiveView marks an input from its post until the server's answer.
  function unanswered(el) {
    return el.hasAttribute("data-phx-ref-lock");
  }

  function now() {
    return Date.now();
  }

  // The radio buttons of one choice, in their order; any other input alone.
  function group(el) {
    if (el.type !== "radio") return [el];
    return Array.prototype.filter.call(el.form.elements, function (one) {
      return one.type === "radio" && one.name === el.name;
    });
  }

  // An input whose value the patch draws as it is stored.
  function plain(el) {
    if (!ours(el) || told(el) || el.closest('[phx-update="ignore"]')) return false;
    if (el.tagName === "SELECT") return !el.multiple;
    if (el.type === "checkbox") return el.hasAttribute("data-switch-value");
    return el.type === "radio" || field(el);
  }

  function shown(el) {
    if (el.type === "checkbox") return String(el.checked);
    if (el.type !== "radio") return el.value;
    var on = group(el).filter(function (one) { return one.checked; })[0];
    return on ? on.value : "";
  }

  // What the server drew in it. A radio button says it for itself alone.
  function drawn(el) {
    if (el.type === "checkbox") return el.getAttribute("data-switch-value");
    if (el.type === "radio") return el.hasAttribute("checked") ? el.value : "";
    if (el.tagName === "TEXTAREA") return el.defaultValue;
    if (el.tagName !== "SELECT") return el.getAttribute("value") || "";
    var on = el.querySelectorAll("option[selected]");
    var option = on[on.length - 1] || el.options[0];
    return option ? option.value : "";
  }

  function draw(el, value) {
    if (el.type === "checkbox") el.checked = value === "true";
    else if (el.type !== "radio") el.value = value;
    else group(el).forEach(function (one) { one.checked = one.value === value; });
  }

  // As the person reads it: a choice by its words, a switch by its own.
  function said(el, value) {
    var words = null;
    if (el.type === "checkbox") {
      var label = el.closest("label");
      words = label && label.querySelector(value === "true" ? ".form-switch-state-on" : ".form-switch-state-off");
    } else if (el.type === "radio") {
      var one = group(el).filter(function (r) { return r.value === value; })[0];
      words = one && one.closest("label");
    } else if (el.tagName === "SELECT") {
      words = Array.prototype.filter.call(el.options, function (o) { return o.value === value; })[0];
    }
    return ((words && words.textContent) || value).trim().replace(/\s+/g, " ").slice(0, 200);
  }

  function changed(el, at) {
    typed.add(el);
    if (plain(el)) mine.set(group(el)[0], at.value);
  }

  document.addEventListener(
    "input",
    function (e) {
      if (!ours(e.target)) return;
      last.forEach(function (_at, el) {
        if (!el.isConnected) last.delete(el);
      });
      var at = { at: now(), value: shown(e.target) };
      last.set(e.target, at);
      if (down) changed(e.target, at);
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
    Array.prototype.forEach.call(form() ? form().elements : [], function (el) {
      if (plain(el) && !base.has(group(el)[0])) base.set(group(el)[0], shown(el));
    });
    last.forEach(function (at, el) {
      if (!el.isConnected || !ours(el)) return;
      if (t - at.at > RECENT_MS && !unanswered(el)) return;
      changed(el, at);
      // Changed before the line went: made from what the server drew last.
      if (plain(el)) base.set(group(el)[0], group(el).map(drawn).join(""));
    });
  });

  // It is back, whatever page is open: the next drop is a new one.
  window.addEventListener("phx:page-loading-stop", function (e) {
    if (!down || !e.detail || e.detail.kind !== "initial") return;
    queueMicrotask(settle);
  });

  function post(el) {
    el.dispatchEvent(new Event("input", { bubbles: true }));
  }

  // As a keystroke would, but alone and without the field's delay: LiveView
  // posts a waiting input when it blurs.
  function send(el, mark, value) {
    var f = el.form;
    f.setAttribute(mark || ONLY, value || "1");
    try {
      post(el);
      el.dispatchEvent(new Event("blur"));
    } finally {
      f.removeAttribute(mark || ONLY);
    }
  }

  function here(el) {
    return document.body.contains(el);
  }

  function settle() {
    var same = docOf(form()) === doc;
    var changes = same ? Array.from(typed).filter(here) : [];
    var texts = kept.filter(here).concat(changes.filter(richField)).filter(told);
    var widgets = changes.filter(function (el) { return !told(el) && !plain(el); });
    var sent = texts.slice();
    var tell = [];

    mine.forEach(function (value, el) {
      // Not drawn: the field is gone, or another document is.
      if (!same || !here(el) || !theirs.has(el) || theirs.get(el) === value) return;
      var alone = theirs.get(el) === base.get(el);
      var open = !el.disabled && !el.readOnly;
      draw(el, alone && open ? value : theirs.get(el));
      if (alone && open) sent.push(el);
      else tell.push([el, alone ? {} : { mine: said(el, value), stored: said(el, theirs.get(el)) }]);
    });
    down = false;
    doc = null;
    kept = [];
    [typed, mine, base, theirs].forEach(function (all) { all.clear(); });

    sent.forEach(function (el) { send(el); });
    var text = sent.filter(field)[0];
    if (widgets.length && text) setTimeout(function () { if (here(text)) post(text); }, 0);
    else widgets.forEach(function (el) { tell.push([el, {}]); });
    // Last: a post of the same field after it is a new try of it.
    tell.forEach(function (t) { send(t[0], TOLD, JSON.stringify(t[1])); });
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
    if (!down || !ours(fromEl) || !sameInput(fromEl, toEl)) return;
    if (plain(fromEl)) {
      var one = group(fromEl)[0];
      // Each button of a choice is patched by itself; the first starts anew.
      theirs.set(one, (fromEl === one ? "" : theirs.get(one) || "") + drawn(toEl));
      return;
    }
    if (!field(fromEl)) return;
    if (!typed.has(fromEl) || fromEl.readOnly || toEl.readOnly || toEl.disabled) return;
    if (docOf(form()) !== doc) return;
    if (fromEl.value === toEl.value) return;
    toEl.value = fromEl.value;
    if (kept.indexOf(fromEl) < 0) kept.push(fromEl);
  }

  // A change made while the line is down is kept until it is back.
  keep.holds = function (el) {
    return down && plain(el);
  };

  window.BarkparkRejoinWords = keep;
})();
