// Run the Studio conflict coordinator and both canvas hooks. Only the transport
// is simulated. A refused save opens review while another edit is still private.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { after, test } from "node:test";
import vm from "node:vm";
import { window, liveTexts, paragraph, replay, sorted } from "../paper-editor/src/canvas/source-flush-mounted-harness.mjs";
import { DEBOUNCE_MS } from "../paper-editor/src/contract.js";

vm.runInNewContext(readFileSync(new URL("../../priv/static/assets/bp-paper-editor-hooks.js", import.meta.url), "utf8"),
  { window, document, customElements, CustomEvent, FormData: window.FormData, setTimeout, clearTimeout });
after(() => window.close());

const code = (id, value) => ({ type: "code", id, value });
const patch = (id, value) => ({ op: "patch-block", id, patch: { value } });
const area = (canvas, id) => canvas._editor.view.nodeDOM(canvas._topLevelPos(id)).querySelector("textarea, .bp-canvas-field-control");
function type(canvas, id, value) {
  const input = area(canvas, id);
  input.value = value;
  input.dispatchEvent(new window.Event("input", { bubbles: true }));
}

async function review(t, initial, latest) {
  const main = document.createElement("main");
  main.className = "bp-paper-editor";
  main.dataset.paperDocKey = "fixture:paper:matrix";
  main.dataset.paperRev = "7";
  document.body.appendChild(main);
  const requests = [];
  const runs = initial.map((blocks, index) => {
    const el = document.createElement("div");
    el.id = "paper-canvas-run-" + index;
    el.setAttribute("phx-hook", "BarkparkPaperCanvas");
    el.dataset.paperDocKey = main.dataset.paperDocKey;
    el.dataset.paperRev = "7";
    el.dataset.canvasDataset = "production";
    el.dataset.canvasBlocks = JSON.stringify(blocks);
    const canvas = document.createElement("bp-paper-canvas");
    el.appendChild(canvas);
    main.appendChild(el);
    const handlers = new Map();
    const hook = {
      ...window.BarkparkPaperEditorHooks.BarkparkPaperCanvas, el,
      handleEvent: (name, handler) => handlers.set(name, handler),
      pushEvent: (name, payload) => name === "paper-ops"
        ? new Promise(resolve => requests.push({ index, payload, resolve }))
        : Promise.resolve({}),
    };
    hook.mounted();
    return { canvas, hook, handlers };
  });
  t.after(() => {
    for (const { hook } of runs) hook.destroyed();
    main.remove();
  });
  await Promise.resolve();
  const [first, second] = runs.map(run => run.canvas);
  type(first, "a", "review");
  first.flushPendingChanges();
  assert.equal(requests.length, 1);
  const refused = requests.shift();
  assert.deepEqual(refused.payload.ops, [patch("a", "review")]);
  const snapshot = { rev: 8, runs: latest.map((blocks, index) => ({ run_id: "run-" + index, blocks })) };
  for (const run of runs) run.handlers.get("bp:canvas-update")(snapshot);
  refused.resolve({ saved: false, request_id: refused.payload.request_id, conflict: true, current_rev: 8 });
  await new Promise(resolve => setImmediate(resolve));
  const button = main.querySelector('[data-bp-paper-conflict] [data-action="latest"]');
  assert.ok(button, "the refused patch offers Use latest");
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const settle = () => {
    t.mock.timers.tick(DEBOUNCE_MS);
    t.mock.timers.tick(DEBOUNCE_MS);
  };
  return { first, second, main, runs, choose: () => button.click(), settle, requests };
}

const toc = { type: "toc", items: [{ text: "Research | Development", level: 1 }] };
const codeBlock = { type: "code", value: "before", lang: "js" };
const body = id => [paragraph(id, "Body")];
const cases = [
    [codeBlock, ".bp-canvas-code-area"],
    [{ type: "action", label: "Read", href: "/before" }, ".bp-canvas-action-href", "/latest"],
    [{ type: "callout", title: "First", tone: "info", text: "Body" }, '[aria-label="Callout title"]'],
    [{ type: "card", slots: { title: [{ type: "heading", text: "First" }], body: body("card-body") } }, '[data-test-id="paper-card-title"]'],
    [{ type: "diagram", source: "A-->B" }, ".bp-canvas-diagram-area", "A-->C"],
    [{ type: "expandable", summary: "First", blocks: body("details") }, ".bp-expandable__summary"],
    [{ type: "figure", caption: "First", child: { type: "image", src: "/figure.png" } }, ".bp-canvas-figure-caption-input"],
    [{ type: "image", src: "/image.png", alt: "First" }, ".bp-canvas-image-alt"],
    [{ type: "note", label: "First", text: "Body" }, '[data-test-id="paper-note-label"]'],
    [{ type: "section", title: "First", blocks: body("section-body") }, '[data-test-id="paper-section-title"]'],
    [{ type: "stage", title: "First", kind: "release" }, '[data-test-id="paper-stage-title"]'],
    [{ type: "steps", steps: [{ id: "one", title: "First", blocks: body("step-body") }] }, '[data-test-id="paper-step-title"]'],
    [{ type: "tabs", tabs: [{ id: "two", label: "First", blocks: body("tab-body") }] }, '[data-test-id="paper-tab-title"]'],
    [{ type: "task-list", title: "First", query: { label: "team:a" } }, ".bp-canvas-tasklist-title"],
    [{ type: "diff", diff: "+one" }, '[data-bp-type="diff"] .bp-canvas-technical-area', "+latest"],
    [{ type: "filetree", text: "one" }, '[data-bp-type="filetree"] .bp-canvas-technical-area'],
    [{ type: "equation", tex: "x" }, '[data-test-id="paper-equation-tex"]'],
    [{ type: "footnote", notes: [] }, '[data-test-id="paper-footnote-notes"]'],
    [toc, '[data-test-id="paper-toc-items"]'],
    [{ type: "video", src: "/before" }, '[data-test-id="paper-video-src"]', "/latest"],
    ...["cards", "notes", "pipeline", "stats", "stat-grid"].map(type => [
      { type }, `[data-bp-type="${type}"] .bp-fleet-edit-area`, '[{"title":"latest"}]',
    ]),
    ...["tasks", "task-detail", "task-board", "roadmap"].map(type => [
      { type }, `[data-bp-type="${type}"] .bp-fleet-edit-area`, '{"label":"latest"}',
    ]),
    ...[["stat", "label"], ["heatmap", "mode"], ["chart", "series"]].map(([type, key]) => [
      { type }, `[data-bp-type="${type}"] .bp-fleet-edit-area`, JSON.stringify({ [key]: type === "chart" ? [] : "latest" }),
    ]),
    ...["duel", "lineage"].map(type => [
      { type }, `[data-bp-type="${type}"] .bp-fleet-datum-field`,
    ]),
    ...["string", "slug", "text"].map(kind => [
      { type: "field-" + kind, value: "before" }, `[data-field-type="field-${kind}"] .bp-canvas-field-control`,
    ]),
    ...["reference", "image", "boolean", "number", "select", "color", "datetime"].map(kind => [
      { type: "field-" + kind, label: "First" }, `[data-field-type="field-${kind}"] .bp-canvas-field-label`,
    ]),
  ];
assert.equal(cases.length, 44);

function node(canvas, id) {
  return canvas._editor.view.nodeDOM(canvas._topLevelPos(id));
}

function edit(control, value) {
  assert.ok(control, "control mounted");
  if (control.matches("input, textarea")) control.value = value;
  else control.textContent = value;
  control.dispatchEvent(new window.Event("input", { bubbles: true }));
}

function fixture(block, id) {
  // Nested identifiers must be unique across the entire run.
  return JSON.parse(JSON.stringify({ ...block, id }), (key, value) =>
    key === "id" && value !== id ? id + "-" + value : value);
}

function probe(canvas) {
  const before = canvas._editor.state;
  const focus = document.activeElement;
  const timer = canvas._debounceTimer;
  const results = [canvas.hasPendingChanges(), canvas.hasPendingChanges()];
  assert.equal(canvas._editor.state, before);
  assert.equal(document.activeElement, focus);
  assert.equal(canvas._debounceTimer, timer);
  return results;
}

const a = code("a", "original");
const accepted = code("a", "accepted");
for (const count of [1, 2]) {
  for (const row of ["D1 language", "D1 body", "D2", "insert-before", "choose-only-A"]) {
    for (const [block, selector, value = "latest"] of cases) {
      test(`${row} / ${count} / ${block.type}`, async t => {
        const b = fixture(block, "b");
        const c = fixture(block, "c");
        const added = fixture(block, "new");
        const anchor = count === 1 ? a : code("stand-in", "clean");
        const nextAnchor = { ...anchor, value: "accepted" };
        const language = row === "D1 language";
        const codeEdit = block.type === "code";
        const fresh = codeEdit
          ? language ? { ...b, value: "fresh body" } : { ...b, lang: "fresh" }
          : b;
        const start = row === "D2" ? [anchor, c, b] : [b, anchor];
        const next = row === "D2" ? [nextAnchor, fresh]
          : row === "choose-only-A" ? [fresh, nextAnchor] : [added, fresh, nextAnchor];
        const { first, second, choose, settle, runs } = await review(t,
          count === 1 ? [start] : [[a], start], count === 1 ? [next] : [[accepted], next]);
        const canvas = second || first;
        canvas.liveRemote = true;
        const events = [];
        for (const run of runs) run.canvas.addEventListener("bp-canvas-ops", e => events.push(e.detail));
        const old = node(canvas, "b");
        const target = codeEdit && language ? ".bp-canvas-code-lang" : selector;
        edit(old.querySelector(target), value);
        const probes = probe(canvas);
        choose();
        const detached = !old.isConnected;
        const reused = next[0] === added && node(canvas, "new") === old;
        if (row === "insert-before" || language) canvas.flushPendingChanges();
        settle();
        canvas.flushPendingChanges();
        canvas.flushPendingChanges();
        settle();
        const ops = events.flatMap(e => e.ops);
        assert.deepEqual(ops.map(op => op.id ?? op.block?.id), ["b"], "B alone emits once");
        assert.deepEqual(probes, [true, true]);
        assert.equal(area(first, "a").value, "accepted");
        if (row === "D2") assert.ok(detached, "B view destroyed");
        if (next[0] === added) assert.ok(reused, "old B view reused for new");
        const folded = structuredClone(next);
        replay(folded, ops[0]);
        const after = folded.find(item => item.id === "b");
        if (codeEdit) {
          assert.equal(after.lang, language ? value : "fresh");
          assert.equal(after.value, language ? "fresh body" : value);
        }
        assert.notDeepEqual(after, fresh);
        const recovery = canvas.recoverySnapshot().blocks;
        assert.deepEqual(sorted(recovery), sorted(folded), "replay reconstructs recovery");
        assert.equal(canvas.hasPendingChanges(), true, "unsettled sibling blocks exit");
      });
    }
  }
}

for (const elapsed of [299, 300, 301, 600]) {
  test(`D3 resync after ${elapsed} ms`, async t => {
    const b = code("b", "before");
    const { second, choose, settle, requests } = await review(t, [[a], [b]], [[accepted], [b]]);
    type(second, "b", "survivor");
    t.mock.timers.tick(elapsed);
    choose();
    settle();
    second.flushPendingChanges();
    assert.deepEqual(requests.map(r => r.payload.ops), [[patch("b", "survivor")]]);
    assert.equal(area(second, "b").value, "survivor");
  });
}

function standalone(t, blocks) {
  const canvas = document.createElement("bp-paper-canvas");
  canvas.blocks = blocks;
  const events = [];
  canvas.addEventListener("bp-canvas-ops", e => events.push(e.detail));
  document.body.appendChild(canvas);
  t.after(() => canvas.remove());
  return { canvas, events };
}

for (const count of [1, 2]) {
  for (const [block, selector, value = "latest"] of [...cases, [paragraph("p", "text")]]) {
    test(`undo redo / ${count} / ${block.type}`, t => {
      t.mock.timers.enable({ apis: ["setTimeout"] });
      const other = count === 2 && standalone(t, [a]);
      const { canvas, events } = standalone(t, [fixture(block, "b")]);
      if (selector) edit(node(canvas, "b").querySelector(selector), value);
      else canvas._editor.commands.insertContent("latest");
      assert.equal(canvas.undo(), true);
      assert.equal(canvas.flushPendingChanges(), false);
      assert.deepEqual(events, []);
      assert.equal(canvas.redo(), true);
      assert.equal(canvas.flushPendingChanges(), true);
      assert.equal(canvas.flushPendingChanges(), false);
      t.mock.timers.tick(700);
      assert.deepEqual(events.flatMap(e => e.ops.map(op => op.id)), ["b"]);
      if (other) assert.deepEqual(other.events, []);
    });
  }

  for (const type of ["code", "field-string"]) {
    test(`Keep mine / ${count} / ${type}`, async t => {
      const before = { ...a, type };
      const latest = { ...accepted, type };
      const runsOf = block => count === 1 ? [[block]] : [[block], [code("other", "untouched")]];
      const { first, main, requests, runs, settle } = await review(t, runsOf(before), runsOf(latest));
      main.querySelector('[data-action="keep"]').click();
      assert.equal(requests.length, 1);
      const retry = requests.shift();
      assert.equal(String(retry.payload.if_rev), "8");
      assert.deepEqual(retry.payload.ops, [patch("a", "review")]);
      edit(node(first, "a").querySelector("textarea, .bp-canvas-field-control"), "later");
      settle();
      runs[0].handlers.get("bp:canvas-update")({ rev: 8, runs: [{ run_id: "run-0", blocks: [latest] }] });
      retry.resolve({ saved: true, request_id: retry.payload.request_id, rev: 9 });
      await new Promise(resolve => setImmediate(resolve));
      settle();
      assert.equal(node(first, "a").querySelector("textarea, .bp-canvas-field-control").value, "later");
      assert.deepEqual(requests.map(r => r.payload.ops), [[patch("a", "later")]]);
    });
  }
}

for (const behind of [false, true]) {
  for (const kind of ["code", "prose"]) {
    test(`editable off / ${kind} / behind save ${behind}`, t => {
      t.mock.timers.enable({ apis: ["setTimeout"] });
      const { canvas, events } = standalone(t, [kind === "code" ? a : paragraph("a", "before")]);
      const write = value => kind === "code" ? type(canvas, "a", value) : canvas._editor.commands.insertContent(value);
      canvas.acknowledgedSaves = true;
      if (behind) {
        write("first");
        canvas.flushPendingChanges();
      }
      write("latest");
      if (behind) canvas.flushPendingChanges();
      canvas.setAttribute("editable", "false");
      if (behind) canvas.acknowledgeOps(events.shift().seq, true);
      assert.equal(canvas.flushPendingChanges(), false);
      t.mock.timers.tick(700);
      assert.deepEqual(events, []);
      assert.equal(canvas.hasPendingChanges(), true);
      canvas.setAttribute("editable", "true");
      assert.equal(events.length, 1);
      assert.match(JSON.stringify(events[0].ops), /latest/);
      assert.equal(canvas.acknowledgeOps(events[0].seq, true), true);
      assert.equal(canvas.hasPendingChanges(), false);
    });
  }
}

for (const count of [1, 2]) {
  for (const field of [false, true]) {
    test(`seed reset / ${count} / field ${field}`, t => {
      t.mock.timers.enable({ apis: ["setTimeout"] });
      const id = "synth-body-p-3";
      const initial = { ...code(id, "X"), type: field ? "field-string" : "code" };
      const { canvas, events } = standalone(t, [initial]);
      const other = count === 2 && standalone(t, [initial]);
      canvas.acknowledgedSaves = true;
      const input = node(canvas, id).querySelector("textarea, .bp-canvas-field-control");
      edit(input, "sent");
      canvas.flushPendingChanges();
      edit(input, "unsent X");
      const seed = canvas.pendingInputScope?.().seed;
      canvas.blocks = [{ ...initial, value: "Y" }];
      input.dispatchEvent(new window.Event("blur"));
      t.mock.timers.tick(900);
      assert.equal(canvas.acknowledgeOps(events[0].seq, true), false);
      assert.equal(canvas.hasPendingChanges(), false);
      assert.equal(canvas.recoverySnapshot().blocks[0].value, "Y");
      assert.equal(events.length, 1);
      assert.ok(canvas.pendingInputScope().parkedSeeds.includes(seed));
      assert.equal(canvas.recoverySnapshot({ seed }).blocks[0].value, "unsent X");
      if (other) assert.equal(other.canvas.recoverySnapshot().blocks[0].value, "X");
      edit(node(canvas, id).querySelector("textarea, .bp-canvas-field-control"), "Y edit");
      canvas.flushPendingChanges();
      assert.ok(events[1].seq > events[0].seq);
    });
  }
}
