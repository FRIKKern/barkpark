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
// an input outside its own field (`.editor-field`). A button outside an
// input is named by its own field (Field actions) or array (Add item), and
// desk chrome outside any field is nil. When the focus leaves the form, the
// path is nil. One send at most per 250 ms, the last focus kept, and only when the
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
//
// DRAWN. The editing pane's `data-desk-others` (`Desk.PresenceOthers`) lists
// the other people in this document and the field each is in. Each shows
// in the pane's `[data-desk-presence-layer]`, as the TanStack Studio's:
// - an avatar stack at the right of the field's label (`FieldPresence`);
// - for a field scrolled out of view, a `.presence-hint.above` or `.below`
//   pill at that edge, which scrolls to it (`PresenceHints`).
// A path is shown on the field whose id, `data-field` or input names it.
// A block of a rich text (`body[_key=="b1"]`) or a field not drawn falls
// back to the place of the path around it (`placeOf`). The stack is one
// avatar per person, at most 3, with a counter of the rest first.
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

  // The path of the field `el` is in: its own input, else an array's own
  // path (its Add item), else the nearest input around it, else a canvas's
  // `data-field` (the body's canvas has no input). At `el`'s field
  // (`.editor-field`) it is that field's name, from its Field actions
  // button, or no path; above any field (desk chrome) no path. Never the
  // first input under a button (task-e7fd258b84c87fee).
  function pathOf(el, pane) {
    for (var node = el; node && node !== pane; node = node.parentElement) {
      if (node.matches && node.matches(FIELD)) return toPath(node.getAttribute("name"), pane);
      if (!node.querySelector) continue;
      if (node.hasAttribute("data-array-path")) return toPath(node.getAttribute("data-array-path"), pane);
      if (node.classList.contains("editor-field")) {
        var own = node.querySelector(".field-actions > button[data-desk-field]");
        return own ? own.getAttribute("data-desk-field") : null;
      }
      if (node.querySelector(".editor-field")) return null;
      var inside = node.querySelector(FIELD);
      if (inside) return toPath(inside.getAttribute("name"), pane);
      var host = node.getAttribute("data-field");
      if (host) return host;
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
  // A redraw of what `draw` itself wrote finds nothing changed (`drawn`).
  new MutationObserver(function () {
    redraw();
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
    attributeFilter: [
      "data-desk-path",
      "data-pane",
      "data-desk-others",
      "open",
      "aria-expanded",
      "hidden",
      "aria-selected",
      "aria-hidden",
    ],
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

  // ── DRAWN ──────────────────────────────────────────────────────────

  function others(pane) {
    try {
      var list = JSON.parse(pane.getAttribute("data-desk-others") || "[]");
      return Array.isArray(list) ? list : [];
    } catch (e) {
      return [];
    }
  }

  function isOpen(el) {
    return !!(el.open || el.hasAttribute("open"));
  }

  function isClosedFieldset(node, el) {
    if (node.tagName !== "FIELDSET" || !node.hasAttribute("data-collapsible")) return false;
    var toggle = node.querySelector && node.querySelector(":scope > legend > .object-toggle");
    if (!toggle || toggle.getAttribute("aria-expanded") !== "false") return false;
    var legend = toggle.closest && toggle.closest("legend");
    return !(legend && legend.contains(el));
  }

  function isHidden(node) {
    if (node.hidden || (node.hasAttribute && node.hasAttribute("hidden"))) return true;
    return !!(
      node.getAttribute &&
      node.getAttribute("role") === "tabpanel" &&
      node.getAttribute("aria-hidden") === "true"
    );
  }

  function openDialogOf(el, pane) {
    for (var node = el; node && node !== pane; node = node.parentElement) {
      if (node.tagName === "DIALOG" && isOpen(node)) return node;
    }
    return null;
  }

  // Outermost closed `<dialog>`, `<details>`, collapsed `<fieldset data-collapsible>`,
  // or hidden tab/panel ancestor of `el` within `pane`, so an open inner fold never
  // masks a closed outer one.
  function outermostClosed(el, pane) {
    var closed = null;
    for (var node = el; node && node !== pane; node = node.parentElement) {
      if (
        ((node.tagName === "DIALOG" || node.tagName === "DETAILS") && !isOpen(node)) ||
        isClosedFieldset(node, el) ||
        isHidden(node)
      ) {
        closed = node;
      }
    }
    return closed;
  }

  function tabAnchorOf(node, pane, bound) {
    var root = bound || pane;
    var group = node.getAttribute && node.getAttribute("data-group");
    if (group && node.parentElement) {
      var tabs = node.parentElement.querySelectorAll(":scope > .bp-obj-tabs > .bp-obj-tab");
      for (var i = 0; i < tabs.length; i++) {
        if (tabs[i].getAttribute("data-group") === group && !isHidden(tabs[i]) && root.contains(tabs[i])) {
          return tabs[i];
        }
      }
    }
    var labelledBy = node.getAttribute && node.getAttribute("aria-labelledby");
    if (labelledBy) {
      var ids = labelledBy.trim().split(/\s+/);
      for (var j = 0; j < ids.length; j++) {
        var ref = ids[j] && document.getElementById(ids[j]);
        if (ref && root.contains(ref) && ref.getAttribute("role") === "tab" && !isHidden(ref)) return ref;
      }
    }
    if (node.id) {
      var controls = root.querySelectorAll('[role="tab"][aria-controls]');
      for (var k = 0; k < controls.length; k++) {
        if (controls[k].getAttribute("aria-controls") === node.id && !isHidden(controls[k])) return controls[k];
      }
    }
    return null;
  }

  function closestIn(el, selector, bound) {
    var match = el.closest && el.closest(selector);
    return match && (!bound || bound.contains(match)) ? match : null;
  }

  function named(pane, path) {
    var byId = document.getElementById(path);
    if (byId && pane.contains(byId)) return byId;
    var hosts = pane.querySelectorAll("[data-field]");
    for (var i = 0; i < hosts.length; i++) if (hosts[i].getAttribute("data-field") === path) return hosts[i];
    if (path.indexOf("[") >= 0) {
      var items = pane.querySelectorAll("[data-item-path]");
      var escapedItem = null;
      for (var m = 0; m < items.length; m++) {
        var itemPath = items[m].getAttribute("data-item-path");
        if (itemPath === path) return items[m];
        if (!escapedItem && itemPath.replace(/%(?:25|2E|5B|5D)/g, decodeURIComponent) === path) escapedItem = items[m];
      }
      if (escapedItem) return escapedItem;
    }
    var inputs = pane.querySelectorAll(FIELD);
    for (var j = 0; j < inputs.length; j++) if (toPath(inputs[j].getAttribute("name"), pane) === path) return inputs[j];
    var escaped = pane.querySelectorAll('[id*="%"]');
    for (var k = 0; k < escaped.length; k++) {
      if (escaped[k].id.replace(/%(?:25|2E|5B|5D)/g, decodeURIComponent) === path) return escaped[k];
    }
    return null;
  }

  // Where a matched element anchors: a top-level field uses its `.editor-field`;
  // a nested/array path anchors to its rendered subfield or row (`.bp-subfield`,
  // `.bp-array-row`, or the element itself) rather than climbing to the outer
  // array container. Inside a closed `<dialog>`, `<details>`, or collapsed
  // `<fieldset data-collapsible>`, anchor against the outermost closed ancestor
  // instead of a hidden element inside.
  function anchorOf(el, path, pane) {
    var closed = outermostClosed(el, pane);
    if (closed) {
      var outerDlg = openDialogOf(closed, pane);
      if (closed.tagName === "DIALOG") {
        return (
          closestIn(closed, ".bp-array-row, li", outerDlg) ||
          closestIn(closed, ".editor-field", outerDlg) ||
          (outerDlg ? closed.parentElement || el : el)
        );
      }
      if (isHidden(closed)) {
        var tab = tabAnchorOf(closed, pane, outerDlg);
        if (tab) return tab;
        return (
          (closed.parentElement &&
            (closestIn(closed.parentElement, ".bp-array-row, li", outerDlg) ||
              closestIn(closed.parentElement, ".editor-field", outerDlg))) ||
          null
        );
      }
      return closed;
    }
    var dlg = openDialogOf(el, pane);
    if (path.indexOf("[") >= 0 || path.indexOf(".") >= 0) {
      var nested = closestIn(el, ".bp-subfield, .bp-array-row", dlg);
      if (nested) return nested;
      if (el.tagName === "INPUT" && el.getAttribute("type") === "hidden") {
        var row = closestIn(el, "li", dlg);
        if (row) return row;
        return el.parentElement || el;
      }
      return el;
    }
    return closestIn(el, ".editor-field", dlg) || el;
  }

  // The field `path` is shown on; past a place not drawn, the one around it.
  function placeOf(pane, path) {
    while (path) {
      var el = named(pane, path);
      if (el) return anchorOf(el, path, pane);
      var cut = Math.max(path.lastIndexOf("."), path.lastIndexOf("["));
      path = cut > 0 ? path.slice(0, cut) : "";
    }
    return null;
  }

  function scrollerOf(el, root) {
    for (var node = el.parentElement; node && node !== root; node = node.parentElement) {
      if (/(auto|scroll)/.test(window.getComputedStyle(node).overflowY)) return node;
    }
    if (root && root.tagName === "DIALOG" && /(auto|scroll)/.test(window.getComputedStyle(root).overflowY)) {
      return root;
    }
    return null;
  }

  // One avatar per person, at most `max`; past that a counter of the rest first.
  function stack(people) {
    var seen = {};
    var all = people.filter(function (p) {
      return seen[p.k] ? false : (seen[p.k] = true);
    });
    var wrap = document.createElement("span");
    wrap.className = "p-avatars";
    wrap.setAttribute("role", "img");
    wrap.setAttribute("aria-label", all.map(function (p) { return p.n; }).join(", "));
    var hidden = all.length > 3 ? all.length - 2 : 0;
    if (hidden) {
      var more = document.createElement("span");
      more.className = "p-avatar more";
      more.textContent = String(hidden);
      more.title = all.slice(0, hidden).map(function (p) { return p.n; }).join(", ");
      wrap.appendChild(more);
    }
    all.slice(hidden).forEach(function (p) {
      var a = document.createElement("span");
      a.className = "p-avatar";
      a.style.background = p.c;
      a.title = p.n;
      a.textContent = p.i;
      wrap.appendChild(a);
    });
    return wrap;
  }

  var drawn = new WeakMap(); // layer -> what it shows, to skip a redraw that changes nothing
  var targets = new WeakMap(); // hint button -> current scroll target
  var hintMeta = new WeakMap(); // hint button -> {kind, box}
  var dialogLayerSeq = 0;

  function dialogLayer(dlg) {
    for (var i = 0; i < dlg.children.length; i++) {
      if (dlg.children[i].hasAttribute("data-desk-presence-dialog-layer")) return dlg.children[i];
    }
    var layer = document.createElement("div");
    var id = "bp-desk-presence-dialog-layer-" + ++dialogLayerSeq;
    while (document.getElementById(id)) {
      id = "bp-desk-presence-dialog-layer-" + ++dialogLayerSeq;
    }
    layer.id = id;
    layer.className = "dk-presence-layer";
    layer.setAttribute("phx-update", "ignore");
    layer.setAttribute("data-desk-presence-dialog-layer", "");
    // Preserve this client-only overlay across LiveView DOMPatch morphs of the
    // open dialog: LiveView's onBeforeNodeDiscarded keeps [data-phx-teleported]
    // nodes in place, and a disjoint client-only id prevents morphdom from
    // matching it with any server sibling or user-keyed bp-item-* row.
    var viewEl = dlg.closest && dlg.closest("[data-phx-session]");
    layer.setAttribute("data-phx-teleported", (viewEl && viewEl.id) || "1");
    dlg.appendChild(layer);
    return layer;
  }

  function clearLayer(layer) {
    if (layer.firstChild) layer.textContent = "";
    drawn.delete(layer);
  }

  function makeHint(s, node) {
    var hint = document.createElement("button");
    hint.type = "button";
    hint.appendChild(document.createTextNode(""));
    hint.addEventListener("click", function () {
      var target = targets.get(hint);
      if (target) target.scrollIntoView({block: "center"});
    });
    updateHint(hint, s, node);
    return hint;
  }

  function updateHint(hint, s, node) {
    hint.className = "presence-hint " + s.kind;
    if (hint.firstChild && hint.firstChild.nodeType === 3) {
      hint.firstChild.nodeValue = s.kind === "above" ? "\u2191 " : "\u2193 ";
    }
    var prev = hint.querySelector(".p-avatars");
    if (prev) hint.replaceChild(node, prev);
    else hint.appendChild(node);
    targets.set(hint, s.el);
    hintMeta.set(hint, {kind: s.kind, box: s.box});
    hint.style.transform = s.kind === "below" ? "translate(-50%, -100%)" : "";
  }

  function renderLayer(layer, spots, pane) {
    if (!spots.length) {
      clearLayer(layer);
      return;
    }
    var o = layer.getBoundingClientRect();
    var parts = spots.map(function (s) {
      var r = s.el.getBoundingClientRect();
      var b = s.box ? s.box.getBoundingClientRect() : r;
      var actions = s.el.querySelector && s.el.querySelector("[data-desk-field-actions]");
      if (actions && outermostClosed(actions, pane)) actions = null;
      var x = s.kind === "field" ? (actions ? actions.getBoundingClientRect().left - 4 : r.right) : (b.left + b.right) / 2;
      var y = s.kind === "field" ? r.top : s.kind === "above" ? b.top + 8 : b.bottom - 8;
      return {s: s, left: Math.round(x - o.left), top: Math.round(y - o.top)};
    });
    var sig = JSON.stringify(parts.map(function (q) {
      return [q.s.kind, q.left, q.top, q.s.people.map(function (p) { return [p.k, p.n, p.c, p.i]; })];
    }));
    if (sig === drawn.get(layer) && layer.childNodes.length === parts.length) {
      parts.forEach(function (q, i) {
        if (q.s.kind !== "field") targets.set(layer.childNodes[i], q.s.el);
      });
      return;
    }
    drawn.set(layer, sig);
    var existingHints = [];
    for (var c = 0; c < layer.children.length; c++) {
      if (hintMeta.has(layer.children[c])) existingHints.push(layer.children[c]);
    }
    var reused = new Set();
    var nodes = parts.map(function (q) {
      var s = q.s;
      var avatars = stack(s.people);
      var node;
      if (s.kind !== "field") {
        var found = null;
        for (var h = 0; h < existingHints.length; h++) {
          var cand = existingHints[h];
          var meta = hintMeta.get(cand);
          if (!reused.has(cand) && meta && meta.kind === s.kind && meta.box === s.box) {
            found = cand;
            break;
          }
        }
        if (found) {
          reused.add(found);
          updateHint(found, s, avatars);
          node = found;
        } else {
          node = makeHint(s, avatars);
        }
      } else {
        avatars.style.transform = "translateX(-100%)";
        node = avatars;
      }
      node.style.left = q.left + "px";
      node.style.top = q.top + "px";
      return node;
    });
    for (var r = layer.childNodes.length - 1; r >= 0; r--) {
      if (!reused.has(layer.childNodes[r])) layer.removeChild(layer.childNodes[r]);
    }
    var active = document.activeElement;
    var anchorIdx = active && reused.has(active) ? nodes.indexOf(active) : -1;
    if (anchorIdx >= 0) {
      // Keep the focused hint button stationary in the DOM so collaborator
      // redraws never drop keyboard focus or emit spurious blur/focusout.
      for (var before = 0; before < anchorIdx; before++) layer.insertBefore(nodes[before], active);
      for (var after = anchorIdx + 1; after < nodes.length; after++) layer.appendChild(nodes[after]);
    } else {
      for (var n = 0; n < nodes.length; n++) layer.appendChild(nodes[n]);
    }
  }

  function draw() {
    var pane = editing();
    var paneLayer = pane && pane.querySelector("[data-desk-presence-layer]");
    if (!paneLayer) return;
    var staleDialogs = document.querySelectorAll("[data-desk-presence-dialog-layer]");
    // Nobody else in a field: no layout read (a redraw follows every patch and scroll).
    var list = others(pane);
    if (!list.length) {
      clearLayer(paneLayer);
      for (var k = 0; k < staleDialogs.length; k++) {
        drawn.delete(staleDialogs[k]);
        if (staleDialogs[k].parentNode) staleDialogs[k].parentNode.removeChild(staleDialogs[k]);
      }
      return;
    }
    var byLayer = new Map();
    byLayer.set(paneLayer, []);
    list.forEach(function (p) {
      var el = p && typeof p.f === "string" ? placeOf(pane, p.f) : null;
      if (!el) return;
      var dlg = openDialogOf(el, pane);
      var host = dlg || pane;
      var layer = dlg ? dialogLayer(dlg) : paneLayer;
      var spots = byLayer.get(layer);
      if (!spots) {
        spots = [];
        byLayer.set(layer, spots);
      }
      var box = scrollerOf(el, host);
      var r = el.getBoundingClientRect();
      var b = box && box.getBoundingClientRect();
      var kind = b && r.bottom < b.top ? "above" : b && r.top > b.bottom ? "below" : "field";
      var spot = spots.filter(function (s) {
        return s.kind === kind && (kind === "field" ? s.el === el : s.box === box);
      })[0];
      if (spot) spot.people.push(p);
      else spots.push({kind: kind, el: el, box: box, people: [p]});
    });
    byLayer.forEach(function (spots, layer) {
      renderLayer(layer, spots, pane);
    });
    for (var d = 0; d < staleDialogs.length; d++) {
      if (!byLayer.has(staleDialogs[d])) {
        drawn.delete(staleDialogs[d]);
        if (staleDialogs[d].parentNode) staleDialogs[d].parentNode.removeChild(staleDialogs[d]);
      }
    }
  }

  var drawing = false;
  function redraw() {
    if (drawing) return;
    drawing = true;
    var go = function () {
      drawing = false;
      draw();
    };
    if (window.requestAnimationFrame) window.requestAnimationFrame(go);
    else setTimeout(go, 16);
  }

  document.addEventListener("scroll", redraw, true);
  document.addEventListener("toggle", redraw, true);
  document.addEventListener("close", redraw, true);
  document.addEventListener("click", redraw, true);
  document.addEventListener("change", redraw, true);
  window.addEventListener("resize", redraw);

  aim();
  draw();
  window.BarkparkDeskPresence = {toPath: toPath, current: current, placeOf: placeOf, draw: draw};
})();
