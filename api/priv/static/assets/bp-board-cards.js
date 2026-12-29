// Keep the card body clickable without covering links, scrollbars or the
// draggable article. An expanded timeline already has its own controls.
document.addEventListener("click", event => {
  if (event.defaultPrevented || !(event.target instanceof Element)) return;
  const card = event.target.closest('article[data-role="task-card"]');
  if (!card || card.classList.contains("is-expanded")) return;
  if (event.target.closest("button, a, input, select, textarea, summary, [phx-click]")) return;
  card.querySelector("button[data-card-open]")?.click();
});
