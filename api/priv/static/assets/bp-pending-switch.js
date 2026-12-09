// Keep pending Studio switch clicks through LiveView form patches.
(function () {
  "use strict";

  // Remember each click even if it returns the switch to the drawn value.
  // An earlier autosave or a peer can redraw the form before this click posts.
  var pendingSwitches = new WeakMap();

  function drawSwitch(el, checked) {
    el.toggleAttribute("checked", checked);
    el.checked = checked;
  }

  function settleSwitch(el, intent) {
    if (pendingSwitches.get(el) !== intent) return;
    pendingSwitches.delete(el);
    drawSwitch(el, el.dataset.switchValue === "true");
  }

  window.BarkparkTrackSwitchDebounce = function (liveSocket) {
    var debounce = liveSocket.debounce.bind(liveSocket);
    liveSocket.debounce = function (el, event, type, callback) {
      var doc = el.dataset?.switchDoc;
      if (!doc || el.form?.id !== "editor-form" || (type !== "input" && type !== "change")) {
        return debounce(el, event, type, callback);
      }
      var intent = { doc: doc, checked: el.checked, ref: null };
      pendingSwitches.set(el, intent);
      // LiveView flushes this same callback on blur or when its timer expires.
      // A disconnected flush ends before phx:push assigns a lock.
      return debounce(el, event, type, function () {
        callback();
        if (intent.ref === null) settleSwitch(el, intent);
      });
    };
  };

  window.addEventListener("phx:push:autosave", function (e) {
    var el = e.target;
    var intent = pendingSwitches.get(el);
    if (!intent) return;
    // LiveView emits this on the input that triggered the post. On unlock,
    // show the server value after the reply's patch has had a chance to run.
    intent.ref = String(e.detail.ref);
    e.detail.lockComplete.then(function () {
      settleSwitch(el, intent);
    });
  });

  window.BarkparkKeepPendingSwitch = function (fromEl, toEl) {
    var intent = pendingSwitches.get(fromEl);
    if (!intent) return;
    // Rejoin can drop the lock without resolving lockComplete.
    var lockEnded = intent.ref !== null && fromEl.getAttribute("data-phx-ref-lock") !== intent.ref;
    if (
      intent.doc !== toEl.dataset?.switchDoc ||
      fromEl.matches(":disabled") ||
      toEl.matches(":disabled") ||
      lockEnded
    ) {
      pendingSwitches.delete(fromEl);
      return;
    }
    drawSwitch(toEl, intent.checked);
  };
})();
