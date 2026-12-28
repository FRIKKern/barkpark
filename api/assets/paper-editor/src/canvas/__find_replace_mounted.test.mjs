import assert from "node:assert/strict";
import { mount, paragraph, run, tick, words } from "./__mounted_canvas.mjs";

// Apply the emitted patch as a save would, then open the stored paragraph anew.
async function open(...content) {
  let saved = paragraph("p", ...content);
  const c = await mount({}, [saved]);
  c.addEventListener("bp-canvas-ops", ({ detail }) => {
    for (const op of detail.ops) saved = { ...saved, ...op.patch };
  });
  async function reopen(expected) {
    c.flushPendingChanges();
    assert.deepEqual(saved.content, expected);
    const next = await mount({}, [saved]);
    assert.deepEqual(next.recoverySnapshot().blocks[0].content, expected);
    return next._editor.state.doc.textContent;
  }
  return { c, reopen };
}

const cases = [];
for (const [mark, prefix] of [
  [{ type: "tag", name: "birds" }, "#"],
  [{ type: "valueref", target: "post", field: "title", fallback: "birds" }, ""],
  [{ type: "blockref", target: "post", anchor: "birds" }, "^"],
  [{ type: "wikilink", target: "post", alias: "birds", children: words("birds") }, ""],
]) {
  cases.push([`${mark.type} separates the words on both sides`, async () => {
    const { c, reopen } = await open("See ", mark, " today");
    for (const query of ["birds today", "See " + prefix + "birds"]) {
      assert.equal(c.findSet(query).count, 0, query);
      assert.equal(c.replaceAll("owl").replaced, 0);
    }
    assert.equal(await reopen([...words("See "), mark, ...words(" today")]), "See " + prefix + "birds today");
  }]);

  cases.push([`${mark.type} keeps the original editor's behavior inside a mark and at its end`, async () => {
    const { c, reopen } = await open(mark, " today");
    assert.equal(c.findSet("ird").count, 1);
    c.replaceCurrent("owl");
    assert.equal(c._editor.state.doc.textContent, prefix + "bowls today");
    const wiki = mark.type === "wikilink";
    const stored = wiki ? { ...mark, children: words("bowls") } : mark;
    assert.equal(await reopen([stored, ...words(" today")]), prefix + (wiki ? "bowls" : "birds") + " today");

    const end = await open(mark, " today");
    assert.equal(end.c.findSet("birds").count, 1);
    assert.equal(end.c.replaceAll("owl").replaced, 1);
    assert.equal(end.c._editor.state.doc.textContent, prefix + "owl today");
    assert.equal(await end.reopen([...(prefix ? [mark] : []), ...words("owl today")]),
      (prefix ? prefix + "birds" : "") + "owl today");
  }]);
}

cases.push(["a live wiki title cannot be removed by searching across its hidden words", async () => {
  const link = { type: "wikilink", target: "Plan", docId: "plan", children: words("Plan") };
  const { c, reopen } = await open("See ", link);
  c.wikilinkResolve = () => ({ title: "Roadmap" });
  c.refreshWikilinks();
  await tick(40);
  assert.equal(c.querySelector(".bp-wikilink-label")?.textContent, "Roadmap");
  assert.equal(c.findSet("See Plan").count, 0);
  c.replaceCurrent("owl");
  assert.equal(await reopen([...words("See "), link]), "See Plan");
}]);

for (const mark of [{ type: "strong" }, { type: "link", href: "https://example.invalid/birds" }]) {
  cases.push([`partly marked word keeps ${mark.type} and its comment`, async () => {
    const { c, reopen } = await open({ ...mark, children: words("blue") }, "bird");
    const point = (offset) => ({ blockId: "p", offset });
    c.setCommentRanges([{ id: "note", anchor: point(0), head: point(8) }]);
    assert.equal(c.findSet("bluebird").count, 1);
    c.replaceCurrent("owl");
    assert.deepEqual(c.commentRanges().map((r) => [r.id, r.text]), [["note", "owl"]]);
    assert.equal(await reopen([{ ...mark, children: words("owl") }]), "owl");
  }]);
}

cases.push(["a later Next selects normally after replacing with a word containing the query", async () => {
  const { c } = await open("bird bird");
  c.findSet("bird");
  c.replaceCurrent("birdhouse");
  await tick();
  c.findNext();
  const { from, to } = c._editor.state.selection;
  assert.deepEqual([from, to], [11, 15]);
}]);

await run(cases);
