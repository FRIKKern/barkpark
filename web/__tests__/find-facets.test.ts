import { test } from "node:test";
import assert from "node:assert/strict";
import { normalizeHit, readFacets, updateFinderParams } from "../lib/find.ts";

test("a selected author with a comma still matches the hit after reopening the link", () => {
  const author = "Lund, Ada";
  const hit = normalizeHit({ _id: "p1", _type: "post", author });
  assert.ok(hit);
  const query = updateFinderParams("q=maps", { author: [author, "Lee"] });
  const selected = readFacets(new URLSearchParams(query));
  assert.ok(selected.author.has(hit.facets.author));
  assert.deepEqual(selected.author, new Set([author, "Lee"]));
});

test("changing and clearing a facet preserves other filters and search options", () => {
  const old = "q=maps&sort=title&type=post,paper&category=art,books";
  const category = "Arts, crafts & design";
  const query = updateFinderParams(old, { category: [category] });
  assert.deepEqual(readFacets(new URLSearchParams(query)), {
    type: new Set(["post", "paper"]),
    category: new Set([category]),
  });
  const cleared = new URLSearchParams(updateFinderParams(query, { category: [] }));
  assert.deepEqual(readFacets(cleared), { type: new Set(["post", "paper"]) });
  assert.equal(cleared.get("q"), "maps");
  assert.equal(cleared.get("sort"), "title");
});

test("reset clears both old lists and repeated labels from a mixed link", () => {
  const query = "author=Lee,Kim&author%5B%5D=Lund%2C+Ada&author%5B%5D=Kim";
  assert.deepEqual(readFacets(new URLSearchParams(query)), {
    author: new Set(["Lee", "Kim", "Lund, Ada"]),
  });
  assert.equal(updateFinderParams(query, { author: [] }), "");
});
