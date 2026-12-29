import assert from "node:assert/strict";
import { test } from "node:test";
import { handleResultListKey } from "../lib/result-list-keys.ts";

function press(key: string, focusedResult: number) {
  const actions: string[] = [];
  handleResultListKey(
    { key, preventDefault: () => actions.push("preventDefault") },
    focusedResult,
    {
      focusResult: (index) => actions.push("result " + index),
      focusSearch: () => actions.push("search"),
      focusFacet: (index) => actions.push("facet " + index),
      openActiveResult: () => actions.push("open"),
    },
  );
  return actions;
}

test("Enter on Show more leaves the button free to expand the list", () => {
  // The button is inside the list but outside [data-nav-result], so indexOf returns -1.
  assert.deepEqual(press("Enter", -1), []);
  assert.deepEqual(press("ArrowRight", -1), []);
  assert.deepEqual(press(" ", -1), []);
});

test("Enter and Right still open a focused result, including the first", () => {
  assert.deepEqual(press("Enter", 0), ["preventDefault", "open"]);
  assert.deepEqual(press("ArrowRight", 4), ["preventDefault", "open"]);
});

test("arrow keys move between results, search and filters", () => {
  assert.deepEqual(press("ArrowDown", 0), ["preventDefault", "result 1"]);
  assert.deepEqual(press("ArrowUp", 1), ["preventDefault", "result 0"]);
  assert.deepEqual(press("ArrowUp", 0), ["preventDefault", "search"]);
  assert.deepEqual(press("ArrowLeft", 2), ["preventDefault", "facet 0"]);
});
