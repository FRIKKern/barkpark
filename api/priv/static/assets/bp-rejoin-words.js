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
//     before it dropped (a debounced post that never left), is remembered;
//   * the rejoin's patch (root.html.heex's `onBeforeElUpdated` hands each
//     patched element here before LiveView's rule runs) leaves such a field
//     showing what was typed, as LiveView leaves the focused one;
//   * after the patch, each field kept is posted as a keystroke would post
//     it. The post carries the number of the value it was typed from
//     (`_bp_seen`, `onBorn` keeps it for a field that shows other text), so
//     the server reads it as typed on that value: written when nobody else
//     changed the field, merged or held with the banner when somebody did.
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
  var lastDoc = null; // the document those names were typed in
  var kept = []; // fields the rejoin's patch left showing what was typed
  var settling = false;

  function form() {
    return document.getElementById("editor-form");
  }

  function docOf(f) {
    return f ? f.getAttribute("phx-value-_bp_doc") : null;
  }

  function field(el) {
    if (!el || el.nodeType !== 1 || !el.name || el.name.indexOf("doc[") !== 0) return false;
    if (el.tagName !== "TEXTAREA" && !(el.tagName === "INPUT" && !NOT_TEXT.test(el.type))) return false;
    var f = el.form || (el.closest && el.closest("form"));
    return !!f && f.id === "editor-form";
  }

  function now() {
    return Date.now();
  }

  document.addEventListener(
    "input",
    function (e) {
      if (!field(e.target)) return;
      last[e.target.name] = now();
      lastDoc = docOf(form());
      if (down) typed[e.target.name] = true;
    },
    true,
  );

  // The form is gone, or shows another document: the names typed in the last
  // one say nothing about the fields drawn next. If the socket dropped, the
  // rejoin is over too: no field it held is on the page.
  window.addEventListener("bp:patch-end", function () {
    var f = form();
    if (docOf(f) !== lastDoc) last = {};
    if (down && !settling && (!f || docOf(f) !== doc)) settle();
  });

  // LiveView's main view announces a dropped channel this way (`displayError`).
  window.addEventListener("phx:page-loading-start", function (e) {
    if (!e.detail || e.detail.kind !== "error" || down) return;
    down = true;
    doc = docOf(form());
    var t = now();
    Object.keys(last).forEach(function (name) {
      if (t - last[name] <= RECENT_MS) typed[name] = true;
    });
  });

  function settle() {
    var fields = kept;
    down = false;
    doc = null;
    typed = {};
    kept = [];
    settling = false;
    fields.forEach(function (el) {
      if (!document.body.contains(el) || !field(el)) return;
      el.dispatchEvent(new Event("input", { bubbles: true }));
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
      setTimeout(settle, 0);
    }
    if (!field(fromEl) || !toEl || toEl.name !== fromEl.name || toEl.tagName !== fromEl.tagName) return;
    if (!typed[fromEl.name] || fromEl.readOnly || toEl.readOnly) return;
    if (docOf(form()) !== doc) return;
    if (fromEl.value === toEl.value) return;
    toEl.value = fromEl.value;
    kept.push(fromEl);
  }

  window.BarkparkRejoinWords = keep;
})();
