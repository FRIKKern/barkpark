// A long desk list's window in the browser (`Desk.RowWindow`), after the
// TanStack Studio's RowWindow (barkpark-studio app/src/components/Structure.tsx).
// A list longer than 150 rows draws only the rows near the view, between two
// spacers (`data-rw-before`, `data-rw-after`) that keep the scroll height.
// The server draws the window; this script is the part only a browser can do:
//
//   - it measures a row's pitch (its height with its gap) from the rows drawn;
//   - on a scroll, a resize or a patch, it works out which rows are in view,
//     and once the view comes within 15 rows of an edge of the window (half
//     the 30 drawn past each edge) it tells the pane (`rows-window`, with
//     the first and last row in view, 0-based, and the pitch);
//   - one push at a time per list: the next waits for the answer.
//
// Loaded by bp-desk.js from the address the page gives (`data-desk-row-window`).
(function () {
  "use strict";
  if (window.BarkparkDeskRowWindow) return;

  var doc = window.document;
  var OVERSCAN = 30;
  var NEAR = OVERSCAN / 2;
  var LIST = "[data-row-window]";
  var frame = 0;

  // The desk's push (bp-desk.js `bpPush`), from the list's own root.
  function pusher(el) {
    for (var n = el; n; n = n.parentElement) if (typeof n.bpPush === "function") return n.bpPush;
    return null;
  }

  // Which rows (0-based, first..last) of a list of n are in view, with the
  // rows drawn (start..end-1) and the pitch measured; null when it cannot tell.
  function inView(rows) {
    var before = rows.querySelector(":scope > [data-rw-before]");
    var after = rows.querySelector(":scope > [data-rw-after]");
    var pane = rows.closest(".list-rows");
    if (!before || !after || !pane || !pane.clientHeight) return null;
    var n = Number(rows.getAttribute("data-row-window"));
    var start = Number(rows.getAttribute("data-rw-first"));
    var end = Number(rows.getAttribute("data-rw-stop"));
    var top = before.getBoundingClientRect().bottom;
    var drawn = end - start;
    var pitch = drawn > 0 ? Math.max(20, (after.getBoundingClientRect().top - top) / drawn) : 49;
    var view = pane.getBoundingClientRect().top;
    var first = start + Math.floor((view - top) / pitch);
    var last = start + Math.ceil((view + pane.clientHeight - top) / pitch) - 1;
    first = Math.min(Math.max(first, 0), n - 1);
    last = Math.min(Math.max(last, first), n - 1);
    return { n: n, start: start, end: end, first: first, last: last, pitch: Math.round(pitch * 100) / 100 };
  }

  // Whether the window should move: the view near an edge with rows past it,
  // or outside the window altogether.
  function near(at) {
    return (
      (at.first - at.start < NEAR && at.start > 0) ||
      (at.end - 1 - at.last < NEAR && at.end < at.n) ||
      at.first >= at.end ||
      at.last < at.start
    );
  }

  function place(rows) {
    if (rows.__rwOut) return;
    var at = inView(rows);
    var push = pusher(rows);
    if (!at || !push || !near(at)) return;
    // The same rows asked for twice: the answer drew what it could.
    var ask = at.first + ":" + at.last;
    if (rows.__rwAsked === ask && rows.__rwFrom === at.start + ":" + at.end) return;
    rows.__rwAsked = ask;
    rows.__rwFrom = at.start + ":" + at.end;
    var token = (rows.__rwToken || 0) + 1;
    rows.__rwToken = token;
    rows.__rwOut = true;
    var done = function () {
      if (!rows.__rwOut || rows.__rwToken !== token) return;
      rows.__rwOut = false;
      schedule();
    };
    // An answer that never comes (a lost socket) does not stop the list.
    window.setTimeout(done, 3000);
    push("rows-window", { first: at.first, last: at.last, pitch: at.pitch }, done, rows);
  }

  function placeAll() {
    frame = 0;
    var lists = doc.querySelectorAll(LIST);
    for (var i = 0; i < lists.length; i++) place(lists[i]);
  }

  function schedule() {
    if (!frame) frame = window.requestAnimationFrame(placeAll);
  }

  // A list's scroll does not bubble: heard on the way down.
  doc.addEventListener(
    "scroll",
    function (e) {
      var el = e.target;
      if (el && el.querySelector && el.matches && el.matches(".list-rows") && el.querySelector(LIST)) schedule();
    },
    { capture: true, passive: true }
  );
  window.addEventListener("resize", schedule);
  doc.addEventListener("phx:update", schedule);

  window.BarkparkDeskRowWindow = { inView: inView, near: near, place: place };
  schedule();
})();
