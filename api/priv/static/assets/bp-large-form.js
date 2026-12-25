// bp-large-form — a Studio editor form with thousands of fields still saves.
//
// LiveView decodes a form's change with Plug's default limit of 10,000 params,
// and has no setting for it. Past the limit the page's process stops, the page
// joins again as it was stored, and what was typed is gone with no message. An
// untouched text field posts two params (its own and LiveView's `_unused_`),
// so that is about 5,000 fields.
//
// Such a form is sent with its fields as one value, `_bp_left`, which the
// server decodes with a far higher limit (`LeftPost`). It goes in `meta`, which
// LiveView sends as JSON: the message grows by a few bytes, not by a second
// round of URL-encoding. Every smaller form is sent as before.
//
// A form too large for the socket, which takes messages of 10 MB and closes on
// a larger one, is not sent. The page says so, and the form is held: locked as
// LiveView locks one that waits for its answer, so what the server draws goes
// into a copy behind it. LiveView would open the lock at the answer to any later
// event, and at a rejoin, and draw the stored values over the words.
//
// A held form stays held until the page is loaded again or another document is
// opened, also when it is made shorter. It does not show what others save
// meanwhile, and a post of the whole form is saved as a change of one field, the
// last one typed in: every other field, words typed earlier or an old value,
// would be stored over a colleague's with no question. The message then asks for
// the page to be loaded again; the words can be read and copied first.
//
// Meanwhile a press goes one of three ways (`verdict`):
//   - it goes on, when it neither changes the document nor takes the form away;
//   - it asks first, when it leaves the document;
//   - else it is stopped, and the message says so. Publish would publish without
//     the words. What a list's Remove did would not show, so a second press would
//     take one row more. A tab that hides the form would take the words with it.
//     The Copy buttons would copy what the server has, not what is on the page.
// An event not named here is stopped: a new one is safe before it is listed.

(function () {
  "use strict";

  var LIVE_VIEW_PARAMS = 10000;
  // The socket's `max_frame_size`, less room for the message's topic and refs.
  var MAX_MESSAGE = 10000000 - 500;

  var tracked = new WeakSet();
  var notice = null;
  // {form, view, fits, stopped}: `fits`: it has been made short enough to send.
  // `stopped`: a press was stopped since the last key.
  var held = null;
  // When the author last said yes to leaving; the leaving itself does not ask.
  var leftAt = 0;

  // Neither changes the document nor takes the form away. A comment is a document
  // of its own, a rich text editor's own saves (`field-block-ops`) carry its words
  // and leave its text as it is, and what is typed in an object's dialog changes
  // only the dialog, which is not held, until its Save.
  var GOES_ON = new RegExp(
    "^(?:" +
      [
        "desk-comments?-.+", "field-block-ops", "object-dialog-(?:change|array-op|close)",
        "desk-(?:presence-field|focus|inspect|search|search-clear|search-more|list-more|tasks-toggle)",
        "desk-(?:edit-retry|discard-seen|scope-load|schedule-close|leave-stay)",
        "search", "secondary-search", "open-secondary-picker", "select-sort",
        "toggle-category", "toggle-create", "scope-menu-.+", "warm", "width-bucket",
        "lv:clear-flash", "(?:close|cancel)-(?!secondary$).+", "show-history", "(?:show|preview|save)-profile",
        "backlinks-refresh", "sidebar-toggle-.+", "task-preview-refresh",
        "paper-(?:selection|wikilink-search|tag-search|valueref-inspect)",
        "bulk-(?:select|clear|unpublish-close)", "(?:shares|item-share|access)-(?:open|close)", "airdrop-.+",
      ].join("|") +
      ")$",
  );
  var LEAVES =
    /^(?:select|select-(?:pane|desk)|expand-pane|switch-.+|scope-open|desk-scope-go|jump-to-user|desk-search-open|desk-leave|desk-leave-go|studio-leave|open-backlink|node-clicked|view-graph|new-document|create-(?:workspace|project))$/;

  // Never fewer than Plug counts: one for each pair, and one for each bracket.
  function atMost(query) {
    return 1 + (query.match(/&|%5B|\[/gi) || []).length;
  }

  // The query is all ASCII, and JSON adds nothing to it.
  function tooLarge(payload) {
    return payload.value.length + JSON.stringify(payload.meta).length > MAX_MESSAGE;
  }

  // The editor's form, and nothing else, names its document in `_bp_doc` and
  // posts these two events.
  function isEditorForm(type, payload) {
    return (
      type === "event" &&
      payload.type === "form" &&
      (payload.event === "autosave" || payload.event === "save") &&
      typeof payload.value === "string" &&
      !!payload.meta &&
      payload.meta._bp_doc != null
    );
  }

  // An input with a `phx-change` of its own (a code list) posts only itself.
  // The form's last child names the document again (`PostIdentity`).
  function isWholeForm(query) {
    return /(?:^|&)_bp_doc_end=/.test(query);
  }

  // A component's own events are its business, unless they name the document
  // (`PostIdentity`): those write it.
  function verdict(event, component, marked) {
    if (GOES_ON.test(event)) return "on";
    if (component) return marked ? "stop" : "on";
    return LEAVES.test(event) ? "ask" : "stop";
  }

  function stopsPresses() {
    return !!held;
  }
  // For a script that empties an input once it has pushed what was typed in it.
  window.BarkparkPressesStopped = stopsPresses;

  function lock() {
    held.view.putRef([{ el: held.form, lock: true }], null, "change");
  }

  function hold(view, form, fits) {
    held = { form: form, view: view, fits: fits, stopped: false };
    lock();
    say();
  }

  function release() {
    held = null;
    if (notice) notice.remove();
    notice = null;
  }

  // Set anew, so a screen reader reads it again.
  function stop() {
    held.stopped = true;
    notice.remove();
    notice = null;
    say();
  }

  function mayLeave() {
    if (Date.now() - leftAt < 2000) return true;
    if (!window.confirm(words())) return false;
    leftAt = Date.now();
    return true;
  }

  function words() {
    var form = held.form.dataset;
    return held.fits
      ? form.bpStale || "Not saved: load the page again to go on writing. What you typed is still here. Copy it first."
      : form.bpTooLarge ||
          "Not saved: this document is too large for Studio to save. What you typed is still here. Copy it before you leave the page.";
  }

  function say() {
    if (!notice) {
      notice = document.createElement("div");
      notice.setAttribute("role", "alert");
      // Under <body>, outside what LiveView draws.
      notice.style.cssText =
        "position:fixed;left:50%;bottom:16px;transform:translateX(-50%);z-index:1000;" +
        "width:max-content;max-width:min(560px,calc(100vw - 32px));" +
        "background:var(--bg);border-radius:var(--radius-sm)";
      var box = document.createElement("div");
      box.className = "flash flash-error";
      box.style.margin = "0";
      notice.append(box);
      document.body.append(notice);
    }
    var lines = [words()];
    if (held.stopped) {
      lines.push(
        held.form.dataset.bpStopped ||
          "The last press was not carried out. The Copy buttons only copy what is saved: select the text and copy it with the keyboard.",
      );
    }
    var text = lines.join(" ");
    if (notice.firstChild.textContent !== text) notice.firstChild.textContent = text;
  }

  function track(view) {
    if (tracked.has(view)) return;
    tracked.add(view);
    var pushWithReply = view.pushWithReply.bind(view);
    var undoElRef = view.undoElRef.bind(view);
    var dropPendingRefs = view.dropPendingRefs.bind(view);

    view.pushWithReply = function (putRef, type, payload) {
      if (stopsPresses() && held.view === view && type === "event" && !isEditorForm(type, payload)) {
        var values = payload.type === "form" ? payload.meta : payload.value;
        var goes = verdict(payload.event, typeof payload.cid === "number", !!values && values._bp_doc != null);
        if (goes === "stop") stop();
        if (goes === "stop" || (goes === "ask" && !mayLeave())) return new Promise(function () {});
      }
      if (!isEditorForm(type, payload)) return pushWithReply(putRef, type, payload);
      var query = payload.value;

      var holds = !!held && held.form === document.getElementById("editor-form") && isWholeForm(query);
      if (tooLarge(payload) || holds) {
        // The input that changed is locked too: a switch keeps its click by that
        // (bp-pending-switch.js). A submit's own lock would disable the fields.
        if (putRef && payload.event === "autosave") putRef({ payload: payload });
        var form = document.getElementById("editor-form");
        if (form) hold(view, form, !tooLarge(payload));
        return new Promise(function () {});
      }

      if (query.length <= LIVE_VIEW_PARAMS || atMost(query) <= LIVE_VIEW_PARAMS) {
        return pushWithReply(putRef, type, payload);
      }
      return pushWithReply(
        putRef,
        type,
        Object.assign({}, payload, {
          value: "",
          meta: Object.assign({}, payload.meta, { _bp_left: query }),
        }),
      );
    };

    // LiveView opens an element's lock here when an event is answered.
    view.undoElRef = function (el, ref, event) {
      if (held && el === held.form) return;
      return undoElRef(el, ref, event);
    };

    // And here, all of them, when the page has joined again.
    view.dropPendingRefs = function () {
      dropPendingRefs();
      if (held && held.view === view) lock();
    };
  }

  // Another document was opened: its form is a new one.
  window.addEventListener("bp:patch-end", function () {
    if (held && !held.form.isConnected) release();
  });

  // The events a `phx-click` sends: its own name, or those in LiveView's commands.
  function eventsOf(el) {
    var binding = el.getAttribute("phx-click");
    var component = el.hasAttribute("phx-target");
    if (binding.charAt(0) !== "[") return [[binding, component]];
    try {
      return JSON.parse(binding)
        .filter(function (command) {
          return command[0] === "push" && command[1].event;
        })
        .map(function (command) {
          return [command[1].event, component || command[1].target != null];
        });
    } catch (_error) {
      return [];
    }
  }

  // Before LiveView, and before the scripts that begin a copy or say how a press
  // went. The way out by a link is asked here: LiveView moves the address itself.
  function onClick(e) {
    if (!stopsPresses() || !e.target || !e.target.closest) return;
    var keep = false;
    var link = e.target.closest("a[href]");
    var plain = !e.button && !e.metaKey && !e.ctrlKey && !e.shiftKey && !e.altKey;
    if (link && plain && !link.target && !link.download && !link.isContentEditable && !/^#/.test(link.getAttribute("href"))) {
      keep = !mayLeave();
    }
    var press = e.target.closest("[phx-click]");
    if (!keep && press && held.view.el.contains(press)) {
      eventsOf(press).forEach(function (event) {
        var goes = verdict(event[0], event[1], press.hasAttribute("phx-value-_bp_doc"));
        if (keep || goes === "on") return;
        if (goes === "stop") stop();
        keep = goes === "stop" || !mayLeave();
      });
    }
    if (!keep) return;
    e.preventDefault();
    e.stopImmediatePropagation();
  }
  window.addEventListener("click", onClick, true);

  // Back and Forward have moved the address already: a no moves it back, and that
  // move is nobody's.
  var returning = false;
  window.addEventListener("popstate", function (e) {
    if (returning) {
      returning = false;
      e.stopImmediatePropagation();
      return;
    }
    if (!stopsPresses() || mayLeave()) return;
    e.stopImmediatePropagation();
    returning = true;
    var was = parseInt(window.sessionStorage.getItem("phx:nav-history-position"), 10) || 0;
    window.history.go(((e.state && e.state.position) || 0) < was ? 1 : -1);
  });

  window.addEventListener("beforeunload", function (e) {
    if (!held || Date.now() - leftAt < 2000) return;
    e.preventDefault();
    e.returnValue = words();
  });

  // LiveView looks up the view this way for every change and submit it pushes.
  window.BarkparkPackLargeForm = function (liveSocket) {
    var withinOwners = liveSocket.withinOwners.bind(liveSocket);
    liveSocket.withinOwners = function (el, callback) {
      return withinOwners(el, function (view, owned) {
        track(view);
        return callback(view, owned);
      });
    };
  };
})();
