// Run the Studio conflict coordinator and both canvas hooks. Only the transport
// is simulated. A refused save opens review while another edit is still private.
import assert from "node:assert/strict";
import { paperHookSource } from "./paper-hook-source.mjs";
import { after, test } from "node:test";
import vm from "node:vm";
import { window, decorateLastUntilRemoval, paragraph, replay, sorted } from "../paper-editor/src/canvas/source-flush-mounted-harness.mjs";
import { docToBlocks } from "../paper-editor/src/canvas/run-convert.js";
import { DEBOUNCE_MS } from "../paper-editor/src/contract.js";

vm.runInNewContext(paperHookSource,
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

async function mountRuns(t, initial) {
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
  return { first, second, main, runs, requests };
}

async function review(t, initial, latest) {
  const { first, second, main, runs, requests } = await mountRuns(t, initial);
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
  return { first, second, main, runs, refused, choose: () => button.click(), settle, requests };
}

const toc = { type: "toc", numbered: false, items: [{ text: "Research | Development", level: 1 }] };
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
    [{ type: "equation", tex: "x", display: false }, '[data-test-id="paper-equation-tex"]'],
    [{ type: "footnote", notes: [] }, '[data-test-id="paper-footnote-notes"]'],
    [toc, '[data-test-id="paper-toc-items"]'],
    [{ type: "video", src: "/before", loop: false }, '[data-test-id="paper-video-src"]', "/latest"],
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


// Cross the other editable paths on these shapes too. Use the native event
// for each control, including picker detail and the reader paint handshake.
const testId = name => '[data-test-id="paper-' + name + '"]';
const from = type => cases.find(([block]) => block.type === type)[0];
const terminal = { type: "terminal", title: "Shell", footer: "Quit", children: body("output") };
const choices = { type: "field-select", value: "one", options: [
  { value: "one", label: "First" }, { value: "two", label: "Second" },
] };
const cardWithAction = { type: "card", slots: {
  ...from("card").slots, action: [{ type: "action", label: "Read", href: "/before" }],
} };
const painted = { type: "cards", items: [{ id: "item", title: "Title", text: "Body" }] };
const controls = [
  ...cases,
  [{ type: "expandable", summary: "Outer", blocks: [code("child", "inner")] }, ".bp-canvas-code-area"],
  [from("action"), testId("action-label")],
  [from("action"), testId("action-priority"), "primary", "change"],
  [from("diagram"), ".bp-canvas-diagram-caption"],
  [from("diagram"), ".bp-figcaption"],
  [from("image"), ".bp-canvas-image-src", "/latest.png"],
  [from("image"), ".bp-canvas-image-width", "320"],
  [from("note"), testId("note-lead")],
  [{ ...from("note"), lead: "Intro" }, 'b[data-test-id="paper-note-lead"]'],
  [from("card"), testId("card-action-label-create"), "Create", "change"],
  [cardWithAction, testId("card-action-label")],
  [cardWithAction, testId("card-action-href"), "/new", "change"],
  [cardWithAction, testId("card-action-priority"), "primary", "change"],
  [from("card"), testId("card-media-src"), "/image.png", "bp-change"],
  ...["kind", "detail", "files"].map(key => [from("stage"), testId("stage-" + key)]),
  [from("stage"), testId("stage-source"), true, "change"],
  [from("task-list"), ".bp-canvas-tasklist-query", "fresh-team"],
  [from("diff"), '.bp-canvas-technical-meta[aria-label="diff File"]'],
  [from("diff"), '.bp-canvas-technical-meta[aria-label="diff Language"]'],
  [from("filetree"), ".bp-canvas-technical-meta"],
  [from("equation"), testId("equation-display"), true, "change"],
  [toc, testId("toc-numbered"), true, "change"],
  [from("video"), testId("video-loop"), true, "change"],
  [from("video"), testId("video-poster"), "/poster.jpg"],
  [terminal, ".bp-canvas-term__title-input"],
  [terminal, ".bp-canvas-term__foot-input"],
  ...["string", "slug", "text"].map(type => [from("field-" + type), ".bp-canvas-field-label"]),
  ...["reference", "image"].map(type => [
    from("field-" + type), testId("field-field-" + type), type === "reference" ? "doc-2" : "/asset.png", "bp-change",
  ]),
  ...[["boolean", true], ["color", "#112233"], ["number", "12"], ["datetime", "2026-08-01T10:00"]]
    .map(([kind, value]) => [from("field-" + kind), testId("field-field-" + kind), value, "change"]),
  [choices, testId("field-field-select"), "two", "change"],
  ...["value", "label"].map(part => [choices, '[data-option-part="' + part + '"]', "third", "change"]),
  ...["min", "max", "step", "unit"].map(key => [
    from("field-number"), testId("field-setting-" + key), key === "unit" ? "kg" : "4", "change",
  ]),
  ...["title", "body"].map(key => [painted, testId("inline-card-" + key), "Painted", "paint"]),
  [{ type: "section", title: "Outer", blocks: [code("child", "inner")] }, ".bp-canvas-code-area"],
  [{ type: "section", title: "Outer", blocks: [code("child", "inner")] }, ".bp-canvas-code-lang"],
  [{ type: "section", title: "Outer", blocks: [{ ...from("field-string"), id: "child" }] }, ".bp-canvas-field-control"],
];
function enter(root, selector, value, event = "input", block) {
  if (event === "paint") {
    const hole = root.querySelector("[data-bp-fleet-body]");
    const html = '<div class="bp-cards"><div class="bp-card"><div class="bp-card__t">Title</div><div class="bp-card__d">Body</div></div></div>';
    if (hole.dispatchEvent(new CustomEvent("bp-fleet-paint", { detail: { html, sourceBlock: block }, cancelable: true }))) {
      hole.innerHTML = html;
    }
    event = "input";
  }
  const control = root.querySelector(selector);
  assert.ok(control, "mounted " + selector);
  if (event === "bp-change") control.dispatchEvent(new CustomEvent(event, { detail: { value }, bubbles: true }));
  else if (event === "change") {
    if (control.type === "checkbox") control.checked = value;
    else control.value = value;
    control.dispatchEvent(new window.Event(event, { bubbles: true }));
  } else edit(control, value);
}
function childControl(block, selector) {
  return block.type === "section" && selector !== testId("section-title") ||
    block.type === "expandable" && selector === ".bp-canvas-code-area";
}

function companion(b, selector) {
  if (b.type === "expandable" && childControl(b, selector)) return { summary: "Fresh" };
  if (b.type === "action") return selector.includes("label") ? { href: "/fresh" } : { label: "Fresh" };
  if (b.type === "diagram") return selector.includes("area") ? { caption: "Fresh" } : { source: "A-->D" };
  if (b.type === "image") return selector.includes("src") ? { alt: "Fresh" } : { src: "/fresh.png" };
  if (b.type === "stage") return selector.includes("title") ? { kind: "fresh" } : { title: "Fresh" };
  if (b.type === "task-list") return selector.includes("query") ? { title: "Fresh" } : { query: { label: "fresh" } };
  if (b.type === "video") return selector.includes("src") ? { poster: "/fresh.png" } : { src: "/fresh" };
  if (b.type === "field-string") return selector.includes("label") ? { value: "Fresh" } : { label: "Fresh" };
  if (b.type === "terminal") return selector.includes("title") ? { footer: "Fresh" } : { title: "Fresh" };
  if (b.type === "section" && !selector.includes("section-title")) return { title: "Fresh" };
  return {};
}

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
    for (const [block, selector, value = "latest", event] of controls) {
      test(`${row} / ${count} / ${block.type} ${selector || "prose"}`, async t => {
        const b = fixture(block, "b");
        const c = fixture(block, "c");
        const added = fixture(block, "new");
        const anchor = count === 1 ? a : code("stand-in", "clean");
        const nextAnchor = { ...anchor, value: "accepted" };
        const language = row === "D1 language";
        const codeEdit = block.type === "code";
        const fresh = codeEdit
          ? language ? { ...b, value: "fresh body" } : { ...b, lang: "fresh" }
          : { ...b, ...companion(b, selector) };
        const start = row === "D2" ? [anchor, c, b] : [b, anchor];
        const next = row === "D2" ? [nextAnchor, fresh]
          : row === "choose-only-A" ? [fresh, nextAnchor] : [added, fresh, nextAnchor];
        const { first, second, choose, settle, runs } = await review(t,
          count === 1 ? [start] : [[a], start], count === 1 ? [next] : [[accepted], next]);
        const canvas = second || first;
        canvas.liveRemote = true;
        const events = [];
        for (const run of runs) run.canvas.addEventListener("bp-canvas-ops", e => events.push(e.detail));
        if (row === "D2") decorateLastUntilRemoval(canvas);
        const old = node(canvas, "b");
        const target = codeEdit && language ? ".bp-canvas-code-lang" : selector;
        enter(old, target, value, event, b);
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
        const nested = childControl(b, selector);
        assert.deepEqual(ops.map(op => op.id ?? op.block?.id), [nested ? "b-child" : "b"], "B alone emits once");
        assert.deepEqual(probes, [true, true]);
        assert.equal(area(first, "a").value, "accepted");
        if (row === "D2") assert.ok(detached, "B view destroyed");
        if (next[0] === added) assert.ok(reused, "old B view reused for new");
        const folded = structuredClone(next);
        replay(nested ? folded.find(block => block.id === "b").blocks : folded, ops[0]);
        const after = folded.find(item => item.id === "b");
        if (codeEdit) {
          assert.equal(after.lang, language ? value : "fresh");
          assert.equal(after.value, language ? "fresh body" : value);
        }
        assert.notDeepEqual(after, fresh);
        if (!codeEdit) for (const [key, expected] of Object.entries(companion(b, selector))) {
          assert.deepEqual(after[key], expected, "fresh companion " + key);
        }
        const recovery = canvas.recoverySnapshot().blocks;
        const projected = canvas._editor.schema.nodeFromJSON(canvas._rt(folded)).toJSON();
        assert.deepEqual(sorted(recovery), sorted(docToBlocks(canvas._normalizedDoc(projected))),
          "replay reconstructs recovery");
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
  canvas.dataset.dataset = "fixture";
  canvas.blocks = blocks;
  const events = [];
  canvas.addEventListener("bp-canvas-ops", e => events.push(e.detail));
  document.body.appendChild(canvas);
  t.after(() => canvas.remove());
  return { canvas, events };
}

for (const count of [1, 2]) {
  for (const [block, selector, value = "latest", event] of [...controls, [paragraph("p", "text")]]) {
    test(`undo redo / ${count} / ${block.type} ${selector || "prose"}`, t => {
      t.mock.timers.enable({ apis: ["setTimeout"] });
      const other = count === 2 && standalone(t, [a]);
      const { canvas, events } = standalone(t, [fixture(block, "b")]);
      if (selector) enter(node(canvas, "b"), selector, value, event, fixture(block, "b"));
      else canvas._editor.commands.insertContent("latest");
      assert.equal(canvas.undo(), true);
      assert.equal(canvas.flushPendingChanges(), false);
      assert.deepEqual(events, []);
      assert.equal(canvas.redo(), true);
      assert.equal(canvas.flushPendingChanges(), true);
      assert.equal(canvas.flushPendingChanges(), false);
      t.mock.timers.tick(700);
      const nested = childControl(block, selector);
      assert.deepEqual(events.flatMap(e => e.ops.map(op => op.id)), [nested ? "b-child" : "b"]);
      if (other) assert.deepEqual(other.events, []);
    });
  }

  for (const type of ["code", "field-string"]) {
    test(`Keep mine / ${count} / ${type}`, async t => {
      const before = { ...a, type };
      const latest = { ...accepted, type };
      const runsOf = block => count === 1 ? [[block]] : [[block], [code("other", "untouched")]];
      const { first, main, requests, runs, refused, settle } = await review(t, runsOf(before), runsOf(latest));
      main.querySelector('[data-action="keep"]').click();
      assert.equal(requests.length, 1);
      const retry = requests.shift();
      assert.notEqual(retry.payload.request_id, refused.payload.request_id);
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

for (const count of [1, 2]) {
  for (const [block, selector, value = "latest", event] of controls) {
    test(`probe, discard, re-edit, pagehide / ${count} / ${block.type} ${selector}`, t => {
      t.mock.timers.enable({ apis: ["setTimeout"] });
      const other = count === 2 && standalone(t, [a]);
      const b = fixture(block, "b");
      const { canvas, events } = standalone(t, [b]);
      const write = () => enter(node(canvas, "b"), selector, value, event, b);
      write();
      const before = canvas.recoverySnapshot();
      assert.deepEqual(probe(canvas), [true, true]);
      assert.deepEqual(canvas.recoverySnapshot(), before);
      assert.deepEqual(events, []);
      const { ids, token } = canvas.pendingInputScope();
      const nested = childControl(block, selector);
      assert.deepEqual(ids, [nested ? "b-child" : "b"]);
      assert.equal(canvas.resolveConflictWithServerBlocksV2([b], { token, discardIds: ids }), true);
      t.mock.timers.tick(650);
      assert.deepEqual(events, []);
      assert.deepEqual(probe(canvas), [false, false]);
      write();
      canvas.applyServerBlocks([b]);
      assert.deepEqual(probe(canvas), [true, true]);
      if (count === 1) window.dispatchEvent(new window.Event("pagehide"));
      else assert.equal(canvas.flushPendingChanges(), true);
      t.mock.timers.tick(650);
      assert.equal(canvas.flushPendingChanges(), false);
      assert.equal(canvas.flushPendingChanges(), false);
      assert.deepEqual(events.flatMap(batch => batch.ops.map(op => op.id)), ids);
      assert.deepEqual(canvas.recoverySnapshot().blocks, before.blocks);
      if (other) assert.deepEqual(other.events, []);
    });
  }
}

test("legacy whole-run acceptance, V2 validation, projection-only node flush", t => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const b = { type: "field-string", id: "b", value: "base" };
  const { canvas, events } = standalone(t, [a, b]);
  type(canvas, "a", "one");
  const stale = canvas.pendingInputScope().token;
  type(canvas, "a", "newer");
  type(canvas, "b", "field");
  const { token } = canvas.pendingInputScope();
  const doc = canvas._editor.state;
  for (const choice of [{}, { discardIds: ["a"] }, { token, discardIds: [] },
    { token, discardIds: ["missing"] }, { token: stale, discardIds: ["a"] }]) {
    assert.equal(canvas.resolveConflictWithServerBlocksV2([accepted, b], choice), false);
    assert.equal(canvas._editor.state, doc);
  }
  assert.equal(canvas.resolveConflictWithServerBlocksV2([accepted, accepted], { token, discardIds: ["a"] }), false);
  assert.equal(canvas._editor.state, doc);
  const install = canvas._applyExternalContent;
  canvas._applyExternalContent = function (blocks) { install.call(this, blocks); throw new Error("failed install"); };
  assert.equal(canvas.resolveConflictWithServerBlocksV2([accepted, b], { token, discardIds: ["a"] }), false);
  assert.equal(canvas._editor.state, doc);
  assert.equal(area(canvas, "a").value, "newer");
  assert.equal(area(canvas, "b").value, "field");
  canvas._applyExternalContent = install;
  const project = () => node(canvas, "a").dispatchEvent(new CustomEvent("bp-flush-node"));
  project();
  const projected = canvas._editor.state;
  project();
  assert.equal(canvas._editor.state, projected);
  assert.deepEqual(projected.doc.content.content.map(n => n.attrs.value), ["newer", "field"]);
  assert.deepEqual(events, []);
  canvas.resolveConflictWithServerBlocks([accepted]);
  assert.equal(canvas.hasPendingChanges(), false);
  assert.deepEqual(canvas.recoverySnapshot().blocks, [accepted]);
  t.mock.timers.tick(900);
  assert.deepEqual(events, []);
});

test("same-seed unacknowledged handoff and synchronous re-entry never resend settled IDs", t => {
  const b = code("b", "before");
  const { canvas, events } = standalone(t, [a, b]);
  canvas.addEventListener("bp-canvas-ops", () => {
    type(canvas, "b", "second");
    canvas.flushPendingChanges();
  }, { once: true });
  type(canvas, "a", "first");
  assert.equal(canvas.flushPendingChanges(), true);
  assert.deepEqual(events.map(e => e.ops), [[patch("a", "first")], [patch("b", "second")]]);
  assert.equal(canvas.hasPendingChanges(), false);
  assert.equal(canvas.flushPendingChanges(), false);
});

test("provisional IDs follow a typed insertion and a move before the first stamp", t => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { canvas, events } = standalone(t, [a]);
  const editor = canvas._editor;
  const insert = () => editor.view.dispatch(editor.state.tr.insert(0, editor.schema.nodes.bpCode.create({ value: "" })));
  insert();
  const id = canvas.recoverySnapshot().blocks[0].id;
  assert.ok(id);
  t.mock.timers.tick(80);
  edit(editor.view.nodeDOM(0).querySelector("textarea"), "mine");
  insert();
  const draft = canvas.recoverySnapshot().blocks;
  assert.equal(draft[1].id, id);
  assert.equal(new Set(draft.map(b => b.id)).size, 3);
  t.mock.timers.tick(301);
  assert.equal(editor.state.doc.child(1).attrs.bpId, id);
  const folded = [a];
  for (const op of events.flatMap(batch => batch.ops)) replay(folded, op);
  assert.deepEqual(folded, draft);
  assert.equal(canvas.flushPendingChanges(), false);
});

test("projection failure reports an error and keeps raw input for retry", t => {
  const { canvas, events } = standalone(t, [a]);
  const errors = [];
  canvas.addEventListener("bp-error", e => errors.push(e.detail.code));
  type(canvas, "a", "recover");
  const diff = canvas._ro;
  canvas._ro = () => { throw new Error("synthetic conversion failure"); };
  assert.equal(canvas.flushPendingChanges(), false);
  assert.deepEqual(errors, ["pending_input_projection"]);
  assert.equal(canvas.hasPendingChanges(), true);
  assert.equal(canvas.recoverySnapshot().raw_input[0].value, "recover");
  canvas._ro = diff;
  assert.equal(canvas.flushPendingChanges(), true);
  assert.deepEqual(events[0].ops, [patch("a", "recover")]);
  assert.equal(canvas.hasPendingChanges(), false);
});

for (const count of [1, 2]) {
  test(`mixed refused batch, nested successor and stale echo / ${count}`, t => {
    const other = count === 2 && standalone(t, [a]);
    const b = { type: "section", id: "b", blocks: [code("child", "old")] };
    const { canvas, events } = standalone(t, [a, b]);
    canvas.acknowledgedSaves = true;
    const child = text => edit(node(canvas, "b").querySelector("textarea"), text);
    type(canvas, "a", "refused");
    child("sent");
    canvas.flushPendingChanges();
    const sent = events[0];
    assert.equal(canvas.identifyOpsRequest(sent.seq, "one"), true);
    const review = () => canvas.resolveConflictWithServerBlocksV2([accepted, b],
      { token: canvas.pendingInputScope().token, discardIds: ["a"] });
    assert.equal(review(), false, "unknown outcome cannot be retired");
    child("newer");
    assert.equal(canvas.flushPendingChanges(), false);
    assert.equal(canvas.acknowledgeOps(sent.seq, false), false);
    assert.equal(review(), true);
    assert.deepEqual(events[1].ops, [patch("child", "newer")]);
    assert.equal(canvas.identifyOpsRequest(events[1].seq, "two"), true);
    assert.equal(canvas.acknowledgeOps(sent.seq, true), false);
    canvas.applyServerBlocks([a, b], { mode: "own-stale", requestId: "one" });
    assert.equal(area(canvas, "a").value, "accepted");
    assert.equal(canvas.acknowledgeOps(events[1].seq, true), true);
    assert.equal(canvas.hasPendingChanges(), false);
    assert.equal(canvas.flushPendingChanges(), false);
    assert.equal(events.length, 2);
    if (other) assert.deepEqual(other.events, []);
  });
}

const field = { id: "field", type: "field-string", value: "initial" };
const tick = () => new Promise(resolve => setImmediate(resolve));
const latestButton = main => main.querySelector('[data-bp-paper-conflict] [data-action="latest"]');
for (const count of [1, 2]) {
  for (const reorder of [false, true]) {
    test('refused A, field and prose before choice / ' + count + ' / reorder ' + reorder, async t => {
      const p = paragraph("p", "Base");
      const initial = [field, p];
      const latest = reorder ? [p, field] : initial;
      const split = (first, rest) => count === 1 ? [[first, ...rest]] : [[first], rest];
      const { runs, requests, choose, settle } = await review(t, split(a, initial), split(accepted, latest));
      const canvas = runs.at(-1).canvas;
      type(canvas, field.id, "sibling");
      canvas._editor.view.dispatch(canvas._editor.state.tr.insertText("Edited ", canvas._topLevelPos("p") + 1));
      const coordinator = runs[0].hook._exitCoordinator;
      assert.equal(coordinator.hasUnsaved(), true);
      choose();
      assert.equal(coordinator.hasUnsaved(), true);
      settle();
      canvas.flushPendingChanges();
      assert.equal(requests.length, 1);
      const first = requests.shift();
      assert.deepEqual(first.payload.ops.map(op => op.id).sort(), ["field", "p"]);
      assert.equal(first.payload.ops.find(op => op.id === "field").patch.value, "sibling");
      assert.equal(first.payload.ops.find(op => op.id === "p").patch.content[0].value, "Edited Base");
      if (count === 2) {
        assert.equal(String(first.payload.if_rev), "7");
        first.resolve({ saved: false, request_id: first.payload.request_id, current_rev: 8, conflict: true });
        await tick();
        assert.equal(requests.length, 1, "safe retry at revision 8");
      }
      const last = count === 2 ? requests.shift() : first;
      assert.equal(String(last.payload.if_rev), "8");
      assert.deepEqual(last.payload.ops, first.payload.ops);
      last.resolve({ saved: true, request_id: last.payload.request_id, rev: 9 });
      await tick();
      assert.equal(canvas.hasPendingChanges(), false);
      assert.equal(coordinator.hasUnsaved(), false);
    });
  }

  for (const terminal of [false, true]) {
    test('before first batch / ' + count + ' / terminal ' + terminal, async t => {
      const { main, first, second, runs, requests } = await mountRuns(t, count === 1 ? [[a, field]] : [[a], [field]]);
      t.mock.timers.enable({ apis: ["setTimeout"] });
      const { hook } = runs[0];
      const coordinator = hook._exitCoordinator;
      type(first, "a", "draft");
      if (terminal) {
        main.dataset.paperTerminalBoundary = "true";
        coordinator._setConflict({ current_rev: 8, reload_on_latest: true }, hook.el, main.dataset.paperDocKey);
      } else {
        node(first, "a").dispatchEvent(new CustomEvent("bp-flush-node"));
        const fresh = { ...field, label: "Updated" };
        for (const run of runs) run.handlers.get("bp:canvas-update")({
          rev: 8, runs: (second ? [[accepted], [fresh]] : [[accepted, fresh]]).map((blocks, i) => ({ run_id: "run-" + i, blocks })),
        });
      }
      assert.equal(requests.length, 0);
      assert.ok(latestButton(main), "review before any batch");
      const sibling = second || first;
      type(sibling, field.id, "later");
      latestButton(main).click();
      assert.equal(area(first, "a").value, terminal ? "original" : "accepted");
      assert.equal(area(sibling, field.id).value, "later");
      assert.equal(coordinator.hasUnsaved(), true);
      if (terminal) {
        assert.ok(latestButton(main), "terminal reload needs a separate decision for the sibling");
        assert.equal(requests.length, 0);
        assert.ok(main.querySelector("[data-bp-paper-conflict]").textContent.includes(field.id));
        t.mock.timers.tick(700);
        assert.deepEqual(requests, [], "never send a terminal draft under review");
        let clean = false;
        coordinator._reloadIfClean = () => { clean = !coordinator.hasUnsaved(); };
        latestButton(main).click();
        assert.equal(area(sibling, field.id).value, field.value);
        assert.equal(clean, true, "only the second decision may release reload");
      } else {
        t.mock.timers.tick(700);
        assert.deepEqual(requests.map(r => r.payload.ops), [[patch(field.id, "later")]]);
      }
    });
  }

  for (const block of [a, field]) {
    for (const revert of [true, false]) {
      test('ordinary resync / ' + count + ' / ' + block.type + ' / revert ' + revert, t => {
        t.mock.timers.enable({ apis: ["setTimeout"] });
        const other = count === 2 && standalone(t, [block]);
        const { canvas, events } = standalone(t, [block]);
        const input = area(canvas, block.id);
        input.focus();
        canvas.applyServerBlocks([]);
        type(canvas, block.id, "draft");
        if (revert) type(canvas, block.id, block.value);
        input.blur();
        canvas._flushPendingServerBlocks();
        canvas.flushPendingChanges();
        t.mock.timers.tick(700);
        if (revert) {
          assert.equal(canvas.hasPendingChanges(), false);
          assert.deepEqual(canvas.blocks, []);
          assert.deepEqual(events, []);
        } else {
          assert.deepEqual(events.map(e => e.ops), [[patch(block.id, "draft")]]);
          assert.deepEqual(events[0].conflictBlocks, []);
        }
        if (other) assert.deepEqual(other.events, []);
      });
    }
  }
}

for (const count of [1, 2]) {
  test("D2 divergent B remains under review / " + count, async t => {
    const anchor = count === 1 ? a : code("stand-in", "clean");
    const b = code("b", "before");
    const split = blocks => count === 1 ? [blocks] : [[a], blocks];
    const fresh = [{ ...anchor, value: "accepted" }, code("b", "theirs")];
    const { first, second, main, requests, settle, choose } = await review(t,
      split([anchor, code("c", "remove"), b]), count === 1 ? [fresh] : [[accepted], fresh]);
    const canvas = second || first;
    canvas.liveRemote = true;
    decorateLastUntilRemoval(canvas);
    const before = node(canvas, "b");
    const events = [];
    canvas.addEventListener("bp-canvas-ops", e => events.push(e.detail));
    type(canvas, "b", "mine");
    choose();
    settle();
    assert.equal(before.isConnected, false);
    assert.deepEqual(events.map(e => e.ops), [[patch("b", "mine")]]);
    assert.deepEqual(events[0].conflictBlocks, fresh);
    assert.equal(area(canvas, "b").value, "mine");
    assert.equal(requests.length, 0, "no automatic overwrite");
    assert.ok(latestButton(main), "B needs its own decision");
    latestButton(main).click();
    settle();
    assert.equal(area(canvas, "b").value, "theirs");
    assert.equal(canvas.hasPendingChanges(), false);
    assert.equal(requests.length, 0);
  });
}

test("uncovered control input is recoverable and cannot silently settle", t => {
  const { canvas, events } = standalone(t, [a, field]);
  type(canvas, "a", "first");
  type(canvas, field.id, "second");
  const diff = canvas._ro;
  canvas._ro = (...args) => diff.apply(canvas, args).filter(op => op.id !== field.id);
  assert.equal(canvas.flushPendingChanges(), false);
  assert.equal(events.length, 0);
  assert.equal(canvas.hasPendingChanges(), true);
  assert.equal(canvas.recoverySnapshot().blocks[1].value, "second");
  canvas._ro = diff;
  assert.equal(canvas.flushPendingChanges(), true);
  assert.deepEqual(events[0].ops.map(op => op.id), ["a", field.id]);
  assert.equal(canvas.hasPendingChanges(), false);
});

test("an incomplete diff cannot discard a survivor during choice", t => {
  const { canvas, events } = standalone(t, [a, field]);
  type(canvas, "a", "discard");
  type(canvas, field.id, "survive");
  const choice = { discardIds: ["a"], token: canvas.pendingInputScope().token };
  const diff = canvas._ro;
  canvas._ro = (...args) => diff.apply(canvas, args).filter(op => op.id !== field.id);
  assert.equal(canvas.resolveConflictWithServerBlocksV2([accepted, field], choice), false);
  assert.equal(area(canvas, field.id).value, "survive");
  assert.deepEqual(events, []);
  canvas._ro = diff;
  assert.equal(canvas.resolveConflictWithServerBlocksV2([accepted, field], choice), true);
  assert.deepEqual(events[0].ops, [patch(field.id, "survive")]);
});

test("a title patch alone cannot settle a changed child", t => {
  const parent = { type: "section", title: "Title", id: "b", blocks: [code("child", "before")] };
  const { canvas, events } = standalone(t, [parent]);
  edit(node(canvas, "b").querySelector("textarea"), "survive");
  edit(node(canvas, "b").querySelector('[data-test-id="paper-section-title"]'), "changed");
  const diff = canvas._ro;
  canvas._ro = (...args) => diff.apply(canvas, args).filter(op => op.id !== "child");
  assert.equal(canvas.flushPendingChanges(), false);
  assert.equal(events.length, 0);
  canvas._ro = diff;
  assert.equal(canvas.flushPendingChanges(), true);
  assert.deepEqual(events[0].ops.map(op => op.id).sort(), ["b", "child"]);
});

// The same for each form a code block stores its code in. `drops` leaves out what the diff says about one block, as an
// incomplete diff would. Tabs and steps are sent whole, so there the code goes with them.
const CODE_FORMS = { value: { value: "before" }, code: { code: "before" }, content: { content: [{ type: "text", value: "before" }] }, text: { text: "before" } };
const HOLDERS = {
  "the page": blocks => blocks[0],
  section: blocks => ({ type: "section", id: "b", title: "Title", blocks }),
  expandable: blocks => ({ type: "expandable", id: "b", summary: "Title", blocks }),
};
const WHOLE = {
  tabs: blocks => ({ type: "tabs", id: "b", tabs: [{ id: "t", label: "Title", blocks }] }),
  steps: blocks => ({ type: "steps", id: "b", steps: [{ id: "t", title: "Title", blocks }] }),
};
const drops = (canvas, id) => {
  const diff = canvas._ro;
  canvas._ro = (...args) => diff.apply(canvas, args).filter(op => op.id !== id);
  return () => { canvas._ro = diff; };
};
const codeAt = canvas => {
  let at = null;
  canvas._editor.state.doc.descendants((n, pos) => { if (n.type.name === "bpCode") at = pos; });
  return at;
};
const box = canvas => [...canvas.querySelectorAll("textarea.bp-canvas-code-area")].at(-1);
for (const [form, body] of Object.entries(CODE_FORMS)) {
  const child = { type: "code", id: "child", ...body };
  for (const [name, holder] of Object.entries(HOLDERS)) {
    test(`code left out of a save in ${name} is not settled / ${form}`, t => {
      const { canvas, events } = standalone(t, [a, holder([child])]);
      type(canvas, "a", "beside");
      edit(box(canvas), "survive");
      const whole = drops(canvas, "child");
      assert.equal(canvas.flushPendingChanges(), false);
      assert.equal(events.length, 0);
      assert.equal(canvas.hasPendingChanges(), true);
      whole();
      assert.equal(canvas.flushPendingChanges(), true);
      assert.deepEqual(events[0].ops.map(op => op.id).sort(), ["a", "child"]);
      assert.match(JSON.stringify(events[0].ops), /survive/);
      assert.equal(canvas.hasPendingChanges(), false);
    });
    test(`a change in a code block nobody wrote does not stop the save in ${name} / ${form}`, t => {
      const { canvas, events } = standalone(t, [a, holder([child])]);
      type(canvas, "a", "beside");
      const { tr } = canvas._editor.state;
      const at = codeAt(canvas);
      const behind = form === "text" ? { bpCodeRest: { note: "not here" } } : { text: "not here" };
      canvas._editor.view.dispatch(tr.setNodeMarkup(at, undefined, { ...tr.doc.nodeAt(at).attrs, ...behind }));
      assert.equal(canvas.flushPendingChanges(), true);
      assert.deepEqual(events.map(e => e.ops), [[patch("a", "beside")]]);
      assert.equal(canvas.hasPendingChanges(), false);
    });
  }
  for (const [name, holder] of Object.entries(WHOLE)) {
    test(`code and the label above it are both in the save in ${name} / ${form}`, t => {
      const { canvas, events } = standalone(t, [holder([child])]);
      edit(box(canvas), "survive");
      edit([...canvas.querySelectorAll("input, textarea")].find(el => el.value === "Title"), "changed");
      assert.equal(canvas.flushPendingChanges(), true);
      assert.deepEqual(events[0].ops.map(op => op.id), ["b"]);
      const [row] = events[0].ops[0].patch[name];
      assert.equal(row.label ?? row.title, "changed");
      assert.match(JSON.stringify(row.blocks), /survive/);
      assert.equal(canvas.hasPendingChanges(), false);
    });
  }
}

test("a code form behind the shown one that the author wrote in is not left out either", t => {
  const child = { type: "code", id: "child", value: "shown", code: "before" };
  const { canvas, events } = standalone(t, [a, HOLDERS.section([child])]);
  type(canvas, "a", "beside");
  canvas._editor.view.dispatch(canvas._editor.state.tr.setNodeAttribute(codeAt(canvas), "code", "survive"));
  const whole = drops(canvas, "child");
  assert.equal(canvas.flushPendingChanges(), false);
  assert.equal(events.length, 0);
  whole();
  assert.equal(canvas.flushPendingChanges(), true);
  assert.deepEqual(events[0].ops.find(op => op.id === "child").patch, { code: "survive" });
});

test("a second refusal renews Keep mine review and never retries on its own", async t => {
  const { first, main, requests, runs, refused, settle } = await review(t, [[a]], [[accepted]]);
  main.querySelector('[data-action="keep"]').click();
  const retry = requests.shift();
  assert.notEqual(retry.payload.request_id, refused.payload.request_id);
  const later = code("a", "later server");
  runs[0].handlers.get("bp:canvas-update")({ rev: 9, runs: [{ run_id: "run-0", blocks: [later] }] });
  retry.resolve({ saved: false, request_id: retry.payload.request_id, conflict: true, current_rev: 9 });
  await new Promise(resolve => setImmediate(resolve));
  settle();
  assert.equal(requests.length, 0);
  assert.equal(area(first, "a").value, "review");
  assert.equal(first.hasPendingChanges(), true);
  main.querySelector('[data-bp-paper-conflict] [data-action="latest"]').click();
  settle();
  assert.equal(area(first, "a").value, "later server");
  assert.equal(first.hasPendingChanges(), false);
  assert.equal(requests.length, 0);
});
