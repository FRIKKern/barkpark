// bp-desk-comments.js: the browser half of a field's comments on the desk
// (`BarkparkWeb.Studio.Desk.FieldComments`).
//
// ONE COMPOSER. Every field's "Add comment" opens the form's one composer
// (popovertarget, the browser's). Before it opens, this writes the field it
// is for on it (the hidden `field` input), names its text box "Add comment
// to <field>", and places it under that button (CSS anchor). The server
// trusts none of it: the send names a field, checked against the schema.
//
// SEND. Enter sends, Shift+Enter is a new line, as TanStack's composer. An
// empty text sends nothing. The server answers `desk:comment-posted` with
// the field: the composer closes and empties, and the focus goes to the
// field's button, which is now the count of its open threads. The server
// opens the Comments inspector (`CommentsPanel`) at the field; its threads
// are scrolled into view once drawn, as they are after a count's click.
//
// A document-level listener, no phx-hook. bp-desk-field-actions.js loads it
// (the address is on the desk's root, `data-desk-comments`).
(function () {
  "use strict";
  if (window.BarkparkDeskComments) return;
  window.BarkparkDeskComments = true;

  var ANCHOR = "--dk-comment";
  var doc = window.document;

  function composer() {
    return doc.querySelector("[data-desk-comment-composer]");
  }

  function anchorOn(button) {
    var old = doc.querySelectorAll("[data-desk-comment-field][style*='" + ANCHOR + "']");
    for (var i = 0; i < old.length; i++) old[i].style.removeProperty("anchor-name");
    if (button) button.style.setProperty("anchor-name", ANCHOR);
  }

  // Before the browser toggles the composer: open for another field, it is
  // closed first, so this click opens it for that one.
  doc.addEventListener(
    "click",
    function (event) {
      var button = event.target.closest ? event.target.closest(".field-comments > .comment-add[data-desk-comment-field]") : null;
      var box = button && composer();
      if (!box) return;
      var form = box.querySelector("form");
      var input = box.querySelector("[data-desk-comment-for]");
      var text = box.querySelector("textarea");
      var name = button.getAttribute("data-desk-comment-field");
      if (box.matches(":popover-open") && input.getAttribute("value") !== name) box.hidePopover();
      if (input.getAttribute("value") !== name) text.value = "";
      input.setAttribute("value", name);
      input.value = name;
      var label = (form.getAttribute("data-desk-label") || "%{field}").replace("%{field}", button.getAttribute("data-desk-comment-title") || name);
      text.setAttribute("aria-label", label);
      text.setAttribute("placeholder", label);
      anchorOn(button);
    },
    true
  );

  doc.addEventListener("keydown", function (event) {
    var text = event.target;
    if (event.key !== "Enter" || event.shiftKey || event.isComposing) return;
    if (!text.closest || !text.closest("[data-desk-comment-composer] textarea")) return;
    event.preventDefault();
    if (text.value.trim() && text.form) text.form.requestSubmit();
  });

  // The Comments inspector shows the field's threads: scrolled to once drawn.
  function reveal(name, tries) {
    var group = doc.querySelector("[data-desk-comments-panel] .dk-comment-group[data-field='" + (window.CSS && CSS.escape ? CSS.escape(name) : name) + "']");
    if (group) return group.scrollIntoView({ block: "nearest" });
    if (tries > 0) window.setTimeout(function () { reveal(name, tries - 1); }, 50);
  }

  doc.addEventListener("click", function (event) {
    var count = event.target.closest ? event.target.closest(".field-comments > .comment-count[data-desk-comment-field]") : null;
    if (count) reveal(count.getAttribute("data-desk-comment-field"), 20);
  });

  window.addEventListener("phx:desk:comment-posted", function (event) {
    var box = composer();
    var name = event.detail && event.detail.field;
    if (!box) return;
    box.querySelector("textarea").value = "";
    if (box.matches(":popover-open")) box.hidePopover();
    anchorOn(null);
    // After the patch that drew the count in the button's place.
    window.requestAnimationFrame(function () {
      var button = doc.getElementById("field-comments-" + name + "-button");
      if (button) button.focus();
      reveal(name, 20);
    });
  });
})();
