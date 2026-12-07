// A long desk list's window in the browser (`Desk.RowWindow`), after the
// TanStack Studio's RowWindow (barkpark-studio app/src/components/Structure.tsx).
// A list longer than 150 rows draws only the rows near the view, between two
// spacers (`data-rw-before`, `data-rw-after`) that keep the scroll height.
// The server draws the window; this script is the part only a browser can do:
//
//   - it measures a row's pitch (its height with its gap) from the rows drawn;
//   - on a scroll, a resize or a patch, it works out which rows are in view,
//     and once the view comes within 30 rows of an edge of the window (half
//     the 60 drawn past each edge) it tells the pane (`rows-window`, with
//     the first and last row in view, 0-based, and the pitch);
//   - each frame of a scroll may push: the answers come in order, and a fast
//     scroll draws the rows it passes (a push held back until the last one is
//     answered skipped them, and a spec scrolling to a row never saw it drawn);
//   - the list scroller does not anchor its scroll (`overflow-anchor: none`,
//     `Desk.Style`): a view in a spacer would be anchored on it, and the
//     window moving would scroll the list;
//   - the focus stays on its row. A window that drops rows above the rows it
//     keeps has LiveView's morphdom move each kept row, and a moved row loses
//     the focus to the page; once the patch is in (`phx:update`, in the same
//     task, so no key is lost) it goes back to that row, without a scroll;
//   - Home and End go to the list's own first and last row, drawn or not,
//     and an arrow past the rows drawn is owed, not lost (`key`, from
//     bp-desk.js's row keys): the row is asked for and takes the focus once
//     an answer has drawn it.
//
// Loaded by bp-desk.js from the address the page gives (`data-desk-row-window`).
(function () {
  "use strict";
  if (window.BarkparkDeskRowWindow) return;

  var doc = window.document;
  var OVERSCAN = 60;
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
    // A window from the first row has no spacer before it: its rows start at
    // the first row's top.
    var before = rows.querySelector(":scope > [data-rw-before]") || rows.querySelector(':scope > [role="listitem"]');
    var after = rows.querySelector(":scope > [data-rw-after]");
    var pane = rows.closest(".list-rows");
    if (!before || !after || !pane || !pane.clientHeight) return null;
    var n = Number(rows.getAttribute("data-row-window"));
    var start = Number(rows.getAttribute("data-rw-first"));
    var end = Number(rows.getAttribute("data-rw-stop"));
    var box = before.getBoundingClientRect();
    var top = before.hasAttribute("data-rw-before") ? box.bottom : box.top;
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
    var at = inView(rows);
    var push = pusher(rows);
    if (!at || !push || !near(at)) return;
    // The same rows asked for twice: the answer drew what it could.
    var ask = at.first + ":" + at.last;
    if (rows.__rwAsked === ask && rows.__rwFrom === at.start + ":" + at.end) return;
    rows.__rwAsked = ask;
    rows.__rwFrom = at.start + ":" + at.end;
    // Once answered, the view is looked at again: it may have moved on.
    push("rows-window", { first: at.first, last: at.last, pitch: at.pitch }, schedule, rows);
  }

  // The list's row `at` (0-based), drawn or not: asked for alone, it takes
  // the focus once an answer has drawn it. Not if the focus went elsewhere
  // meanwhile (a click away, the editor): only from the page or the list.
  var going = null;
  function go(rows, at) {
    var push = pusher(rows);
    if (!push) return;
    going = { rows: rows, at: at };
    push("rows-window", { first: at, last: at }, land, rows);
  }
  function land() {
    var g = going;
    var to = g && g.rows.querySelector(':scope > [aria-posinset="' + (g.at + 1) + '"] a[data-desk-row]');
    if (!to) return schedule();
    going = null;
    var active = doc.activeElement;
    if (active && active !== doc.body && !g.rows.contains(active)) return;
    to.focus({ preventScroll: true });
    if (to.scrollIntoView) to.scrollIntoView({ block: "nearest" });
  }

  // A row key from bp-desk.js (`step` 1 or -1 for the arrows, +-Infinity for
  // End and Home) on `row`; `stuck` when no drawn row is that way. True when
  // this takes the key; false leaves it to the walk's own step.
  //   - Home and End: the list's own first and last row, not the window's,
  //     as TanStack's `GO_END`.
  //   - An arrow past the rows drawn: the step is owed, as TanStack's
  //     `data-pending`, and taken once the row is drawn. More presses before
  //     that add up, to at most 50, as bp-desk.js's own owed steps ("a held
  //     key owes at most 50 steps, however long it is held"). They count from
  //     the row the walk was on by its place, not its element: a window's
  //     move re-inserts the elements.
  var OWED_MAX = 50;
  function key(row, step, stuck) {
    var rows = row.closest(LIST);
    var item = row.closest('[role="listitem"]');
    if (!rows || !item || !pusher(rows)) return false;
    var n = Number(rows.getAttribute("data-row-window"));
    var at = Number(item.getAttribute("aria-posinset")) - 1;
    if (Math.abs(step) === Infinity) {
      var end = step > 0 ? n - 1 : 0;
      if (rows.querySelector(':scope > [aria-posinset="' + (end + 1) + '"]')) return false;
      go(rows, end);
      return true;
    }
    if (!stuck) return false;
    var o = going && going.rows === rows && going.from === at && going.step === step ? going : null;
    var steps = o ? Math.min(OWED_MAX, o.steps + 1) : 1;
    var to = Math.min(n - 1, Math.max(0, at + step * steps));
    if (to === at) return false;
    if (o && to === o.at) return true; // the list's end: owed, nothing new to ask
    go(rows, to);
    going.from = at;
    going.step = step;
    going.steps = steps;
    return true;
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

  // The row (and which of its controls: its link or its tick) that has the
  // focus in a windowed list. Kept while the focus is in one; a focus that
  // goes anywhere else, or a press outside the row (a click away), forgets
  // it. Losing the focus is not enough: Chrome says a moved row lost it once
  // the row is back in the page, which a click away looks like too.
  var held = null;
  function heldOf(el) {
    var item = el && el.closest ? el.closest('[role="listitem"][id]') : null;
    if (!item || !item.parentElement || !item.parentElement.matches(LIST)) return null;
    if (el.matches("a[data-desk-row]")) return { id: item.id, part: "a[data-desk-row]" };
    if (el.matches(".bulk-check input")) return { id: item.id, part: ".bulk-check input" };
    return null;
  }
  doc.addEventListener("focusin", function (e) {
    held = heldOf(e.target);
  }, true);
  doc.addEventListener("pointerdown", function (e) {
    var item = held && doc.getElementById(held.id);
    if (!item || !item.contains(e.target)) held = null;
    going = null;
  }, true);
  doc.addEventListener("phx:update", function () {
    var active = doc.activeElement;
    if (!held || (active && active !== doc.body)) return;
    var item = doc.getElementById(held.id);
    var to = item && item.querySelector(held.part);
    if (to) to.focus({ preventScroll: true });
  });

  window.BarkparkDeskRowWindow = { inView: inView, near: near, place: place, key: key };
  schedule();
})();
