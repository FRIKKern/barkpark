// Keep the card body clickable without covering links, scrollbars or the
// draggable article. An expanded timeline already has its own controls.
const cardSelector = 'article[data-role="task-card"]';
const opener = 'button[data-card-open]';
let peekOpener;

document.addEventListener("click", event => {
  if (event.defaultPrevented || !(event.target instanceof Element)) return;
  const card = event.target.closest(cardSelector);
  if (!card) return;
  if (event.target.matches('button[data-card-open][phx-click="peek"]')) {
    peekOpener = { active: event.target, id: card.id, task: card.dataset.docId };
    return;
  }
  if (card.classList.contains("is-expanded")) return;
  if (event.target.closest("button, a, input, select, textarea, summary, [phx-click]")) return;
  card.querySelector(opener)?.click();
});

// A LiveView patch can move a whole card or replace the title with Details.
// Leave deliberate focus changes alone, including a move to a different card.
let focused;
window.addEventListener("bp:patch-start", () => {
  const active = document.activeElement;
  const card = active?.closest(cardSelector);
  focused = card && { active, id: card.id, task: card.dataset.docId };
});

window.addEventListener("bp:patch-end", () => {
  let previous = focused;
  focused = null;
  if (peekOpener) {
    const close = document.querySelector(".bp-page [data-role=peek-close]");
    if (close && !peekOpener.open) {
      peekOpener.open = true;
      close.focus();
    } else if (!close && peekOpener.open) {
      previous = peekOpener;
      peekOpener = null;
    }
  }
  if (!previous || document.activeElement !== document.body) return;

  const card = document.getElementById(previous.id) ||
    Array.from(document.querySelectorAll(cardSelector)).find(
      el => el.dataset.docId === previous.task
    );
  if (!card) return;
  const lane = card.closest("details.bp-lane");
  if (lane) lane.open = true;
  const target = card.contains(previous.active) ? previous.active : card.querySelector(opener);
  target?.focus();
});
