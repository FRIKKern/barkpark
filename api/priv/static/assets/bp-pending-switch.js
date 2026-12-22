// Keep pending Studio switch clicks through LiveView form patches.
(function () {
  "use strict";

  // Remember each click even if it returns the switch to the drawn value.
  // An earlier autosave or a peer can redraw the form before this click posts.
  var pendingSwitches = new WeakMap();
  var trackedViews = new WeakSet();

  function drawSwitch(el, checked) {
    el.toggleAttribute("checked", checked);
    el.checked = checked;
  }

  function settleSwitch(el, intent) {
    if (pendingSwitches.get(el) !== intent) return;
    pendingSwitches.delete(el);
    drawSwitch(el, el.dataset.switchValue === "true");
  }

  function trackSwitchPushes(view) {
    if (trackedViews.has(view)) return;
    trackedViews.add(view);

    var pushWithReply = view.pushWithReply.bind(view);
    view.pushWithReply = function (putRef, type, payload) {
      if (!putRef || type !== "event" || payload.type !== "form") {
        return pushWithReply(putRef, type, payload);
      }

      var el, ref, intent;
      // LiveView locks the input that posted the change first. Use its ref
      // for both form-level autosave and an input's own change event.
      var push = pushWithReply(function (opts) {
        var refs = putRef(opts);
        ref = refs[0];
        el = refs[1][0];
        var pending = pendingSwitches.get(el);
        if (pending?.ref === null && payload.meta?._target === el.name) {
          intent = pending;
          intent.ref = String(ref);
        }
        return refs;
      }, type, payload);

      if (!intent) return push;
      return push.then(function (result) {
        settleSwitch(el, intent);
        return result;
      }, function (error) {
        // LiveView releases refs on acknowledgment. Release this failed
        // change's refs too so its lock cannot hide the next server draw.
        view.undoRefs(ref, payload.event);
        settleSwitch(el, intent);
        throw error;
      });
    };
  }

  window.BarkparkTrackSwitchDebounce = function (liveSocket) {
    var debounce = liveSocket.debounce.bind(liveSocket);
    liveSocket.debounce = function (el, event, type, callback) {
      var doc = el.dataset?.switchDoc;
      if (!doc || el.form?.id !== "editor-form" || (type !== "input" && type !== "change")) {
        return debounce(el, event, type, callback);
      }
      var intent = { doc: doc, rowIdentity: el.dataset.switchRow, checked: el.checked, ref: null };
      pendingSwitches.set(el, intent);
      liveSocket.withinOwners(el, trackSwitchPushes);
      // LiveView flushes this same callback on blur or when its timer expires.
      // A disconnected flush ends before LiveView assigns a lock.
      return debounce(el, event, type, function () {
        // A patch can abandon the click before LiveView flushes it.
        if (pendingSwitches.get(el) !== intent) return;
        callback();
        if (intent.ref !== null) return;
        // Clicked while the line is down: bp-rejoin-words.js keeps it until the
        // line is back.
        if (window.BarkparkRejoinWords?.holds(el)) pendingSwitches.delete(el);
        else settleSwitch(el, intent);
      });
    };
  };

  window.BarkparkKeepPendingSwitch = function (fromEl, toEl) {
    var intent = pendingSwitches.get(fromEl);
    if (!intent) return;
    // Rejoin can drop the lock while a reply is still pending.
    var lockEnded = intent.ref !== null && fromEl.getAttribute("data-phx-ref-lock") !== intent.ref;
    if (
      intent.doc !== toEl.dataset?.switchDoc ||
      intent.rowIdentity === "" || // Keyless rows and duplicate keys have no stable identity.
      intent.rowIdentity !== toEl.dataset?.switchRow ||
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
