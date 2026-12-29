// Keep the card body clickable without covering links, scrollbars or the
// draggable article. An expanded timeline already has its own controls.
const cardSelector = 'article[data-role="task-card"]';
const opener = 'button[data-card-open]';

document.addEventListener("click", event => {
  if (event.defaultPrevented || !(event.target instanceof Element)) return;
  const card = event.target.closest(cardSelector);
  if (!card || card.classList.contains("is-expanded")) return;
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
  const previous = focused;
  focused = null;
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
