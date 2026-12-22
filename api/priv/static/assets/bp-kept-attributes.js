// bp-kept-attributes: what the browser holds on an element is kept through
// every patch, also when the element was drawn while the page waited for an
// answer (task-cfb82fb7d9cc774a).
//
// `phx-mounted={JS.ignore_attributes("open")}` tells LiveView to leave a
// dialog's `open` alone. LiveView notes that on the element when it is drawn.
// But an event a hook sends (`pushEvent`: a row the mouse passes in the
// desk's list) locks its element until the answer is here, and a patch that
// lands meanwhile is drawn in a detached copy first. There LiveView finds no
// view for the element, runs nothing, and still marks it as mounted, so the
// note is never made. The next patch then took `open` off the row dialog the
// editor was in: the dialog was gone, and the page stayed held by it, with
// nothing on it that could be pressed.
//
// So the note is made here, once for each such element, after the patch that
// brought it into the page (`bp:patch-end`, root.html.heex) and before the
// next one. Made twice it is the same note. Only a `phx-mounted` that does
// nothing else is run: a focus or a transition is not to be repeated.
(function () {
  "use strict";
  if (window.BarkparkKeptAttributes) return;

  var noted = new WeakSet();

  function onlyKeeps(js) {
    try {
      var ops = JSON.parse(js);
      return ops.length > 0 && ops.every(function (op) { return op[0] === "ignore_attrs"; });
    } catch (_e) {
      return false;
    }
  }

  function note(liveSocket) {
    if (!liveSocket) return;
    document.querySelectorAll('[phx-mounted*="ignore_attrs"]').forEach(function (el) {
      if (noted.has(el)) return;
      noted.add(el);
      var js = el.getAttribute("phx-mounted");
      if (onlyKeeps(js)) liveSocket.execJS(el, js);
    });
  }

  window.addEventListener("bp:patch-end", function (e) { note(e.detail && e.detail.liveSocket); });
  window.BarkparkKeptAttributes = { note: note };
})();
