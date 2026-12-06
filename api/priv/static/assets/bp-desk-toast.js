// The desk's toasts (Desk.Toasts), after the TanStack Studio's Toasts.tsx
// (barkpark-studio app/src/components/Toasts.tsx), as Sanity Studio's:
//
//   - A stack at the bottom right (#dk-toasts), shown as a manual popover so
//     a toast sits over an open dialog. Each toast is its own live region,
//     role=status, or role=alert when critical; no live container wraps them
//     (one made some readers say a toast twice).
//   - A bold title, an optional description, an optional "Details" (the
//     server's reason, collapsed), and Close. A title with "%{title}" gets the
//     toast's name there, in bold ("<b>Post</b> was published").
//   - Gone after 5 s, or the time asked (a bulk summary 8 s), with the timed
//     bar along the bottom (--toast-ms). The same key replaces the toast on
//     screen; a plain-text toast keys itself by its words.
//   - A sticky toast stays until it is taken down (sticky(key, null)).
//
// Fed three ways: the `desk:toast` event, every flash drawn in the carrier
// (#dk-flash: info as a toast, error as a critical one, then the flash is
// cleared), and window.BarkparkDeskToast for the desk's other scripts.
//
// Loaded by bp-desk.js from the address the page gives (`data-desk-toast`).
(function () {
  "use strict";
  if (window.BarkparkDeskToast) return;

  var doc = window.document;
  var next = 1;
  var timers = {};
  var stuck = {};

  function host() {
    return doc.getElementById("dk-toasts");
  }

  function sync(stack) {
    if (!stack || !stack.showPopover) return;
    var open = stack.matches(":popover-open");
    if (stack.children.length && !open) stack.showPopover();
    else if (!stack.children.length && open) stack.hidePopover();
  }

  function drop(id) {
    window.clearTimeout(timers[id]);
    delete timers[id];
    var stack = host();
    var el = stack && stack.querySelector('[data-toast-id="' + id + '"]');
    if (el) el.remove();
    sync(stack);
  }

  // The title: plain words in bold, or words around a bold name.
  function title(t) {
    if (!t.name || String(t.title).indexOf("%{title}") < 0) {
      var strong = doc.createElement("strong");
      strong.textContent = t.title;
      return strong;
    }
    var span = doc.createElement("span");
    span.className = "toast-title";
    var parts = String(t.title).split("%{title}");
    parts.forEach(function (part, i) {
      if (i > 0) {
        var name = doc.createElement("strong");
        name.textContent = t.name;
        span.appendChild(name);
      }
      if (part) span.appendChild(doc.createTextNode(part));
    });
    return span;
  }

  function build(stack, t, id, ms) {
    var el = doc.createElement("div");
    el.className = "toast";
    el.setAttribute("data-toast-id", String(id));
    el.setAttribute("data-tone", t.tone);
    el.setAttribute("role", t.tone === "critical" ? "alert" : "status");
    if (t.key) el.setAttribute("data-toast-key", t.key);
    if (ms) {
      el.setAttribute("data-timed", "");
      el.style.setProperty("--toast-ms", ms + "ms");
    }
    el.appendChild(title(t));
    if (t.description) {
      var description = doc.createElement("span");
      description.className = "toast-description";
      description.textContent = t.description;
      el.appendChild(description);
    }
    if (t.details) {
      var details = doc.createElement("details");
      details.className = "toast-details";
      var summary = doc.createElement("summary");
      summary.textContent = stack.getAttribute("data-details") || "Details";
      details.appendChild(summary);
      details.appendChild(doc.createTextNode(t.details));
      el.appendChild(details);
    }
    var close = doc.getElementById("dk-toast-close");
    var button = close && close.content.firstElementChild
      ? close.content.firstElementChild.cloneNode(true)
      : doc.createElement("button");
    if (!button.getAttribute("aria-label")) {
      button.type = "button";
      button.className = "toast-close";
      button.setAttribute("aria-label", stack.getAttribute("data-close") || "Close");
      button.textContent = "×";
    }
    button.addEventListener("click", function () {
      drop(id);
    });
    el.appendChild(button);
    return el;
  }

  function normal(t) {
    var out = {};
    for (var k in t) if (Object.prototype.hasOwnProperty.call(t, k)) out[k] = t[k];
    out.tone = out.tone || "default";
    out.title = out.title == null ? "" : String(out.title);
    return out;
  }

  // Shows a toast; up `ms` (5 s by default). The same key replaces the one on screen.
  function toast(t, ms) {
    var stack = host();
    if (!stack || !t || !t.title) return null;
    t = normal(t);
    ms = ms || t.ms || 5000;
    if (!t.key && !t.name)
      t.key = ["text", t.tone, t.title, t.description || "", t.details || ""].join(":");
    if (t.key) {
      var same = stack.querySelectorAll("[data-toast-key]");
      for (var i = 0; i < same.length; i++)
        if (same[i].getAttribute("data-toast-key") === t.key) drop(same[i].getAttribute("data-toast-id"));
    }
    var id = next++;
    stack.appendChild(build(stack, t, id, ms));
    timers[id] = window.setTimeout(function () {
      drop(id);
    }, ms);
    sync(stack);
    return id;
  }

  // A toast that stays until taken down with `null` ("Trying to connect…").
  function sticky(key, t) {
    var stack = host();
    if (stuck[key]) drop(stuck[key]);
    delete stuck[key];
    if (!stack || !t || !t.title) return null;
    var id = next++;
    stuck[key] = id;
    stack.appendChild(build(stack, normal(t), id, 0));
    sync(stack);
    return id;
  }

  window.addEventListener("phx:desk:toast", function (e) {
    var d = (e && e.detail) || {};
    if (d.sticky) sticky(d.sticky, d.title ? d : null);
    else toast(d, d.ms);
  });

  // The flash carrier: each flash once, as a toast, then cleared on the server.
  var seen = { info: "", error: "" };
  function readFlash() {
    var carrier = doc.getElementById("dk-flash");
    if (!carrier) return;
    ["info", "error"].forEach(function (kind) {
      var p = carrier.querySelector('[data-kind="' + kind + '"]');
      var words = p ? p.textContent.trim() : "";
      if (words === seen[kind]) return;
      seen[kind] = words;
      if (!words) return;
      toast({ tone: kind === "error" ? "critical" : "default", title: words });
      var panes = doc.getElementById("desk-panes");
      if (panes && panes.bpPush) panes.bpPush("lv:clear-flash", { key: kind });
    });
  }
  new window.MutationObserver(readFlash).observe(doc.body, { childList: true, subtree: true, characterData: true });
  readFlash();

  window.BarkparkDeskToast = { toast: toast, sticky: sticky, drop: drop };
})();
