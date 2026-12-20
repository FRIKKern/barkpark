// task-9b0005a2f59d7690: <bp-paper-canvas> saved over HTTP by a fetch host.
// The host is the one EMBED-CONTRACT.md documents ("Recipe: an HTTP host"),
// extracted from the doc and run as written, so the recipe cannot drift from
// what this test proves. A scripted server stands in for the /ops route:
// it fences on ifRev (412 + details.actual) and applies patch-block ops.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { isDeepStrictEqual } from "node:util";
import { JSDOM } from "jsdom";

const contract = readFileSync(new URL("../EMBED-CONTRACT.md", import.meta.url), "utf8");
const fenced = contract.split("<!-- http-host:begin -->")[1]?.split("<!-- http-host:end -->")[0];
assert.ok(fenced, "EMBED-CONTRACT.md carries the http-host block");
const recipe = fenced.replace(/^\s*```js\s*/, "").replace(/```\s*$/, "");

const dom = new JSDOM("<!doctype html><html><head></head><body></body></html>", {
  pretendToBeVisual: true,
  url: "http://localhost/",
});
const { window } = dom;
for (const name of [
  "customElements", "CustomEvent", "document", "DOMParser", "Element", "Event",
  "EventTarget", "HTMLElement", "KeyboardEvent", "MutationObserver", "Node",
  "NodeFilter", "Selection", "Text",
]) {
  globalThis[name] = window[name];
}
globalThis.window = window;
Object.defineProperty(globalThis, "navigator", { configurable: true, value: window.navigator });
globalThis.getComputedStyle = window.getComputedStyle.bind(window);
globalThis.requestAnimationFrame = window.requestAnimationFrame.bind(window);
globalThis.cancelAnimationFrame = window.cancelAnimationFrame.bind(window);
globalThis.CSS ||= { escape: (value) => String(value) };
window.BP_PAPER_EDITOR_NO_INJECT = true;
window.Range.prototype.getClientRects ||= () => [];
window.Range.prototype.getBoundingClientRect ||= () => ({ top: 0, left: 0, right: 0, bottom: 0, width: 0, height: 0 });

await import("./index.js");
await import("./canvas/index.js");

const para = (id, text) => ({ id, type: "paragraph", content: [{ type: "text", value: text }] });
const textOf = (block) => (block.content || []).map((n) => n.value).join("");

async function withHost(firstText, exercise, { defaultPrompts = false, field = false } = {}) {
  // The scripted server: one document, a rev counter, patch-block applied in place.
  const server = { n: 1, blocks: [para("p-1", firstText), para("p-2", "Other")] };
  const published = structuredClone(server.blocks);
  const rev = () => `r${server.n}`;
  const posts = [];
  const reads = [];
  const json = (status, body) => ({ ok: status < 400, status, json: async () => body });
  const fetch = async (url, init = {}) => {
    if (init.method === "POST") {
      const body = JSON.parse(init.body);
      posts.push(body);
      if (server.beforePost) {
        const response = server.beforePost(json);
        if (response) return response;
      }
      if (body.ifRev !== rev()) {
        return json(412, { error: { code: "precondition_failed", details: { expected: body.ifRev, actual: rev() } } });
      }
      const before = server.blocks;
      for (const op of body.ops) {
        assert.equal(op.op, "patch-block", "the canvas emits server-shaped ops");
        server.blocks = server.blocks.map((b) => (b.id === op.id ? { ...b, ...op.patch } : b));
      }
      const unchanged = isDeepStrictEqual(before, server.blocks);
      if (!unchanged) server.n += 1;
      const result = field ? { field: "body", blocks: server.blocks } : { results: body.ops.map(() => ({})) };
      if (unchanged) result.no_op = true;
      return json(200, { result: { ...result, rev: rev() } });
    }
    const readUrl = new URL(url, document.baseURI);
    reads.push(readUrl);
    if (reads.length === 2 && server.echoFailure) {
      if (server.echoFailure === "503") return json(503, {});
      throw new TypeError("Failed to fetch");
    }
    // A bare id names the published row even after a draft exists, unless the
    // reader requests drafts. A stored rich-text field wraps its blocks.
    const draft = server.n > 1 && readUrl.searchParams.get("perspective") === "drafts";
    const blocks = structuredClone(draft ? server.blocks : published);
    const content = field ? { body: { blocks, html: "<p>…</p>" } } : { blocks };
    const result = { _id: draft ? "drafts.article-1" : "article-1", _rev: draft ? rev() : "r1", ...content };
    return json(200, { result });
  };
  const connectCanvasOverHttp = new Function("fetch", `${recipe}\nreturn connectCanvasOverHttp;`)(fetch);

  const canvas = document.createElement("bp-paper-canvas");
  const errors = [];
  const rebases = [];
  const rebaseSafe = canvas.rebaseSafe.bind(canvas);
  canvas.rebaseSafe = (seq, blocks) => {
    const safe = rebaseSafe(seq, blocks);
    rebases.push({ seq, safe });
    return safe;
  };
  const docUrl = "/w/acme/p/site/v1/data/doc/production/article/article-1";
  const disconnect = await connectCanvasOverHttp(canvas, {
    opsUrl: docUrl + (field ? "/fields/body/ops" : "/ops"),
    readUrl: docUrl,
    readBlocks: (doc) => field ? doc.body : doc.blocks,
    headers: { authorization: "Bearer test" },
    onError: defaultPrompts ? undefined : (e) => errors.push(e),
  });
  assert.equal(reads.length, 1, "seed from a single document GET");
  assert.equal(reads[0].searchParams.get("perspective"), "drafts", "seed prefers a draft");
  reads.length = 0; // The scenarios count reads after the seed.
  document.body.appendChild(canvas);
  const settle = () => new Promise((resolve) => setTimeout(resolve, 30));
  const typeInFirst = (text) => {
    const { state } = canvas._editor;
    // The end of p-1's text: the first node's content size + 1 (its opening).
    const end = state.doc.firstChild.content.size + 1;
    canvas._editor.commands.focus();
    canvas._editor.view.dispatch(state.tr.insertText(text, end));
  };
  const liveTexts = () => canvas._editor.getJSON().content.map((n) => (n.content || []).map((c) => c.text).join(""));

  try {
    await new Promise((resolve) => setTimeout(resolve, 350));
    assert.equal(canvas.acknowledgedSaves, true, "the host turns on acknowledged saves");

    await exercise({ fetch, canvas, server, posts, reads, errors, rebases, typeInFirst, liveTexts, settle });
  } finally {
    disconnect();
    canvas.remove();
  }
}

await withHost("Meet", async ({ fetch, server }) => {
  const ops = [{ op: "patch-block", id: "p-1", patch: { content: para("p-1", "Meet").content } }];
  const response = await fetch("/ops", { method: "POST", body: JSON.stringify({ ops, ifRev: "r1" }) });
  assert.equal(server.n, 1, "ordinary identical content keeps r1");
  const { result } = await response.json();
  assert.equal(result.no_op, true);
  assert.equal(result.rev, "r1");
  console.log("ok canvas http host: ordinary identical content returns no_op at r1");
});

for (const field of [false, true]) {
  await withHost("Meet", async ({ canvas, posts, errors, liveTexts, typeInFirst, settle }) => {
    typeInFirst(" today");
    canvas.flushPendingChanges();
    await settle();
    assert.deepEqual(errors, [], "the first draft echo supplies a block array");
    assert.equal(canvas.hasPendingChanges(), false);
    assert.equal(liveTexts()[0], "Meet today");
    typeInFirst(" at noon");
    canvas.flushPendingChanges();
    await settle();
    assert.deepEqual(posts.map((post) => post.ifRev), ["r1", "r2"], "the next save uses the draft receipt revision");
    assert.deepEqual(errors, []);
    assert.equal(canvas.hasPendingChanges(), false);
    console.log("ok canvas http host: first draft echo and next save for " + (field ? "body" : "document"));
  }, { field });
}

await withHost("Meet", async ({ canvas, server, posts, reads, errors, rebases, typeInFirst, liveTexts, settle }) => {
  server.blocks[0] = para("p-1", "Meet at dawn");
  server.n += 1;
  typeInFirst(" at noon");
  canvas.flushPendingChanges();
  await settle();

  assert.deepEqual([textOf(server.blocks[0]), server.n], ["Meet at dawn", 2]);
  assert.deepEqual(posts.map((post) => post.ifRev), ["r1"], "no retry on overlap");
  assert.equal(reads.length, 1);
  assert.deepEqual(rebases, [{ seq: 1, safe: false }]);
  assert.equal(errors.length, 1);
  assert.equal(errors[0].code, "conflict");
  assert.equal(errors[0].rev, "r2");
  assert.equal(textOf(errors[0].serverBlocks[0]), "Meet at dawn");
  assert.equal(liveTexts()[0], "Meet at noon");
  assert.equal(canvas.hasPendingChanges(), true, "the draft is still unsaved");

  typeInFirst(" instead");
  canvas.flushPendingChanges();
  await settle();
  assert.equal(liveTexts()[0], "Meet at noon instead");
  assert.equal(posts.length, 1, "typing cannot retry a conflict");
  console.log("ok canvas http host: conflict kept Meet at dawn at r2 and Meet at noon as a draft");
});

async function queuedConflict(echoFailure, { canvas, server, posts, reads, errors, rebases, typeInFirst, liveTexts, settle }) {
  server.echoFailure = echoFailure;
  const acknowledgements = [];
  const acknowledge = canvas.acknowledgeOps.bind(canvas);
  canvas.acknowledgeOps = (seq, saved) => {
    acknowledgements.push({ seq, saved });
    return acknowledge(seq, saved);
  };
  server.blocks[1] = para("p-2", "Other at dawn");
  server.n += 1; // r2
  typeInFirst(" today");
  canvas.flushPendingChanges();

  // Type in p-2 before the first batch's safe retry and echo settle.
  const { state } = canvas._editor;
  const end = state.doc.firstChild.nodeSize + state.doc.child(1).content.size + 1;
  canvas._editor.view.dispatch(state.tr.insertText(" at noon", end));
  canvas.flushPendingChanges();
  await settle();

  assert.deepEqual([textOf(server.blocks[1]), server.n], ["Other at dawn", 3], echoFailure);
  if (echoFailure) {
    assert.equal(reads.length, 2);
    assert.deepEqual(acknowledgements, [], "a failed echo cannot release the queue");
    assert.equal(canvas.hasPendingChanges(), true);
    assert.deepEqual(liveTexts(), ["Meet today", "Other at noon"]);
    assert.equal(errors.length, 1);
    const failure = errors.shift();
    assert.equal(failure.code, "echo_unavailable");
    await Promise.all([failure.retryRead(), failure.retryRead()]);
    assert.equal(reads.length, 3, "retry only the GET");
    assert.deepEqual([textOf(server.blocks[1]), server.n], ["Other at dawn", 3]);
  }
  assert.deepEqual(acknowledgements, [{ seq: 1, saved: true }]);
  assert.equal(textOf(server.blocks[0]), "Meet today", "the first batch saved");
  assert.deepEqual(posts.map((post) => post.ifRev), ["r1", "r2"], "no POST for the queued conflict");
  assert.deepEqual(rebases, [{ seq: 1, safe: true }, { seq: 2, safe: false }]);
  assert.equal(errors.length, 1);
  assert.equal(errors[0].code, "conflict");
  assert.equal(errors[0].rev, "r3");
  assert.equal(textOf(errors[0].serverBlocks[1]), "Other at dawn");
  assert.deepEqual(liveTexts(), ["Meet today", "Other at noon"]);
  assert.equal(canvas.hasPendingChanges(), true, "the queued edit remains a draft");
  const suffix = echoFailure ? ` after ${echoFailure}` : "";
  console.log("ok canvas http host: queued conflict kept Other at dawn at r3 and Other at noon as a draft" + suffix);
}

for (const failure of [null, "503", "rejected fetch"]) {
  await withHost("Meet", (host) => queuedConflict(failure, host));
}

await withHost("Meet", async ({ canvas, server, posts, errors, rebases, typeInFirst, settle }) => {
  server.echoFailure = "503";
  server.blocks[1] = para("p-2", "Other at dawn");
  server.n += 1;
  typeInFirst(" today");
  canvas.flushPendingChanges();
  typeInFirst(" at noon");
  canvas.flushPendingChanges();
  await settle();
  assert.deepEqual(posts.map((post) => post.ifRev), ["r1", "r2"]);
  assert.equal(errors[0].code, "echo_unavailable");

  // Another writer saves while the host is paused. The queued edit to p-1
  // has no conflictBlocks, but still needs checking against the fresh read.
  server.blocks[1] = para("p-2", "Other at dusk");
  server.n += 1; // r4
  await errors.shift().retryRead();
  await settle();
  assert.deepEqual(rebases, [{ seq: 1, safe: true }, { seq: 2, safe: true }]);
  assert.deepEqual(posts.map((post) => post.ifRev), ["r1", "r2", "r4"]);
  assert.deepEqual(server.blocks.map(textOf), ["Meet today at noon", "Other at dusk"]);
  assert.equal(canvas.hasPendingChanges(), false);
  assert.deepEqual(errors, []);
  console.log("ok canvas http host: safe queued edit resumed on the recovered revision");
});

await withHost("Meet", async ({ canvas, server, posts, typeInFirst, liveTexts, settle }) => {
  const prompts = [];
  const { confirm, alert } = window;
  window.confirm = (message) => { prompts.push(message); return true; };
  window.alert = (message) => prompts.push(message);
  try {
    server.blocks[1] = para("p-2", "Other at dawn");
    server.n += 1;
    server.echoFailure = "503";
    server.beforePost = (json) => posts.length === 3 && json(503, {});
    typeInFirst(" today");
    canvas.flushPendingChanges();
    typeInFirst(" at noon");
    canvas.flushPendingChanges();
    await settle();
    assert.deepEqual(posts.map((post) => post.ifRev), ["r1", "r2", "r3"]);
    assert.equal(server.n, 3);
    assert.match(prompts[0], /Retry the read/);

    canvas._editor.commands.blur();
    await settle();
    assert.equal(liveTexts()[0], "Meet today at noon", "blur must preserve the refused draft");
    assert.match(prompts[1], /Save unconfirmed/);
    assert.equal(canvas.hasPendingChanges(), true);

    typeInFirst(" more");
    canvas.flushPendingChanges();
    assert.equal(posts.length, 3, "later typing waits for the refused batch");
    const retry = canvas.nextElementSibling;
    assert.equal(retry?.textContent, "Retry save");
    retry.click();
    await settle();
    assert.deepEqual(posts.map((post) => post.ifRev), ["r1", "r2", "r3", "r3"]);
    assert.equal(textOf(posts[3].ops[0].patch), "Meet today at noon more", "retry the current draft");
    assert.deepEqual(server.blocks.map(textOf), ["Meet today at noon more", "Other at dawn"]);
    assert.equal(canvas.hasPendingChanges(), false);
    console.log("ok canvas http host: queued POST 503 after echo recovery kept Meet today at noon more across blur");
  } finally {
    window.confirm = confirm;
    window.alert = alert;
  }
}, { defaultPrompts: true });

await withHost("Meet", async ({ canvas, server, posts, errors, typeInFirst, liveTexts, settle }) => {
  const postedText = (post) => textOf(post.ops[0].patch);
  server.beforePost = (json) => postedText(posts.at(-1)).includes("25:00") && json(422, {});
  typeInFirst(" at 25:00");
  canvas.flushPendingChanges();
  await settle();
  assert.equal(server.n, 1);
  assert.equal(errors.length, 1);
  const refusal = errors.shift();
  assert.equal(refusal.code, "save_unconfirmed");
  assert.equal(canvas.hasPendingChanges(), true);

  const { state } = canvas._editor;
  const end = state.doc.firstChild.content.size + 1;
  canvas._editor.view.dispatch(state.tr.insertText("12:00", end - 5, end));
  canvas.flushPendingChanges();
  assert.equal(liveTexts()[0], "Meet at 12:00");
  assert.equal(posts.length, 1, "the correction waits for Retry save");
  refusal.retrySave();
  await settle();
  assert.deepEqual(posts.map(postedText), ["Meet at 25:00", "Meet at 12:00"]);
  assert.equal(textOf(server.blocks[0]), "Meet at 12:00");
  assert.equal(server.n, 2);
  assert.equal(canvas.hasPendingChanges(), false);
  assert.deepEqual(errors, []);
  console.log("ok canvas http host: Retry save after 422 sent the corrected text once");
});

await withHost("Before", async ({ canvas, server, posts, reads, errors, rebases, typeInFirst, liveTexts, settle }) => {
  // 1. A batch goes out as {ops, ifRev}, fenced on the rev the host was given.
  typeInFirst(" one");
  assert.equal(canvas.flushPendingChanges(), true);
  await settle();
  assert.equal(posts.length, 1);
  assert.deepEqual(Object.keys(posts[0]).sort(), ["ifRev", "ops"]);
  assert.equal(posts[0].ifRev, "r1");
  assert.equal(canvas.hasPendingChanges(), false, "the 200 acknowledged the batch");
  assert.equal(reads.length, 1, "the saved document is read back as the canvas's own echo");

  // 2. The echo's _rev becomes the next ifRev.
  typeInFirst(" two");
  canvas.flushPendingChanges();
  await settle();
  assert.equal(posts[1].ifRev, "r2", "the echo's rev fences the next batch");
  assert.equal(textOf(server.blocks[0]), "Before one two");

  // 3. Another writer edits p-2. Check the newer blocks before retrying p-1.
  server.blocks = server.blocks.map((b) => (b.id === "p-2" ? para("p-2", "Other, edited elsewhere") : b));
  server.n += 1; // r4
  typeInFirst(" three");
  canvas._editor.commands.blur();
  canvas.flushPendingChanges();
  await settle();
  assert.equal(posts[2].ifRev, "r3", "the stale batch went out on the rev the host held");
  assert.deepEqual(rebases, [{ seq: 3, safe: true }]);
  assert.equal(posts[3].ifRev, "r4", "the retry uses the checked revision");
  assert.deepEqual(posts[3].ops, posts[2].ops, "the same batch, unchanged");
  assert.equal(reads.length, 4, "three save echoes and one rebase check");
  assert.deepEqual(server.blocks.map(textOf), ["Before one two three", "Other, edited elsewhere"]);
  assert.deepEqual(liveTexts(), ["Before one two three", "Other, edited elsewhere"], "both writers' changes are on screen");
  assert.equal(canvas.hasPendingChanges(), false);

  // 4. And the fence keeps up: the next batch rides the re-read rev.
  typeInFirst(" four");
  canvas.flushPendingChanges();
  await settle();
  assert.equal(posts[4].ifRev, "r5");
  assert.equal(textOf(server.blocks[0]), "Before one two three four");
  assert.deepEqual(errors, []);

  // 5. A third writer saves after the server has answered 412 but before
  //    the host reads the document. Only the checked revision can be used.
  server.blocks[1] = para("p-2", "Second writer");
  server.n += 1; // r7
  typeInFirst(" five");
  canvas._editor.commands.blur();
  canvas.flushPendingChanges();
  assert.equal(posts.at(-1).ifRev, "r6");
  server.blocks[1] = para("p-2", "Third writer");
  server.n += 1; // r8
  await settle();
  assert.deepEqual(posts.slice(5).map((post) => post.ifRev), ["r6", "r8"]);
  assert.deepEqual(rebases.at(-1), { seq: 5, safe: true });
  assert.deepEqual(liveTexts(), ["Before one two three four five", "Third writer"]);
  assert.deepEqual(server.blocks.map(textOf), liveTexts());
  assert.equal(canvas.hasPendingChanges(), false);
  assert.deepEqual(errors, []);

  console.log("ok canvas http host: safe retries used the checked revision and kept both writers' edits");
});

// Decision 0025 HTTP matrix. Run the documented recipe through a real 412,
// including a second writer arriving between two otherwise safe requests.
async function race(scenario) {
  const run = document.createElement("bp-paper-canvas");
  const id = "synth-body-p-3";
  const requests = [], errors = [], receipts = [], echoes = [], checks = [];
  for (const [method, list] of [["acknowledgeOps", receipts], ["applyServerBlocks", echoes], ["rebaseSafe", checks]]) {
    const original = run[method].bind(run);
    run[method] = (...args) => { list.push(args); return original(...args); };
  }
  const tick = () => new Promise(resolve => setImmediate(resolve));
  let release;
  const pause = () => new Promise(resolve => { release = resolve; });
  const json = (status, body) => ({ ok: status === 200, status, json: async () => body });
  let reads = 0;
  const server = async (url, init) => {
    if (init.method !== "POST") {
      // Keep the seed GET separate from the 412 and echo read counts.
      if (!requests.length) return json(200, { result: { _rev: "r1", blocks: [para(id, "X")] } });
      reads++;
      if (scenario === "retry-overlap" && reads === 1) return json(503, {});
      const echo = requests.length === 2 && !["late-overlap", "refuse"].includes(scenario);
      if (!echo && scenario === "switch-rebase") await pause();
      if (echo && ["switch-read", "type-read", "retire-read"].includes(scenario)) await pause();
      const overlap = reads === 2 && ["late-overlap", "retry-overlap"].includes(scenario);
      const text = echo ? "X local" : overlap ? "Remote" : "X";
      return json(200, { result: { _rev: "r" + (reads + 2), blocks: [para(id, text)] } });
    }
    requests.push(JSON.parse(init.body));
    if (scenario === "switch-post") await pause();
    if (requests.length === 1 || ["late-overlap", "refuse"].includes(scenario)) {
      return json(412, { error: { details: { actual: "r2" } } });
    }
    return { status: 200, json: async () => {
      if (scenario === "switch-json") await pause();
      return { result: { rev: "r4" } };
    } };
  };
  const attach = new Function("fetch", `${recipe}\nreturn connectCanvasOverHttp;`)(server);
  const connecting = attach(run, { opsUrl: "/ops", readUrl: "/doc", readBlocks: doc => doc.blocks,
    onError: error => errors.push(error) });
  if (scenario === "switch-seed") {
    run.blocks = [para(id, "Y")];
    await assert.rejects(connecting, /Canvas changed while loading/);
    assert.equal(textOf(run.blocks[0]), "Y");
    assert.deepEqual(requests, []);
    return;
  }
  const disconnect = await connecting;
  document.body.appendChild(run);
  try {
    const write = text => run._editor.view.dispatch(run._editor.state.tr.insertText(text, 2));
    write(" local");
    assert.equal(run.flushPendingChanges(), true);
    await tick();
    const scope = run.pendingInputScope();
    if (scenario.startsWith("switch-") || scenario === "retire-read") {
      const switched = scenario.startsWith("switch-");
      if (switched) run.blocks = [para(id, "Y")];
      else assert.equal(run.identifyOpsRequest(scope.seq, "replacement", scope.requestId), true);
      const before = [requests.length, reads, checks.length];
      release();
      await tick();
      assert.deepEqual([requests.length, reads, checks.length], before);
      assert.deepEqual(errors, []);
      assert.deepEqual(receipts, []);
      assert.deepEqual(echoes, []);
      if (switched) {
        assert.equal(textOf(run.recoverySnapshot().blocks[0]), "Y");
        assert.equal(textOf(run.recoverySnapshot({ seed: scope.seed }).blocks[0]), "X local");
      } else assert.equal(run.hasPendingChanges(), true);
      return;
    }
    if (scenario === "retry-overlap") {
      assert.equal(errors[0].code, "save_unconfirmed");
      write(" newer");
      errors.shift().retrySave();
      await tick();
    }
    const expected = scenario === "refuse" ? ["r1", "r3", "r4", "r5"] :
      scenario === "retry-overlap" ? ["r1"] : ["r1", "r3"];
    assert.deepEqual(requests.map(item => item.ifRev), expected);
    for (const body of requests) assert.deepEqual(body.ops, requests[0].ops);
    if (["late-overlap", "retry-overlap", "refuse"].includes(scenario)) {
      assert.equal(errors.length, 1);
      assert.equal(errors[0].code, scenario === "refuse" ? "save_unconfirmed" : "conflict");
      assert.equal(checks.length, scenario === "refuse" ? 4 : scenario === "retry-overlap" ? 1 : 2);
      assert.deepEqual(receipts, []);
      assert.deepEqual(echoes, []);
      assert.equal(run.hasPendingChanges(), true);
      assert.equal(textOf(run.recoverySnapshot().blocks[0]), scenario === "retry-overlap" ? "X newer local" : "X local");
      return;
    }
    if (scenario === "type-read") {
      assert.equal(run.applyServerBlocksIfIdle([para(id, "deferred live")]), false);
      write(" newer");
      release();
      await tick();
      assert.equal(textOf(run.recoverySnapshot().blocks[0]), "X newer local");
      assert.equal(run.hasPendingChanges(), true);
    }
    assert.equal(echoes.length, 1);
    assert.deepEqual(receipts, [[1, true]]);
    assert.deepEqual(errors, []);
  } finally {
    disconnect();
    run.remove();
  }
}
for (const scenario of ["late-overlap", "retry-overlap", "switch-seed", "switch-post", "switch-rebase", "switch-json",
  "switch-read", "retire-read", "type-read", "refuse"]) {
  await race(scenario);
  console.log("ok HTTP 412", scenario);
}

for (const kind of ["retrySave", "retryRead"]) {
  await withHost("Before", async ({ canvas, server, posts, reads, errors, typeInFirst, settle }) => {
    if (kind === "retrySave") server.beforePost = json => json(503, {});
    else {
      server.n++;
      server.echoFailure = "503"; // first GET checks the 412, second GET is the echo
    }
    typeInFirst(" local");
    canvas.flushPendingChanges();
    await settle();
    assert.equal(errors.length, 1);
    const retry = errors.shift()[kind];
    const scope = canvas.pendingInputScope();
    assert.equal(canvas.identifyOpsRequest(scope.seq, "replacement", scope.requestId), true);
    const before = [posts.length, reads.length];
    await retry();
    await settle();
    assert.deepEqual([posts.length, reads.length], before);
    assert.equal(canvas.pendingInputScope().requestId, "replacement");
    assert.equal(canvas.hasPendingChanges(), true);
    assert.deepEqual(errors, []);
    console.log("ok HTTP 412 stale", kind);
  });
}
