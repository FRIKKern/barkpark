// The line under a table or a card body that the server's version has locked: why
// nothing happens when the reader types, in the reader's language.
import { t } from "./i18n.js";

// Read from the editor's state, not from bp-error: a second version that can't be
// edited sends no event, and "Use latest" can empty a block that is already locked.
// The words are only said to be here while the block shows some.
function whyLocked(el) {
  if (!el._editor || el.getAttribute("editable") === "false") return null;
  const kept = el._editor.state.doc.textContent !== "";
  if (el._editorMode === "table" && el._tableSourceError && !el._tableEditable) {
    return kept
      ? t("This table can't be edited here right now. What you wrote is still here.")
      : t("This table can't be edited here right now.");
  }
  if (el._editorMode === "card-body" && el._cardBodySourceError && !el._cardBodyEditable) {
    return kept
      ? t("The text in this card can't be edited here right now. What you wrote is still here.")
      : t("The text in this card can't be edited here right now.");
  }
  return null;
}

// Shows, changes or removes the line. Called wherever the lock can change; the same
// sentence is never written twice, so a screen reader says it once.
export function updateLockedLine(el) {
  const why = whyLocked(el);
  let line = el.querySelector("[data-bp-block-locked]");
  if (!why) {
    line?.remove();
    return;
  }
  if (!line) {
    line = document.createElement("div");
    line.dataset.bpBlockLocked = "";
    line.setAttribute("role", "status");
    el.appendChild(line);
  }
  if (line.textContent !== why) line.textContent = why;
}
