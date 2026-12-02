// The desk Vision's saved queries (Desk.VisionSaved), the page side: the
// panel is the LiveView's, the query being edited is the page's
// (bp-desk-vision.js, under phx-update="ignore"). This sends the query, its
// perspective and dataset to the server as they change (for the "Edited"
// dot), and with Save query and Update; a Load comes back as
// `desk-vision-load` and is put into the form, as typed, so the Vision
// script keeps it as it keeps a typed query. Delegated from the document,
// so a page drawn after this loaded works the same.
(function () {
  if (window.BarkparkDeskVisionSaved) return;

  var WAIT_MS = 200;

  var vision = function () {
    return document.querySelector("[data-desk-vision]");
  };

  // The desk hook's push (bp-desk.js sets it on the hook's element).
  var pusher = function (from) {
    for (var n = from; n; n = n.parentElement) if (typeof n.bpPush === "function") return n.bpPush;
    return null;
  };

  var current = function (root) {
    var get = function (sel) {
      var el = root.querySelector(sel);
      return el ? el.value : "";
    };
    return { query: get("#dk-vision-query"), perspective: get("[data-vision-perspective]"), dataset: get("[data-vision-dataset]") };
  };

  var send = function (event, extra) {
    var root = vision();
    var push = root && pusher(root);
    if (push) push(event, Object.assign(current(root), extra || {}));
  };

  var timer = null;
  var soon = function () {
    clearTimeout(timer);
    timer = setTimeout(function () { send("vision-saved-current"); }, WAIT_MS);
  };

  // Put a value in as typed, so bp-desk-vision.js keeps it (its input and change handlers).
  var put = function (el, value, kind) {
    if (!el || typeof value !== "string") return;
    if (el.tagName === "SELECT" && !Array.prototype.some.call(el.options, function (o) { return o.value === value && !o.disabled; })) return;
    el.value = value;
    el.dispatchEvent(new Event(kind, { bubbles: true }));
  };

  document.addEventListener("click", function (e) {
    var hit = e.target.closest ? e.target.closest("[data-vision-saved-save], [data-vision-saved-update]") : null;
    if (!hit || hit.disabled) return;
    clearTimeout(timer);
    if (hit.hasAttribute("data-vision-saved-save")) send("vision-saved-save");
    else send("vision-saved-update", { key: hit.getAttribute("data-vision-saved-update") });
  });

  var changed = function (e) {
    var root = vision();
    if (root && root.contains(e.target)) soon();
  };
  document.addEventListener("input", changed);
  document.addEventListener("change", changed);

  window.addEventListener("phx:desk-vision-load", function (e) {
    var root = vision();
    var q = (e && e.detail) || {};
    if (!root) return;
    put(root.querySelector("[data-vision-dataset]"), q.dataset, "change");
    put(root.querySelector("[data-vision-perspective]"), q.perspective, "change");
    put(root.querySelector("#dk-vision-query"), q.query, "input");
  });

  window.BarkparkDeskVisionSaved = { current: current, send: send };
})();
