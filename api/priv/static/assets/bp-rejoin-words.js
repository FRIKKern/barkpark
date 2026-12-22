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
// Two rules for what is sent:
//
//   * Only the fields the server can tell such a thing about are sent this
//     way: the ones the form names in `data-bp-words` (`RejoinWords`), and the
//     rich texts of objects and rows. Any other words typed in (a language's
//     text) are then posted as they were before: with the whole form, after the
//     field's delay.
//   * One post is one field (`phx-value-_bp_only`). The rest of the form can
//     show values from before the drop, in widgets no patch draws again, and
//     would be written over what others saved meanwhile.
//
// The line is back when LiveView says so for the main view
// (`phx:page-loading-stop`, after the rejoin's patch and its events), on a page
// with no editor form as well. The posts wait for the microtasks the patch
// left: bp-rt-rename.js gives the inputs of a moved row their new names in one.
// They leave before the next message is read. LiveView then holds the form
// until the server answers, so a redraw as the desk loads cannot put the stored
// value back first.
//
// A choice, a switch, a date, a number, a slug, an address and what is picked
// in a widget are never sent by the page itself (task-f52ddf06af07cceb): nobody
// can tell for certain that they were not changed by somebody else, or that the
// row they were in is still the one at that place. The page shows what is
// stored, and tells the server what the person had chosen, in one post that
// writes nothing (`phx-value-_bp_told`). The field then says that it is not
// saved, and the person chooses again.
//
// On a page of a former version (`OldPage`) nothing is sent or changed: what was
// written stays, to be copied.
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
  var last = new Map(); // an input of the form -> its last change: when, and what to
  var stored = new Map(); // a picked input -> what the rejoin's patch draws in it
  var typed = new Set(); // those changed while down, just before, or unanswered
  var kept = []; // fields the rejoin's patch left showing what was typed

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

  // An input that is picked, not written in: a switch, a choice, a date and the
  // like. A slug and a code with suggestions are text boxes of the same kind.
  function picked(el) {
    if (!ours(el) || told(el)) return false;
    if (el.tagName === "SELECT") return !el.multiple;
    if (el.type === "checkbox") return el.hasAttribute("data-switch-value");
    if (el.type !== "text") return el.type === "radio" || (field(el) && el.tagName === "INPUT");
    return el.hasAttribute("data-codelist-combobox") || !!el.parentElement.querySelector("[data-slug-source]");
  }

  // The radio buttons of one choice; any other input alone.
  function group(el) {
    return el.type !== "radio" ? [el] : Array.prototype.filter.call(el.form.elements, function (one) {
      return one.type === "radio" && one.name === el.name;
    });
  }

  function value(el) {
    if (el.type === "checkbox") return String(el.checked);
    if (el.type !== "radio") return el.value;
    return group(el).reduce(function (on, one) { return one.checked ? one.value : on; }, "");
  }

  // What the server drew in it: a radio button says it for itself.
  function drawn(el) {
    if (el.type === "checkbox") return el.getAttribute("data-switch-value");
    if (el.type === "radio") return el.hasAttribute("checked") ? el.value : "";
    if (el.tagName !== "SELECT") return el.getAttribute("value") || "";
    var on = el.querySelectorAll("option[selected]");
    var option = on[on.length - 1] || el.options[0];
    return option ? option.value : "";
  }

  function draw(el, to) {
    if (el.type === "checkbox") el.checked = to === "true";
    else if (el.type !== "radio") el.value = to;
    else group(el).forEach(function (one) { one.checked = one.value === to; });
  }

  // As the person reads it: a choice and a switch by their words.
  function words(el, of) {
    var at = null;
    if (el.type === "checkbox") {
      var label = el.closest("label");
      at = label && label.querySelector(of === "true" ? ".form-switch-state-on" : ".form-switch-state-off");
    } else if (el.type === "radio") {
      var one = group(el).filter(function (r) { return r.value === of; })[0];
      at = one && one.closest("label");
    } else if (el.tagName === "SELECT") {
      at = Array.prototype.filter.call(el.options, function (o) { return o.value === of; })[0];
    }
    return ((at && at.textContent) || of).trim().replace(/\s+/g, " ").slice(0, 200);
  }

  // The `_key` of each row the input is in: which rows, whatever their places.
  function rows(el) {
    var keys = [];
    var at = /\[\d+\]/g;
    while (at.exec(el.name)) {
      var key = el.form.elements.namedItem(el.name.slice(0, at.lastIndex) + "._key");
      keys.push((key && key.value) || null);
    }
    return keys;
  }

  // What the person did last with an input, and where.
  function change(el) {
    var c = { at: now(), name: el.name, picked: picked(el), words: field(el) || richField(el) };
    if (c.picked) {
      c.value = value(el);
      c.said = words(el, c.value);
      c.rows = rows(el);
    }
    return c;
  }

  // LiveView posts a waiting input as it blurs. While the line is down that goes
  // nowhere, and nothing is left to go with the whole form when it is back.
  function flush(el) {
    if (down) el.dispatchEvent(new Event("blur"));
  }

  // After LiveView's own listener, which is there since the page connected.
  function flushLater() {
    window.addEventListener("input", function (e) {
      if (ours(e.target)) flush(e.target);
    });
    flushLater = function () {};
  }

  document.addEventListener(
    "input",
    function (e) {
      if (!ours(e.target)) return;
      last.forEach(function (_at, el) {
        if (!el.isConnected) last.delete(el);
      });
      last.set(e.target, change(e.target));
      if (down) typed.add(e.target);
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
    last.forEach(function (c, el) {
      if (!el.isConnected || !ours(el)) return;
      if (t - c.at <= RECENT_MS || (unanswered(el) && (told(el) || !c.words || c.picked))) typed.add(el);
    });
    typed.forEach(flush);
    flushLater();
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
  function send(el, mark, with_) {
    var f = el.form;
    f.setAttribute(mark || ONLY, with_ || "1");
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

  // What became of a change that is not sent. The field is shown as stored, if
  // it is still for certain the same one: in the same rows. Words are sent; the
  // ones of a field that is gone are told, to be copied.
  function notSent(el, c) {
    if (c.words && !c.picked) {
      var text = new DOMParser().parseFromString(el.value, "text/html").body.textContent;
      return here(el) ? null : { name: c.name, mine: (el.type === "hidden" ? text : el.value).slice(0, 2000) };
    }
    if (!c.picked) return { name: c.name };
    var sure = here(el) && stored.has(el) && shape(el.name) === shape(c.name) &&
      c.rows.indexOf(null) < 0 && String(rows(el)) === String(c.rows);
    if (!sure) return { name: c.name, mine: c.said };
    var is = group(el).reduce(function (on, one) { return stored.get(one) || on; }, "");
    draw(el, is);
    return is === c.value ? null : { name: c.name, mine: c.said, stored: words(el, is) };
  }

  function settle() {
    var same = docOf(form()) === doc;
    var fields = kept.filter(here);
    var changes = same ? Array.from(typed) : [];
    var old = document.querySelector("[data-old-page]");
    down = false;

    if (old) {
      changes.forEach(function (el) {
        var c = last.get(el);
        if (c && c.picked && here(el)) draw(el, c.value);
      });
    } else {
      fields.concat(changes.filter(richField)).filter(here).filter(told).forEach(function (el) { send(el); });
      var said = {};
      changes.forEach(function (el) {
        var c = last.get(el);
        if (c) said[c.name] = notSent(el, c) || said[c.name];
      });
      said = Object.keys(said).map(function (name) { return said[name]; }).filter(Boolean);
      var seen = form() && form().querySelector('input[name="_bp_seen"]');
      if (said.length && seen) send(seen, TOLD, JSON.stringify(said));
      setTimeout(function () {
        fields.filter(here).forEach(function (el) {
          if (field(el) && !told(el)) post(el);
        });
      }, 0);
    }
    doc = null;
    typed.clear();
    stored.clear();
    kept = [];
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
    if (down && toEl && toEl.nodeType === 1 && picked(fromEl)) {
      stored.set(fromEl, drawn(toEl));
      return;
    }
    if (!down || !field(fromEl) || !sameInput(fromEl, toEl)) return;
    if (!typed.has(fromEl) || fromEl.readOnly || toEl.readOnly || toEl.disabled) return;
    if (docOf(form()) !== doc) return;
    if (fromEl.value === toEl.value) return;
    toEl.value = fromEl.value;
    if (kept.indexOf(fromEl) < 0) kept.push(fromEl);
  }

  // What is picked while the line is down is shown until it is back.
  keep.holds = function (el) {
    return down && picked(el);
  };

  window.BarkparkRejoinWords = keep;
})();
