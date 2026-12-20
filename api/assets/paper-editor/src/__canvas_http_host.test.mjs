// task-9b0005a2f59d7690: <bp-paper-canvas> saved over HTTP by a fetch host.
// The host is the one EMBED-CONTRACT.md documents ("Recipe: an HTTP host"),
// extracted from the doc and run as written, so the recipe cannot drift from
// what this test proves. A scripted server stands in for the /ops route:
// it fences on ifRev (412 + details.actual) and applies patch-block ops.
import assert from "node:assert/strict";
import { isDeepStrictEqual } from "node:util";
import { readFileSync } from "node:fs";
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

async function withHost(firstText, exercise, { defaultPrompts = false } = {}) {
  // The scripted server: one document, a rev counter, patch-block applied in place.
  const server = { n: 1, blocks: [para("p-1", firstText), para("p-2", "Other")] };
  const rev = () => `r${server.n}`;
  const posts = [];
  const reads = [];
  const json = (status, body) => ({ ok: status < 400, status, json: async () => body });
  server.commit = (body) => {
    if (body.ifRev !== rev()) {
      return json(412, { error: { code: "precondition_failed", details: { expected: body.ifRev, actual: rev() } } });
    }
    const before = server.blocks;
    for (const op of body.ops) {
      assert.equal(op.op, "patch-block", "the canvas emits server-shaped ops");
      server.blocks = server.blocks.map((b) => (b.id === op.id ? { ...b, ...op.patch } : b));
    }
    const unchanged = isDeepStrictEqual(before, server.blocks);
    if (!unchanged || body.fence === true) server.n += 1;
    const result = { results: body.ops.map(() => ({})), rev: rev() };
    if (unchanged) result[body.fence === true ? "fenced" : "no_op"] = true;
    return json(200, { result });
  };
  const fetch = async (url, init = {}) => {
    if (init.method === "POST") {
      const body = JSON.parse(init.body);
      posts.push(body);
      if (server.beforePost) {
        const response = server.beforePost(json);
        if (response) return response;
      }
      const response = server.commit(body);
      if (!response.ok) return response;
      if (server.loseFirstResponse && posts.length === 1) throw new TypeError("Response lost after commit");
      return response;
    }
    reads.push(url);
    if (reads.length === server.failRead) return json(503, {});
    if (reads.length === 2 && server.echoFailure) {
      if (server.echoFailure === "503") return json(503, {});
      throw new TypeError("Failed to fetch");
    }
    return json(200, { result: { _id: "drafts.article-1", _rev: rev(), blocks: server.blocks } });
  };
  const connectCanvasOverHttp = new Function("fetch", `${recipe}\nreturn connectCanvasOverHttp;`)(fetch);

  const canvas = document.createElement("bp-paper-canvas");
  canvas.blocks = structuredClone(server.blocks);
  document.body.appendChild(canvas);
  const errors = [];
  const rebases = [];
  const rebaseSafe = canvas.rebaseSafe.bind(canvas);
  canvas.rebaseSafe = (seq, blocks) => {
    const safe = rebaseSafe(seq, blocks);
    rebases.push({ seq, safe });
    return safe;
  };
  const disconnect = connectCanvasOverHttp(canvas, {
    opsUrl: "/w/acme/p/site/v1/data/doc/production/article/article-1/ops",
    readUrl: "/w/acme/p/site/v1/data/doc/production/article/article-1?perspective=raw",
    readBlocks: (doc) => doc.blocks,
    rev: "r1",
    headers: { authorization: "Bearer test" },
    onError: defaultPrompts ? undefined : (e) => errors.push(e),
  });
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

    await exercise({ canvas, server, posts, reads, errors, rebases, typeInFirst, liveTexts, settle });
  } finally {
    disconnect();
    canvas.remove();
  }
}

await withHost("Meet", async ({ server }) => {
  const ops = [{ op: "patch-block", id: "p-1", patch: { content: para("p-1", "Meet").content } }];
  const response = server.commit({ ops, ifRev: "r1" });
  assert.equal(server.n, 1, "ordinary identical content keeps r1");
  const { result } = await response.json();
  assert.equal(result.no_op, true);
  assert.equal(result.rev, "r1");
  console.log("ok canvas http host: ordinary identical content returns no_op at r1");
});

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

await withHost("Meet", async ({ canvas, server, posts, reads, errors, typeInFirst, liveTexts, settle }) => {
  // The gateway times out before the server finishes the first POST.
  server.beforePost = (json) => posts.length === 1 && json(504, {});
  typeInFirst(" today");
  canvas.flushPendingChanges();
  await settle();
  const { state } = canvas._editor;
  canvas._editor.view.dispatch(state.tr.delete("Meet".length + 1, state.doc.firstChild.content.size + 1));
  canvas.flushPendingChanges();
  assert.equal(liveTexts()[0], "Meet");

  await errors.shift().retrySave();
  assert.equal(reads.length, 1);
  assert.equal(server.n, 1);
  assert.equal(posts.length, 1);
  server.commit(posts[0]); // Only now does the timed-out POST reach r2.
  assert.equal(textOf(server.blocks[0]), "Meet today");
  assert.equal(canvas.hasPendingChanges(), true, "an unchanged read cannot clear a timed-out write");
  const pending = errors.shift();
  assert.equal(pending.code, "save_unconfirmed");
  assert.match(pending.message, /pending/i);
  await pending.retrySave();
  await settle();
  assert.deepEqual(posts.map((post) => post.ifRev), ["r1", "r2"]);
  assert.equal(textOf(server.blocks[0]), "Meet");
  assert.equal(server.n, 3);
  assert.equal(canvas.hasPendingChanges(), false);
  assert.deepEqual(errors, []);
  console.log("ok canvas http host: 504 stayed pending at r1, then reconciled r2 and saved the revert at r3");
});

for (const arrival of ["late", "before recovery", "during recovery"]) {
  await withHost("Meet", async ({ canvas, server, posts, errors, typeInFirst, liveTexts, settle }) => {
    server.beforePost = (json) => {
      if (posts.length === 1) throw new TypeError("POST never reached the server");
      if (arrival === "during recovery" && posts.length === 2) server.commit(posts[0]);
    };
    typeInFirst(" today");
    canvas.flushPendingChanges();
    await settle();
    await errors.shift().retrySave();
    const pending = errors.shift();
    assert.equal(canvas.hasPendingChanges(), true);
    assert.equal(posts.length, 1, "an uncertain POST never retries automatically");
    assert.equal(typeof pending.saveCurrent, "function", "offer Save current version at unchanged r1");

    typeInFirst(" at noon");
    if (arrival === "before recovery") server.commit(posts[0]);
    await Promise.all([pending.saveCurrent(), pending.saveCurrent()]);
    await settle();
    if (arrival === "late") {
      assert.deepEqual(posts.map((p) => p.ifRev), ["r1", "r1"]);
      assert.equal(posts[1].fence, true, "a content-changing recovery explicitly fences the original");
      assert.equal(server.commit(posts[0]).status, 412, "the original can no longer commit");
      assert.equal(server.n, 2);
    } else {
      const revisions = arrival === "before recovery" ? ["r1", "r2"] : ["r1", "r1", "r2"];
      assert.deepEqual(posts.map((p) => p.ifRev), revisions, "reconcile the winner before saving later edits");
      assert.equal(server.n, 3);
    }
    assert.equal(textOf(posts[1].ops[0].patch), "Meet today at noon");
    assert.equal(textOf(server.blocks[0]), "Meet today at noon");
    assert.equal(liveTexts()[0], "Meet today at noon");
    assert.equal(canvas.hasPendingChanges(), false);
    if (arrival === "late") {
      typeInFirst(" more");
      canvas.flushPendingChanges();
      await settle();
      assert.equal(posts[2].ifRev, "r2", "the replacement echo fences subsequent typing");
      assert.equal(textOf(server.blocks[0]), "Meet today at noon more");
      assert.equal(canvas.hasPendingChanges(), false);
    }
    assert.deepEqual(errors, []);
    console.log(`ok canvas http host: Save current version fenced the original POST arriving ${arrival}`);
  });
}

for (const failEcho of [false, true]) {
  await withHost("Meet", async ({ canvas, server, posts, reads, errors, typeInFirst, settle }) => {
    server.beforePost = (json) => posts.length === 1 && json(503, {});
    typeInFirst(" today");
    canvas.flushPendingChanges();
    await settle();
    await errors.shift().retrySave();
    const { state } = canvas._editor;
    canvas._editor.view.dispatch(state.tr.delete("Meet".length + 1, state.doc.firstChild.content.size + 1));
    if (failEcho) server.failRead = 3;
    await errors.shift().saveCurrent();
    assert.equal(reads.length, 3, "check the revision again and read the recovery echo");
    assert.deepEqual([textOf(server.blocks[0]), server.n], ["Meet", 2], "even a full undo fences the original");
    if (failEcho) {
      assert.equal(canvas.hasPendingChanges(), true, "hold until the recovery echo succeeds");
      await errors.shift().retryRead();
    }
    assert.equal(posts.length, 2);
    assert.equal(posts[1].fence, true);
    assert.equal(server.commit(posts[0]).status, 412);
    assert.deepEqual([textOf(server.blocks[0]), server.n], ["Meet", 2]);
    assert.equal(canvas.hasPendingChanges(), false);
    assert.deepEqual(errors, []);
    console.log(failEcho
      ? "ok canvas http host: explicit undo stayed protected through a failed recovery echo"
      : "ok canvas http host: full undo fenced r1, late POST got 412 and Meet stayed at r2");
  });
}

await withHost("Meet", async ({ canvas, server, posts, errors, typeInFirst, liveTexts, settle }) => {
  server.beforePost = (json) => {
    if (posts.length === 1) return json(504, {});
    typeInFirst(" again"); // Already sent the replacement, still waiting for its echo.
  };
  typeInFirst(" today");
  canvas.flushPendingChanges();
  await settle();
  await errors.shift().retrySave();
  typeInFirst(" at noon");
  await errors.shift().saveCurrent();
  assert.equal(errors.shift().code, "conflict");
  assert.equal(textOf(server.blocks[0]), "Meet today at noon");
  assert.equal(liveTexts()[0], "Meet today at noon again");
  assert.equal(canvas.hasPendingChanges(), true);
  assert.equal(posts.length, 2);
  console.log("ok canvas http host: a replacement echo cannot erase later typing");
});

await withHost("Meet", async ({ canvas, server, posts, errors, typeInFirst, liveTexts, settle }) => {
  server.beforePost = (json) => {
    if (posts.length <= 2) return json(504, {});
    server.commit(posts[1]); // The first replacement wins just before the second.
  };
  typeInFirst(" today");
  canvas.flushPendingChanges();
  await settle();
  await errors.shift().retrySave();
  const { state } = canvas._editor;
  const end = state.doc.firstChild.nodeSize + state.doc.child(1).content.size + 1;
  canvas._editor.view.dispatch(state.tr.insertText(" later", end));
  await errors.shift().saveCurrent();
  assert.equal(posts.length, 2);
  assert.equal(canvas.hasPendingChanges(), true);
  const next = canvas._editor.state;
  canvas._editor.view.dispatch(next.tr.delete(end, end + " later".length));
  await errors.shift().saveCurrent();
  assert.equal(errors.shift().code, "conflict", "matching the original alone would lose the second edit");
  assert.deepEqual(server.blocks.map(textOf), ["Meet today", "Other later"]);
  assert.deepEqual(liveTexts(), ["Meet today", "Other"]);
  assert.equal(canvas.hasPendingChanges(), true);
  console.log("ok canvas http host: delayed replacement cannot silently undo a later revert");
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
    assert.equal(posts.length, 3, "the unchanged r3 cannot rule out a delayed commit");
    assert.match(prompts.at(-1), /unconfirmed.*pending/i);
    assert.equal(canvas.hasPendingChanges(), true);
    assert.equal(canvas.nextElementSibling.nextElementSibling?.textContent, "Save current version");
    server.commit(posts[2]);
    canvas.nextElementSibling.click();
    await settle();
    assert.deepEqual(posts.map((post) => post.ifRev), ["r1", "r2", "r3", "r4"]);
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

await withHost("Meet", async ({ canvas, server, posts, reads, errors, typeInFirst, liveTexts, settle }) => {
  server.loseFirstResponse = true;
  typeInFirst(" today");
  canvas.flushPendingChanges();
  await settle();
  assert.equal(textOf(server.blocks[0]), "Meet today");
  assert.equal(server.n, 2);
  const failure = errors.shift();
  assert.equal(failure.code, "save_unconfirmed");

  // Undo the whole edit while its outcome is unknown. Against r1 this diff
  // would be empty, but the server has already accepted "Meet today" at r2.
  const { state } = canvas._editor;
  canvas._editor.view.dispatch(state.tr.delete("Meet".length + 1, state.doc.firstChild.content.size + 1));
  canvas.flushPendingChanges();
  assert.equal(liveTexts()[0], "Meet");
  await failure.retrySave();
  await settle();
  assert.equal(textOf(server.blocks[0]), "Meet", "Retry must save the revert after a lost response");
  assert.deepEqual(posts.map((post) => post.ifRev), ["r1", "r2"]);
  assert.equal(server.n, 3);
  assert.equal(reads.length, 2, "reconcile the first write and echo the revert");
  assert.equal(canvas.hasPendingChanges(), false);
  assert.deepEqual(errors, []);
  console.log("ok canvas http host: lost response reconciled at r2 and saved the revert at r3");
});

await withHost("Meet", async ({ canvas, server, posts, errors, typeInFirst, liveTexts, settle }) => {
  server.loseFirstResponse = true;
  server.failRead = 1;
  typeInFirst(" today");
  canvas.flushPendingChanges();
  await settle();
  await errors.shift().retrySave();
  assert.equal(canvas.hasPendingChanges(), true, "failed verification must hold the batch");
  const failure = errors.shift();
  assert.equal(failure.code, "echo_unavailable");

  server.blocks[0] = para("p-1", "Meet tomorrow");
  server.n += 1;
  await failure.retryRead();
  assert.equal(errors[0].code, "conflict");
  assert.equal(errors[0].rev, "r3");
  assert.equal(posts.length, 1);
  assert.equal(textOf(server.blocks[0]), "Meet tomorrow");
  assert.equal(liveTexts()[0], "Meet today");
  assert.equal(canvas.hasPendingChanges(), true);
  console.log("ok canvas http host: uncertain write stayed pending through failed read and peer conflict");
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
