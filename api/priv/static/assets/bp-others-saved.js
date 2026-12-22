// bp-others-saved.js: the browser's half of the line that says that somebody
// else has saved the open document (`StudioLive.OthersSaved`).
//
// WHEN IT IS SHOWN. The server draws the line after another's save, and says in
// `data-must` what of this page's is not saved. With nothing there the line waits
// until a box is in use: the person is about to write, and that box may not have
// taken the other's change. Once shown it stays. The cross takes it away; it is
// back when something here is held or refused after that, at the first save after
// five minutes, or, once, when the person writes in another box.
//
// THE FOCUS. A press on the line leaves the focus, and the caret, in the field
// the person writes in. Who came to it by keyboard is put back where they came
// from when the cross takes the line away. Reload takes the focus: the field then
// posts the words that wait in it, and the server knows if they are saved.
//
// COPY MY TEXT. The text of the fields on the page, with their names, as plain
// text: what the page shows now, so also what is not saved yet, and what is
// written in a list item whose dialog is shut. A switch, a date, an image or a
// reference holds no text of the person's. Fields on another tab of the form are
// not on the page. Only the browser can write the clipboard, and it may refuse:
// the line then says so.
//
// Listeners on the document, no phx-hook: the line is drawn with the form.
(function () {
  "use strict";
  if (window.BarkparkOthersSaved) return;

  var LINE = "[data-others-saved]";
  var TEXT = "input, textarea, select, [contenteditable=true]";
  var NO_TEXT = ["hidden", "checkbox", "radio", "password", "file", "button", "submit", "range", "color",
    "date", "datetime-local", "time", "month", "week"];
  var QUIET_MS = 5 * 60000;
  var from = null;

  function at(target, selector) {
    return target && target.closest ? target.closest(selector) : null;
  }

  // The words of a label or a legend, without its marks and buttons.
  function words(el) {
    var copy = el.cloneNode(true);
    copy.querySelectorAll("button, input, select, textarea, .sr-only, .field-required, .editor-field-type")
      .forEach(function (part) { part.remove(); });
    return copy.textContent.replace(/\s+/g, " ").trim();
  }

  function nameOf(el, form) {
    var names = [];
    for (var box = el.closest("fieldset"); box && form.contains(box); box = box.parentElement.closest("fieldset")) {
      var legend = box.querySelector(":scope > legend");
      if (legend) names.unshift(words(legend));
    }
    var label = el.labels && el.labels[0];
    names.push(label ? words(label) : el.getAttribute("aria-label") || "");
    return names
      .filter(function (name, i) { return name && name !== names[i - 1]; })
      .join(" / ");
  }

  function textOf(el) {
    if (el.isContentEditable || el.hasAttribute("contenteditable")) {
      // Not drawn (its dialog is shut): the browser gives no lines, each block is one.
      if (el.getClientRects().length && typeof el.innerText === "string") return el.innerText;
      return Array.prototype.map.call(el.childNodes, function (n) { return n.textContent; }).join("\n");
    }
    // The page's own boxes (a picker's search) have no name in the document.
    if (!/^doc\[/.test(el.name) || NO_TEXT.indexOf(el.type) >= 0) return "";
    if (el.tagName !== "SELECT") return el.value;
    var chosen = el.selectedOptions[0];
    return el.value && chosen ? chosen.textContent : "";
  }

  function textOfForm(form) {
    var parts = [];
    form.querySelectorAll(TEXT).forEach(function (el) {
      if (el.parentElement.closest("[contenteditable=true]")) return;
      var text = textOf(el).replace(/\u00a0/g, " ").replace(/\n{3,}/g, "\n\n").trim();
      if (!text) return;
      var name = nameOf(el, form);
      parts.push(name ? name + "\n" + text : text);
    });
    return parts.join("\n\n");
  }

  function copy(line) {
    var form = document.getElementById("editor-form");
    var text = form ? textOfForm(form) : "";
    var say = function (what) {
      line.querySelector("[data-others-saved-copied]").textContent = line.getAttribute("data-" + what);
    };
    if (!text) return say("empty");
    var written;
    try {
      written = window.navigator.clipboard.writeText(text);
    } catch (_refused) {
      return say("refused");
    }
    written.then(function () { say("copied"); }, function () { say("refused"); });
  }

  // What the cross closed, by the line's element: `at`, `must` and `news` then,
  // the box the person was in, and whether another box brings the line back.
  var closed = new WeakMap();
  var shown = new WeakSet();

  function theLine() {
    return document.querySelector(LINE + ".is-on");
  }

  // A name for the box `el` is in, of this document's form or a block's window.
  function boxOf(el) {
    if (!at(el, "#editor-form, #bp-object-dialog") || !at(el, TEXT + ", bp-rich-text-editor")) return null;
    var own = at(el, "[data-pt-subfield]");
    var editor = at(el, "bp-rich-text-editor");
    return (own && own.dataset.ptSubfield) || (editor && editor.dataset.bridgeTarget) || el.name || el.id || "box";
  }

  function inUse() {
    return boxOf(document.activeElement) !== null ||
      document.querySelector("#editor-form dialog[open], #bp-object-dialog") !== null;
  }

  function closedNow(line) {
    var was = closed.get(line);
    if (!was) return false;
    var must = line.getAttribute("data-must") || "";
    if (!must) was.must = "";
    var back = (must && must !== was.must) ||
      (line.getAttribute("data-news") !== was.news && Date.now() - was.at >= QUIET_MS);
    if (back) closed.delete(line);
    return !back;
  }

  // Read aloud when it comes and when its words change, politely: the text is put
  // in a place that is on the page from before.
  function say(line, words) {
    var place = line.querySelector("[data-others-saved-said]");
    if (place && place.textContent !== words) place.textContent = words;
  }

  function look() {
    var line = theLine();
    if (!line) {
      document.querySelectorAll(LINE).forEach(function (l) { say(l, ""); shown.delete(l); closed.delete(l); });
      return;
    }
    if (closedNow(line)) shown.delete(line);
    else if (line.hasAttribute("data-must") || inUse()) shown.add(line);
    var on = shown.has(line);
    line.setAttribute("data-shown", on ? "on" : "off");
    say(line, on ? line.querySelector("[data-others-saved-words]").textContent.trim() : "");
  }

  function close(line) {
    var within = line.contains(document.activeElement);
    var was = closedBefore.get(line);
    var box = boxOf(within ? from : document.activeElement);
    closedBefore.set(line, Date.now());
    closed.set(line, {
      at: Date.now(),
      must: line.getAttribute("data-must") || "",
      news: line.getAttribute("data-news"),
      box: box,
      another: !(was && Date.now() - was < QUIET_MS),
    });
    line.querySelector("[data-others-saved-copied]").textContent = "";
    look();
    if (!within) return;
    var back = from && from.isConnected ? from : document.querySelector("[data-focus-doc-header]");
    if (back) back.focus({ preventScroll: true });
  }
  var closedBefore = new WeakMap();

  document.addEventListener("mousedown", function (e) {
    var button = at(e.target, LINE + " button");
    if (button && !button.matches("[data-others-saved-reload]")) e.preventDefault();
  });

  document.addEventListener("focusin", function (e) {
    if (at(e.target, LINE) && !at(e.relatedTarget, LINE)) from = e.relatedTarget;
    look();
  });

  document.addEventListener("input", function (e) {
    var line = theLine();
    var was = line && closed.get(line);
    var box = was && was.another && e.isTrusted ? boxOf(e.target) : null;
    if (!box) return;
    if (was.box === null) was.box = box;
    if (was.box === box) return;
    closed.delete(line);
    look();
  });

  document.addEventListener("click", function (e) {
    var line = at(e.target, LINE);
    if (line && at(e.target, "[data-others-saved-copy]")) copy(line);
    if (line && at(e.target, "[data-others-saved-close]")) close(line);
  }, true);

  // After each patch, before the browser draws it (root.html.heex).
  window.addEventListener("bp:patch-end", look);
  look();

  window.BarkparkOthersSaved = { textOfForm: textOfForm };
})();
