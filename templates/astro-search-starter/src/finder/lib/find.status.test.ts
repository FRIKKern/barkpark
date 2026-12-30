import { test } from "node:test";
import assert from "node:assert/strict";
import { normalizeHit } from "./find.ts";

test("the status filter uses publication state even when a post has its own status", () => {
  const post = { _id: "p1", _type: "post", status: "ready" };
  assert.equal(normalizeHit({ ...post, _draft: false })?.facets.status, "published");
  assert.equal(normalizeHit({ ...post, _draft: true })?.facets.status, "draft");
});
