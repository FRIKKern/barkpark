// Exercise the exact recipe with delivery independent of the HTTP response.
// Also accept legacy writes here to reproduce both lost corrections on main.
import assert from "node:assert/strict";
import test from "node:test";
import { randomUUID } from "node:crypto";
import { recipe, para, textOf } from "./__http_host.mjs";

const tick = () => new Promise(resolve => setImmediate(resolve));
function gate() {
  let resolve;
  const promise = new Promise(done => { resolve = done; });
  return { promise, resolve };
}

async function mount(t, { field = false, timeoutMs, sibling } = {}) {
  const canvas = document.createElement("bp-paper-canvas");
  const errors = [], calls = [], acks = [], writes = [], reads = [];
  const server = { text: "Meet", revision: 1, sibling };
  const rev = () => "r" + server.revision;
  const opsUrl = "/doc" + (field ? "/fields/body" : "") + "/ops";
  const decisions = new Map();
  let next;
  const decide = (requestId, outcome) => {
    if (decisions.has(requestId)) return decisions.get(requestId);
    next = randomUUID();
    const receipt = { requestId, outcome, next };
    if (outcome === "committed") Object.assign(receipt, { rev: rev(), no_op: false });
    decisions.set(requestId, receipt);
    return receipt;
  };
  const respond = (status, result) => Response.json({ result }, { status });
  function deliver({ requestId, save }) {
    if (decisions.has(requestId)) return Response.json({
      error: { code: "request_retired", details: decisions.get(requestId) },
    }, { status: 409 });
    for (const op of save.ops) {
      if (op.op === "insert-after" || op.op === "append-block") server.extra = op.block;
      else if (op.op === "remove-block" && op.id === server.extra?.id) delete server.extra;
      else server[op.id === "q" ? "sibling" : "text"] = textOf(op.patch);
    }
    server.revision++;
    return respond(200, decide(requestId, "committed"));
  }
  const fetch = async (url, init) => {
    if (init.method !== "POST") {
      reads.push([String(url), init.cache]);
      const blocks = [para("p", server.text)];
      if (server.extra) blocks.push(server.extra);
      if (server.sibling) blocks.push(para("q", server.sibling));
      return server.read?.() ?? respond(200, {
        _id: server.revision > 1 ? "drafts.doc" : "doc", _rev: rev(),
        ...(field ? { body: { blocks } } : { blocks }),
      });
    }
    const body = JSON.parse(init.body);
    calls.push({ url, body, keepalive: init.keepalive });
    if (url === opsUrl + "/open") return server.open?.() ?? respond(200, { next: next = randomUUID() });
    if (url === opsUrl + "/close") return new Response(null, { status: 204 });
    if (url === opsUrl + "/settle") {
      const result = decide(body.requestId, "retired");
      return server.check?.(result) ?? respond(200, result);
    }
    const write = body.save ? body : { requestId: randomUUID(), save: body };
    writes.push(write);
    return server.write?.(write) ?? deliver(write);
  };
  const ack = canvas.acknowledgeOps.bind(canvas);
  canvas.acknowledgeOps = (...args) => { acks.push(args); return ack(...args); };
  const connect = new Function("fetch", recipe + "\nreturn connectCanvasOverHttp;")(fetch);
  const disconnect = await connect(canvas, {
    opsUrl, readUrl: "/doc", readBlocks: doc => field ? doc.body : doc.blocks,
    onError: error => errors.push(error), timeoutMs,
  });
  t.after(() => { disconnect(); canvas.remove(); });
  document.body.appendChild(canvas);
  assert.deepEqual(calls, [], "mounting costs no slot");
  const edit = text => {
    const { state, view } = canvas._editor;
    view.dispatch(state.tr.insertText(text, 1, state.doc.firstChild.content.size + 1));
    canvas.flushPendingChanges();
  };
  return { canvas, server, errors, calls, acks, writes, reads, deliver, edit, disconnect, opsUrl };
}

for (const first of ["uncertain-write", "delayed-commit"]) {
  test(first + " preserves an undo after a 504", async t => {
    const { canvas, server, errors, calls, acks, writes, reads, deliver, edit, opsUrl } =
      await mount(t, { field: first === "delayed-commit" });
    server.write = () => new Response(null, { status: 504 });
    edit("Meet today");
    await tick();
    assert.equal(writes.length, 1);
    edit("Meet");
    canvas._editor.commands.blur();
    await tick();
    assert.deepEqual(acks, []);
    assert.equal(canvas.hasPendingChanges(), true);
    delete server.write;
    if (first === "uncertain-write") deliver(writes[0]); // commit before checking
    const failure = errors.shift();
    await (failure.checkSave ?? failure.retrySave)();
    await tick();
    if (errors[0]?.retrySave) await errors.shift().retrySave();
    await tick();
    const late = first === "delayed-commit" && deliver(writes[0]);
    assert.equal(server.text, "Meet", "the author's undo must survive delivery");
    assert.equal(textOf(canvas.recoverySnapshot().blocks[0]), "Meet");
    assert.equal(canvas.hasPendingChanges(), false);
    assert.deepEqual(canvas.pendingInputScope().ids, []);
    assert.equal(failure.retrySave, undefined);
    assert.deepEqual(calls[0], { url: opsUrl + "/open", body: {}, keepalive: undefined });
    assert.deepEqual(calls[1].body, writes[0]);
    assert.deepEqual(calls[2], { url: opsUrl + "/settle", body: { requestId: writes[0].requestId }, keepalive: undefined });
    assert.ok(reads.every(([url, cache]) => url.endsWith("/doc?perspective=drafts") && cache === "no-store"));
    if (late) {
      assert.equal(late.status, 409);
      assert.equal(server.revision, 1);
      assert.equal(writes.length, 1);
      assert.deepEqual(acks, [[1, false]]);
    } else {
      assert.equal(server.revision, 3);
      assert.equal(writes.length, 2);
      assert.equal(writes[1].save.ifRev, "r2");
      assert.notEqual(writes[1].requestId, writes[0].requestId);
      assert.deepEqual(acks, [[1, true], [2, true]]);
    }
  });
}

test("a lost settlement and a failed read retry just their own steps", async t => {
  const { canvas, server, errors, edit, calls, writes, acks, reads } = await mount(t);
  server.write = () => { throw new TypeError("offline"); };
  edit("Meet today");
  await tick();
  edit("Meet tomorrow");
  server.check = () => { throw new TypeError("lost retirement"); };
  await errors.shift().checkSave();
  assert.deepEqual(acks, []);
  assert.equal(reads.length, 1);
  delete server.check;
  server.read = () => new Response("bad JSON");
  const check = errors.shift();
  await Promise.all([check.checkSave(), check.checkSave()]);
  assert.deepEqual(calls[2], calls[3]);
  assert.equal(calls.length, 4);
  assert.equal(reads.length, 2);
  assert.deepEqual(acks, [[1, false]]);
  const failure = errors.shift();
  assert.equal(failure.retrySave, undefined);
  assert.equal(failure.useServerVersion, undefined);
  assert.equal(textOf(failure.exportDraft().blocks[0]), "Meet tomorrow");
  delete server.read;
  await Promise.all([failure.retryRead(), failure.retryRead()]);
  assert.equal(reads.length, 3);
  assert.equal(calls.length, 4);
  delete server.write;
  const retry = errors.shift();
  await Promise.all([retry.retrySave(), retry.retrySave()]);
  await tick();
  assert.equal(writes.length, 2);
  assert.equal(server.text, "Meet tomorrow");
  assert.equal(canvas.hasPendingChanges(), false);
  assert.deepEqual(errors, []);
});

for (const winner of ["write", "settle"]) {
  test("timeout while parsing, " + winner + " wins once", async t => {
    const { server, errors, writes, deliver, acks, calls, canvas } = await mount(t, { timeoutMs: 25 });
    const write = gate(), check = gate();
    server.write = body => {
      const response = deliver(body);
      return { status: 200, json: async () => { await write.promise; return response.json(); } };
    };
    server.check = async result => {
      await check.promise;
      return Response.json({ result });
    };
    const { view } = canvas._editor;
    view.dispatch(view.state.tr.split(5).insertText("today", 7));
    canvas.flushPendingChanges();
    await new Promise(resolve => setTimeout(resolve, 45));
    assert.equal(textOf(server.extra), "today");
    const insertedId = server.extra.id;
    assert.equal(errors.length, 1);
    const failure = errors.shift();
    assert.equal(failure.code, "save_unconfirmed");
    assert.equal(failure.useServerVersion, undefined);
    assert.equal(failure.retrySave, undefined);
    assert.deepEqual(acks, []);
    assert.equal(canvas.hasPendingChanges(), true);
    view.dispatch(view.state.tr.delete(6, view.state.doc.content.size));
    canvas.flushPendingChanges();
    delete server.write;
    const pending = failure.checkSave();
    assert.equal(failure.checkSave(), pending);
    (winner === "write" ? write : check).resolve();
    await tick();
    assert.equal(server.extra, undefined);
    assert.deepEqual(writes[1].save.ops, [{ op: "remove-block", id: insertedId }]);
    assert.deepEqual(acks, [[1, true], [2, true]]);
    (winner === "write" ? check : write).resolve();
    await pending;
    await tick();
    assert.deepEqual(acks, [[1, true], [2, true]]);
    assert.equal(calls.length, 4);
    assert.equal(writes.length, 2);
    assert.deepEqual(errors, []);
  });
}

test("direct expiry must reopen on click and check overlap", async t => {
  const { canvas, server, errors, edit, calls, writes, acks } = await mount(t);
  server.write = () => Response.json({ error: { code: "request_gone" } }, { status: 410 });
  edit("Meet later");
  await tick();
  assert.deepEqual(acks, [[1, false]]);
  assert.equal(calls.length, 2);
  server.text = "Meet at noon";
  server.revision++;
  await errors.shift().retrySave();
  assert.equal(calls[2].url, "/doc/ops/open");
  assert.equal(writes.length, 1);
  const conflict = errors.shift();
  assert.equal(conflict.code, "conflict");
  assert.deepEqual(conflict.ids, ["p"]);
  server.text = "Changed again";
  server.revision++;
  await conflict.useServerVersion(["p"]);
  assert.equal(textOf(canvas.recoverySnapshot().blocks[0]), "Meet later");
  const renewed = errors.shift();
  assert.equal(renewed.rev, "r3");
  await renewed.useServerVersion(["p"]);
  assert.equal(textOf(canvas.recoverySnapshot().blocks[0]), "Changed again");
  assert.equal(canvas.hasPendingChanges(), false);
  assert.equal(writes.length, 1);
});

for (const kind of ["request_gone", "request_mismatch"]) {
  test(kind + " after uncertainty can only export", async t => {
    const { canvas, server, errors, edit, calls, acks, disconnect } = await mount(t);
    server.write = () => Response.json({ result: { rev: "r2" } });
    server.check = () => Response.json({ error: { code: kind } }, { status: kind === "request_gone" ? 410 : 409 });
    edit("Meet today");
    await tick();
    assert.equal(disconnect(), false);
    window.dispatchEvent(new Event("pagehide"));
    await errors.shift().checkSave();
    const error = errors.shift();
    assert.equal(error.code, "compare");
    for (const name of ["retrySave", "checkSave", "retryRead", "useServerVersion"]) assert.equal(error[name], undefined);
    assert.equal(textOf(error.exportDraft().blocks[0]), "Meet today");
    assert.deepEqual(acks, []);
    assert.equal(calls.length, 3);
    assert.equal(canvas.hasPendingChanges(), true);
  });
}

test("clean exit closes only the last unused ID, restore opens another", async t => {
  const { edit, calls, writes, disconnect, opsUrl } = await mount(t, { field: true });
  edit("Meet today");
  await tick();
  window.dispatchEvent(new Event("pagehide"));
  const close = calls[2];
  assert.equal(close.url, opsUrl + "/close");
  assert.equal(close.keepalive, true);
  assert.notEqual(close.body.requestId, writes[0].requestId);
  window.dispatchEvent(new Event("pagehide"));
  edit("Meet later");
  await tick();
  assert.equal(calls[3].url, opsUrl + "/open");
  assert.notEqual(writes[1].requestId, close.body.requestId);
  assert.equal(disconnect(), true);
  assert.equal(calls[5].url, opsUrl + "/close");
  assert.equal(calls.length, 6);
});

test("settlement parsing cannot cross a seed change", async t => {
  const { canvas, server, errors, edit, acks, reads, calls } = await mount(t);
  const parsing = gate();
  server.write = () => new Response(null, { status: 503 });
  server.check = result => ({ status: 200, json: async () => { await parsing.promise; return { result }; } });
  edit("Meet today");
  await tick();
  const pending = errors.shift().checkSave();
  await tick();
  canvas.blocks = [para("p", "Another document")];
  parsing.resolve();
  await pending;
  assert.equal(textOf(canvas.recoverySnapshot().blocks[0]), "Another document");
  assert.deepEqual(acks, []);
  assert.deepEqual(errors, []);
  assert.equal(reads.length, 1);
  assert.equal(calls.length, 3);
});

test("review a retired split without discarding the queued sibling", async t => {
  const { canvas, server, errors, edit, writes, deliver } = await mount(t, { sibling: "Other" });
  server.write = () => new Response(null, { status: 504 });
  edit("Meet today");
  await tick();
  const { state, view } = canvas._editor;
  view.dispatch(state.tr.split(5));
  const end = view.state.doc.content.size - 1;
  view.dispatch(view.state.tr.insertText(" edits", end));
  canvas.flushPendingChanges();
  const uncertain = errors.shift();
  assert.equal(uncertain.useServerVersion, undefined);
  await uncertain.checkSave();
  const review = errors.shift();
  const selected = review.ids.filter(id => id !== "q");
  assert.equal(selected.length, 2, "include the local split child");
  assert.ok(selected.includes("p"));
  assert.ok(review.ids.includes("q"));
  delete server.write;
  await review.useServerVersion(selected);
  await tick();
  assert.equal(deliver(writes[0]).status, 409);
  assert.deepEqual(writes[1].save.ops.map(op => op.id), ["q"]);
  assert.equal(server.sibling, "Other edits");
  assert.equal(server.text, "Meet");
  assert.deepEqual(canvas.recoverySnapshot().blocks.map(textOf), ["Meet", "Other edits"]);
  assert.equal(canvas.hasPendingChanges(), false);
});

test("open denial and capacity keep the corrected draft until explicit retry", async t => {
  const { server, errors, edit, calls, writes, canvas } = await mount(t);
  server.open = () => new Response(null, { status: 403 });
  edit("Meet today");
  await tick();
  edit("Meet tomorrow");
  server.open = () => new Response(null, { status: 429, headers: { "Retry-After": "45" } });
  await errors.shift().retrySave();
  const capacity = errors.shift();
  assert.equal(textOf(capacity.exportDraft().blocks[0]), "Meet tomorrow");
  delete server.open;
  await capacity.retrySave();
  assert.equal(calls.length, 2);
  assert.equal(writes.length, 0);
  const now = Date.now;
  try {
    Date.now = () => capacity.retryAt;
    await capacity.retrySave();
    await tick();
  } finally {
    Date.now = now;
  }
  assert.equal(writes.length, 1);
  assert.equal(server.text, "Meet tomorrow");
  assert.equal(canvas.hasPendingChanges(), false);
});

test("a bare 412 needs settlement and an invalid echo cannot authorize release", async t => {
  const { server, errors, edit, acks, calls, reads, deliver, writes } = await mount(t);
  server.write = body => {
    deliver(body);
    return Response.json({ error: { code: "precondition_failed" } }, { status: 412 });
  };
  edit("Meet today");
  await tick();
  assert.equal(reads.length, 1);
  server.read = () => Response.json({ result: { _rev: "r2", blocks: [null] } });
  await errors.shift().checkSave();
  assert.deepEqual(acks, []);
  assert.equal(calls.length, 3);
  const error = errors.shift();
  assert.equal(error.useServerVersion, undefined);
  delete server.read;
  await error.retryRead();
  assert.deepEqual(acks, [[1, true]]);
  assert.equal(writes.length, 1);
});

test("discard and stale revision share one three-retry budget", async t => {
  const { edit, server, writes, reads, errors, acks } = await mount(t);
  server.write = ({ requestId }) => {
    const discard = writes.length % 2 === 1;
    server.revision++;
    return Response.json({ error: {
      code: discard ? "request_retired" : "precondition_failed",
      details: { outcome: "retired", requestId, next: randomUUID(), actual: "unchecked" },
    } }, { status: discard ? 409 : 412 });
  };
  edit("Meet later");
  await tick();
  assert.equal(reads.length, 5);
  assert.deepEqual(writes.map(write => write.save.ifRev), ["r1", "r2", "r3", "r4"]);
  assert.equal(new Set(writes.map(write => write.requestId)).size, 4);
  assert.equal(errors.shift().code, "retry_limit");
  assert.deepEqual(acks, [[1, false]]);
});
