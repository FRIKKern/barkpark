// bp-others-saved.js: the browser's half of the line that says that somebody
// else has saved the open document (`StudioLive.OthersSaved`).
//
// THE FOCUS. A press on the line leaves the focus, and the caret, in the field
// the person writes in. Who came to it by keyboard is put back where they came
// from when OK takes the line away.
//
// COPY MY TEXT. The text of the fields on the page, with their names, as plain
// text: what the page shows now, so also what is not saved yet, and what is
// written in a list item whose dialog is shut. A switch, a date picker, an image
// or a reference holds no text of the person's. Fields on another tab of the form
// are not on the page. Only the browser can write the clipboard, and it may refuse:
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

  document.addEventListener("mousedown", function (e) {
    if (at(e.target, LINE + " button")) e.preventDefault();
  });

  document.addEventListener("focusin", function (e) {
    if (at(e.target, LINE) && !at(e.relatedTarget, LINE)) from = e.relatedTarget;
  });

  // On the way down: LiveView hides the line on the way up.
  document.addEventListener("click", function (e) {
    var line = at(e.target, LINE);
    if (!line) return;
    if (at(e.target, "[data-others-saved-copy]")) return copy(line);
    if (!at(e.target, "[data-others-saved-ok]") || !line.contains(document.activeElement)) return;
    var back = from && from.isConnected ? from : document.querySelector("[data-focus-doc-header]");
    if (back) back.focus({ preventScroll: true });
  }, true);

  window.BarkparkOthersSaved = { textOfForm: textOfForm };
})();
