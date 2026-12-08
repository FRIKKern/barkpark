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

  var offered = function (select, value) {
    return select && !select.disabled && Array.prototype.some.call(select.options, function (option) {
      return option.value === value && !option.matches(":disabled");
    });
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
    var push = root && pusher(root);
    if (!push) return;
    var dataset = root.querySelector("[data-vision-dataset]");
    var perspective = root.querySelector("[data-vision-perspective]");
    var query = root.querySelector("#dk-vision-query");
    // The controls can differ from the server's choices while LiveView leaves this form alone.
    // Check both before dispatching any edits.
    if (!offered(dataset, q.dataset)) return push("vision-saved-load-unavailable", { reason: "dataset" });
    if (!offered(perspective, q.perspective)) return push("vision-saved-load-unavailable", { reason: "perspective" });
    if (!query || typeof q.query !== "string") return;
    if (window.BarkparkDeskVision) window.BarkparkDeskVision.init(root);
    dataset.value = q.dataset;
    perspective.value = q.perspective;
    query.value = q.query;
    // Notify Vision after all values are in place so its handlers remember them together.
    dataset.dispatchEvent(new Event("change", { bubbles: true }));
    perspective.dispatchEvent(new Event("change", { bubbles: true }));
    query.dispatchEvent(new Event("input", { bubbles: true }));
    clearTimeout(timer);
    send("vision-saved-loaded", { key: q.key });
  });

  window.BarkparkDeskVisionSaved = { current: current, send: send };
})();
