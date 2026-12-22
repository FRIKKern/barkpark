// bp-rejoin-words.js — task-293499f7e5ae7607: what was typed while the
// socket was down is still there after the rejoin, focused or not.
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
//     before it dropped (a debounced post that never left), or whose post
//     the server never answered (a line that died unnoticed), is remembered;
//   * the rejoin's patch (root.html.heex's `onBeforeElUpdated` hands each
//     patched element here before LiveView's rule runs) leaves such a field
//     showing what was typed, as LiveView leaves the focused one;
//   * right after the patch, each field kept is posted as a keystroke would
//     post it, without its delay: the desk draws again as it loads, and a
//     second patch inside the delay put the stored value back before the post
//     left (task-39a0fec32d005c71). A posted field is LiveView's to keep until
//     the server answers. The post carries the number of the value it was typed from
//     (`_bp_seen`, `onBorn` keeps it for a field that shows other text), so
//     the server reads it as typed on that value: written when nobody else
//     changed the field, merged or held with the banner when somebody did.
//
// A rich text's editor sits in a phx-update="ignore" wrapper, so the patch
// leaves its words on the page, but the post its hidden input made while the
// socket was down went nowhere: the words were shown and not stored
// (task-39a0fec32d005c71). It is posted again after the rejoin's patch, with
// the number and digest of the value it was typed on (bp-rt-remote.js), which
// the server reads as it reads the text fields'.
//
// A choice in a list is kept as typed words are, but only when the server
// still draws the choice it was made from: it carries no number, so the
// server could not tell that somebody else chose meanwhile.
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

  var down = false; // the socket dropped; the next patch is the rejoin's
  var doc = null; // the editor's document when it dropped
  var typed = {}; // field name -> true: typed in while down (or just before)
  var last = {}; // field name -> when it was last typed in
  var kept = []; // fields the rejoin's patch left showing what was typed
  var rich = new Map(); // a rich text's hidden input -> when it last changed
  var unsent = new Set(); // those changed while down, or with no answer yet
  var settling = false;

  function form() {
    return document.getElementById("editor-form");
  }

  function docOf(f) {
    return f ? f.getAttribute("phx-value-_bp_doc") : null;
  }

  function field(el) {
    if (!el || el.nodeType !== 1 || !el.name || el.name.indexOf("doc[") !== 0) return false;
    if (el.tagName !== "TEXTAREA" && !(el.tagName === "SELECT" && !el.multiple) && !(el.tagName === "INPUT" && !NOT_TEXT.test(el.type))) return false;
    var f = el.form || (el.closest && el.closest("form"));
    return !!f && f.id === "editor-form";
  }

  // The choice the server drew.
  function drawn(select) {
    var option = select.querySelector("option[selected]") || select.options[0];
    return option ? option.value : null;
  }

  // Marks `value` as the drawn choice of the list the patch reads.
  function choose(select, value) {
    var options = Array.prototype.slice.call(select.options);
    if (!options.some(function (o) { return o.value === value; })) return false;
    options.forEach(function (o) {
      o.toggleAttribute("selected", o.value === value);
    });
    select.value = value;
    return true;
  }

  // The hidden input a rich text editor writes its words to.
  function richField(el) {
    if (!el || el.nodeType !== 1 || el.type !== "hidden" || !el.name || el.name.indexOf("doc[") !== 0) return false;
    if (!el.form || el.form.id !== "editor-form") return false;
    var wrap = el.closest('[phx-update="ignore"]');
    return !!wrap && !!wrap.querySelector("bp-rich-text-editor");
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
      if (richField(e.target)) {
        rich.set(e.target, now());
        if (down) unsent.add(e.target);
        return;
      }
      if (!field(e.target)) return;
      last[e.target.name] = now();
      if (down) typed[e.target.name] = true;
    },
    true,
  );

  // LiveView's main view announces a dropped channel this way (`displayError`).
  window.addEventListener("phx:page-loading-start", function (e) {
    if (!e.detail || e.detail.kind !== "error" || down) return;
    down = true;
    var f = form();
    doc = docOf(f);
    var t = now();
    Object.keys(last).forEach(function (name) {
      if (t - last[name] <= RECENT_MS) typed[name] = true;
    });
    rich.forEach(function (at, el) {
      if (!el.isConnected) rich.delete(el);
      else if (t - at <= RECENT_MS || unanswered(el)) unsent.add(el);
    });
    Array.prototype.forEach.call(f ? f.elements : [], function (el) {
      if (field(el) && unanswered(el)) typed[el.name] = true;
    });
  });

  function settle() {
    var fields = kept;
    if (docOf(form()) === doc) unsent.forEach(function (el) {
      if (richField(el)) fields.push(el);
    });
    unsent.clear();
    down = false;
    doc = null;
    typed = {};
    kept = [];
    settling = false;
    fields.forEach(function (el) {
      if (!document.body.contains(el) || !(field(el) || richField(el))) return;
      el.dispatchEvent(new Event("input", { bubbles: true }));
      // LiveView posts a waiting input at once when it blurs.
      el.dispatchEvent(new Event("blur"));
    });
  }

  // Called for each patched element, before LiveView's own rule. Each view
  // rejoins with its own patch (a nested one, like the server vitals, may
  // come first), so the rejoin is over once the patch that drew the editor
  // form has run.
  function keep(fromEl, toEl) {
    if (!down || !fromEl || fromEl.nodeType !== 1) return;
    if (!settling && (fromEl.id === "editor-form" || field(fromEl))) {
      settling = true;
      // Before the next message from the server is read.
      queueMicrotask(settle);
    }
    if (!field(fromEl) || !toEl || toEl.name !== fromEl.name || toEl.tagName !== fromEl.tagName) return;
    if (!typed[fromEl.name] || fromEl.readOnly || toEl.readOnly) return;
    if (docOf(form()) !== doc) return;
    if (fromEl.value === toEl.value) return;
    if (fromEl.tagName === "SELECT") {
      if (toEl.disabled || drawn(fromEl) !== drawn(toEl) || !choose(toEl, fromEl.value)) return;
    } else toEl.value = fromEl.value;
    kept.push(fromEl);
  }

  window.BarkparkRejoinWords = keep;
})();
