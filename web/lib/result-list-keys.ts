interface ResultNavigation {
  focusResult(index: number): void;
  focusSearch(): void;
  focusFacet(index: number): void;
  openActiveResult(): void;
}

export function handleResultListKey(
  e: Pick<KeyboardEvent, "key" | "preventDefault">,
  cur: number,
  { focusResult, focusSearch, focusFacet, openActiveResult }: ResultNavigation,
) {
  switch (e.key) {
    case "ArrowDown":
      e.preventDefault();
      focusResult(cur + 1);
      break;
    case "ArrowUp":
      e.preventDefault();
      if (cur <= 0) focusSearch();
      else focusResult(cur - 1);
      break;
    case "ArrowLeft":
      e.preventDefault();
      focusFacet(0);
      break;
    case "ArrowRight":
    case "Enter":
      // Show more also bubbles keys to the list. Let Enter click the button.
      if (cur < 0) return;
      e.preventDefault();
      openActiveResult();
      break;
  }
}
