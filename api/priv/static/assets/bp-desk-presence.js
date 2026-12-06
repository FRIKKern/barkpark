// bp-desk-presence.js: the field each person is in, as the TanStack Studio's
// presence (task-0f177cafe17f0fed).
//
// SENT. The field this tab has focused in the open document goes into its
// presence meta (`desk-presence-field`, `LiveRefresh.put_field/3`), as
// TanStack's path: `doc[title]` is `title`, `doc[meta].label` is
// `meta.label`, and a row of an array is named by its key, so
// `doc[meta].rows[0].rt` is `meta.rows[_key=="r1"].rt`. A field drawn as
// something other than its input (a rich text, a widget) is named by the
// nearest form input around it, or a canvas by its `data-field`, never by
// an input outside its own field (`.editor-field`). When the focus leaves the form, the path is
// nil. One send at most per 250 ms, the last focus kept, and only when the
// path changed. The send names the document, and the server drops one
// for a document no longer open. A move to another document tracks a fresh
// meta without the field (`Shared.track_presence/1`), so after each live
// navigation the focus is sent again.
//
// FOCUSED. The editing pane's `data-desk-path` is the field its URL names
// (`,path=`: a who-is-here row, a reload, a copied link). It is focused once
// per document and path, by the Validation panel's jump
// (`BarkparkDeskValidation.goTo`, which opens the folds around it and waits
// for it to be drawn). A path the panel's own jump just took
// (`desk:goto-field`) is not jumped to again.
(function () {
  "use strict";
  if (window.BarkparkDeskPresence) return;

  var THROTTLE_MS = 250;
  var FIELD = 'input[name^="doc["]:not([name$="._key"]):not([name$="._type"]), textarea[name^="doc["]';
  var STEP = /^(?:\.([^.[\]]+)|\[(\d+)\]|\[([^\]]+)\])/;

  var sent; // the last "doc\npath" sent; undefined: nothing yet on this document
  var timer = null;
  var aimed = null; // the last "doc\npath" focused from the URL
  var picked = null; // {path, at}: the Validation panel's jump, just now

  function editing() {
    return document.querySelector("[data-pane-editing]");
  }

  function docOf(pane) {
    var name = (pane && pane.getAttribute("data-pane")) || "";
    return name.indexOf("doc:") === 0 ? name.slice(4) : null;
  }

  // The path of the field `el` is in: its own input, else the nearest input
  // around it, else a canvas's `data-field` (the body's canvas has no
  // input). Never past `el`'s field (`.editor-field`): a field with none of
  // these is no path, not the form's first input.
  function pathOf(el, pane) {
    for (var node = el; node && node !== pane; node = node.parentElement) {
      if (node.matches && node.matches(FIELD)) return toPath(node.getAttribute("name"), pane);
      var inside = node.querySelector && node.querySelector(FIELD);
      if (inside) return toPath(inside.getAttribute("name"), pane);
      var host = node.getAttribute && node.getAttribute("data-field");
      if (host) return host;
      if (node.classList && node.classList.contains("editor-field")) return null;
    }
    return null;
  }

  function keyOf(pane, prefix) {
    var keys = pane.querySelectorAll('input[name$="._key"]');
    for (var i = 0; i < keys.length; i++) {
      if (keys[i].getAttribute("name") === prefix + "._key") return keys[i].value;
    }
    return null;
  }

  // A form input's name as TanStack's path; null when it is not a field's.
  function toPath(name, pane) {
    var m = /^doc\[([^\]]+)\](.*)$/.exec(name || "");
    if (!m) return null;
    var out = m[1];
    var prefix = "doc[" + m[1] + "]";
    var rest = m[2];
    while (rest) {
      var s = STEP.exec(rest);
      if (!s) return out;
      if (s[2] !== undefined) {
        var key = keyOf(pane, prefix + s[0]);
        if (!key) return out;
        out += '[_key=="' + key + '"]';
      } else {
        out += "." + (s[1] !== undefined ? s[1] : s[3]);
      }
      prefix += s[0];
      rest = rest.slice(s[0].length);
    }
    return out;
  }

  // The field the focus is in now, in the open document: {doc, path}.
  function current() {
    var pane = editing();
    var doc = docOf(pane);
    if (!doc) return null;
    var active = document.activeElement;
    return {doc: doc, path: active && pane.contains(active) ? pathOf(active, pane) : null};
  }

  function flush() {
    timer = null;
    var now = current();
    var push = document.getElementById("desk-panes");
    if (!now || !push || !push.bpPush) return;
    var key = now.doc + "\n" + (now.path || "");
    if (key === sent || (sent === undefined && !now.path)) return;
    sent = key;
    push.bpPush("desk-presence-field", {doc: now.doc, path: now.path});
  }

  function soon() {
    if (!timer) timer = setTimeout(flush, THROTTLE_MS);
  }

  // The row index of the array item `path` names by key, for the jump.
  function itemOf(pane, path) {
    var m = /\[_key=="([^"]*)"\]/.exec(path);
    if (!m) return undefined;
    var keys = pane.querySelectorAll('input[name$="._key"]');
    for (var i = 0; i < keys.length; i++) {
      if (keys[i].value === m[1]) {
        var at = /\[(\d+)\]\._key$/.exec(keys[i].getAttribute("name"));
        if (at) return Number(at[1]);
      }
    }
    return undefined;
  }

  function aim() {
    var pane = editing();
    var path = pane && pane.getAttribute("data-desk-path");
    if (!path) {
      aimed = null;
      return;
    }
    var key = docOf(pane) + "\n" + path;
    if (key === aimed) return;
    var jump = window.BarkparkDeskValidation;
    if (!jump) return void setTimeout(aim, 100);
    aimed = key;
    if (picked && picked.path === path && Date.now() - picked.at < 2000) return;
    jump.goTo(path, itemOf(pane, path));
  }

  var queued = false;
  new MutationObserver(function () {
    if (queued) return;
    queued = true;
    setTimeout(function () {
      queued = false;
      aim();
    }, 0);
  }).observe(document.documentElement, {
    subtree: true,
    childList: true,
    attributes: true,
    attributeFilter: ["data-desk-path", "data-pane"],
  });

  document.addEventListener("focusin", soon);
  document.addEventListener("focusout", soon);
  window.addEventListener("phx:page-loading-stop", function () {
    sent = undefined;
    soon();
  });
  window.addEventListener("desk:goto-field", function (e) {
    picked = {path: (e.detail && e.detail.path) || null, at: Date.now()};
  });

  aim();
  window.BarkparkDeskPresence = {toPath: toPath, current: current};
})();
