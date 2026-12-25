// __paper_field_enter.test.mjs: Enter in a field inside a paper keeps you on
// the page, and what you typed is saved.
//
// LiveView hands a form that has `phx-change` and no `phx-submit` to the
// browser when Enter is pressed, and the browser loads the page again. The
// second time it takes the page down first, and the paper's "you have unsaved
// changes" question goes with it.
//
// The forms and their inputs are read from the components that draw them.
// LiveView, Phoenix and the paper's hooks are the served scripts. Stand-ins:
// the network, `submit()` (jsdom lacks it) and the browser's Enter rule.
//
// Run: node ../paper-editor-host-tests/__paper_field_enter.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { JSDOM } from "./jsdom.mjs";
import { paperHookSource } from "./paper-hook-source.mjs";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const phoenix = read("../../priv/static/assets/phoenix.js");
const liveView = read("../../priv/static/assets/phoenix_live_view.js");
const block = read("../../lib/barkpark_web/live/studio/paper_field_block.ex");
const field = (name) => read(`../../lib/barkpark_web/components/fields/${name}_field.ex`);

// The end of the tag that starts at `at`; a `>` inside {…} is not it.
const tagEnd = (source, at) => {
  let depth = 0;
  for (let i = at; i < source.length; i++) {
    if (source[i] === "{") depth++;
    else if (source[i] === "}") depth--;
    else if (source[i] === ">" && depth === 0) return i + 1;
  }
  throw new Error("a tag that never ends");
};
// One HEEx tag as the browser gets it: {…} takes its value from `values`, and
// an attribute without one is left out, as HEEx leaves out nil and false.
const tag = (source, at, values) => {
  const heex = source.slice(at, tagEnd(source, at));
  let out = "";
  for (let i = 0; i < heex.length; i++) {
    if (heex[i] !== "{") { out += heex[i]; continue; }
    let depth = 0;
    const from = i;
    do { if (heex[i] === "{") depth++; else if (heex[i] === "}") depth--; i++; } while (depth);
    i--;
    const name = /([:\w-]+)=$/.exec(out)?.[1];
    assert.ok(name, `an attribute before ${heex.slice(from, i + 1)}`);
    out = name in values ? `${out}"${values[name]}"` : out.slice(0, -name.length - 1);
  }
  return out;
};
const after = (source, ...marks) => marks.reduce((at, mark) => {
  const next = source.indexOf(mark, at);
  assert.ok(next >= 0, `the source has ${mark}`);
  return next;
}, 0);

// A field block, as PaperFieldBlock.render/1 draws it for `head`.
const fieldBlock = (cid, head, body) => {
  const form = tag(block, after(block, head, "<form"), { id: `block-${cid}-form`, "phx-target": cid });
  assert.match(form, /phx-change="inner-change"/, `CONTROL: ${head} saves as you type`);
  return `<div id="block-${cid}" class="bp-paper-composite-block" data-block-id="b${cid}">${form}${body}</form></div>`;
};
// The one `<input` in `source` that holds `mark`, looked for after `from`.
const input = (source, from, mark, name) => {
  const at = source.lastIndexOf("<input", after(source, from, mark));
  return tag(source, at, { name, value: "", id: `input-${name}`, "phx-change": "inner-change" });
};

const HEAD = {
  group: 'def render(%{field_type: "composite"}',
  chips: 'def render(%{field_type: "arrayOf", variant: "chips"}',
  rows: 'def render(%{field_type: "arrayOf"} =',
  tree: 'def render(%{field_type: "codelist", variant: "tree"}',
  codelist: 'def render(%{field_type: "codelist"} =',
};
const textField = (name) => input(field("composite"), "defp leaf_input(assigns)", "type={input_type(@field.type)}", name);
const FIELDS = [
  ["a group with one text field", HEAD.group, textField("title"), { title: "New words" }],
  ["a list with one chip", HEAD.chips, input(block, HEAD.chips, "value={chip}", "[0]"), { "[0]": "New words" }],
  ["a list with one row", HEAD.rows, input(field("array"), "defp leaf_input(assigns)", "name={@input_name}", "[0]"), { "[0]": "New words" }],
  ["a code list of more than 100", HEAD.codelist, input(field("codelist"), "~H", 'data-codelist-combobox="true"', "value"), { value: "New words" }],
];
const codeSearch = `<input type="hidden" name="value" value="NO">` +
  tag(field("tree_codelist"), field("tree_codelist").lastIndexOf("<input", field("tree_codelist").indexOf('phx-keyup="tree_search_input"')), {});

const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// A text field whose value the server draws: `{{name}}` in the page's HTML.
const drawnField = (name) => textField(name).replace('value=""', `value="{{${name}}}"`);

async function open(...blocks) {
  const before = `<main class="bp-paper-editor" data-paper-doc-key="paper:a" data-paper-rev="1">`;
  const statics = [before, ...blocks.slice(1).map(() => ""), "</main>"];
  // Each block is a LiveComponent of its own, as in Studio.
  const rendered = { s: statics, c: {} };
  const slots = [];
  blocks.forEach((html, i) => {
    rendered[i] = i + 1;
    const [first, ...rest] = html.split(/\{\{(.+?)\}\}/);
    rendered.c[i + 1] = { s: [first, ...rest.filter((_, j) => j % 2)], r: 1 };
    rest.filter((_, j) => j % 2 === 0).forEach((name, j) => { rendered.c[i + 1][j] = ""; slots.push([i + 1, j, name]); });
  });
  const page = new JSDOM(
    `<!doctype html><body><div id="phx-1" data-phx-main data-phx-session="s" data-phx-static="t">${before}${blocks.join("").replace(/\{\{.+?\}\}/g, "")}</main></div></body>`,
    { url: "http://studio.test/studio/production/paper/a?desk=d", runScripts: "outside-only", pretendToBeVisual: true },
  );
  const w = page.window;
  // Every browser has it; LiveView calls it when the line comes back.
  w.CSS = { escape: (text) => String(text).replace(/[^\w-]/g, "\\$&") };
  const seen = { left: 0, sent: [], stored: new Map(), answer: "saved", held: null };
  // What a browser does before it leaves; here the author always answers Stay
  // when it asks. Not asked, the page is gone.
  const asks = () => {
    const e = new w.Event("beforeunload", { cancelable: true });
    w.dispatchEvent(e);
    return e.defaultPrevented;
  };
  const leave = () => { seen.left++; seen.asked = asks(); };
  w.HTMLFormElement.prototype.submit = leave;
  let rev = 1;
  class Network {
    constructor() {
      this.readyState = 0;
      seen.line = this;
      setTimeout(() => { this.readyState = 1; this.onopen({}); }, 0);
    }
    send(message) {
      const [joinRef, ref, topic, event, payload] = JSON.parse(message);
      let response = {};
      let status = "ok";
      if (event === "phx_join") seen.push = (diff) =>
        this.onmessage({ data: JSON.stringify([joinRef, null, topic, "diff", diff]) });
      if (event === "phx_join") response = { rendered, liveview_version: w.LiveView.LiveSocket.prototype.version() };
      if (event === "event") {
        response = { diff: {} };
        seen.sent.push([payload.event, payload.value]);
        if (payload.event === "inner-flush") {
          const { request_id, values } = payload.value;
          // A server that is `strict` refuses a save made on an older revision.
          if (seen.strict) seen.answer = payload.value.if_rev === rev ? "saved" : "changed elsewhere";
          if (seen.answer === "broken") status = "error";
          else {
            // The server draws the values it was sent, whether or not the paper
            // took them, in the answer itself.
            for (const [cid, slot, name] of slots) {
              if (cid === payload.cid && name in values) ((response.diff.c ??= {})[cid] ??= {})[slot] = values[name];
            }
            // Like the server, one request sent twice is stored once.
            if (seen.answer === "saved" && !seen.stored.has(request_id)) {
              seen.stored.set(request_id, values);
              rev++;
            }
            response.diff.e = [["bp:paper-field-save-result", seen.answer === "saved"
              ? { request_id, saved: true, changed: true, rev, history_step: { version: 1, ref: request_id, action: "undo" } }
              : { request_id, saved: false, conflict: true, current_rev: seen.strict ? rev : 99 }]];
          }
        }
      }
      // A text block's save is answered in the reply itself.
      if (payload.event === "paper-ops") {
        const { request_id, ops } = payload.value;
        if (!seen.stored.has(request_id)) {
          seen.stored.set(request_id, ops);
          rev++;
        }
        response.diff.r = { request_id, saved: true, rev };
      }
      // Undo draws the paper as it was, in the answer itself.
      if (payload.event === "paper-history-step") {
        rev++;
        const { request_id } = payload.value;
        response.diff = { ...seen.undone, r: { request_id, saved: true, changed: true, rev, history_step: { version: 1, ref: request_id, action: "redo" } } };
      }
      const answer = () => setTimeout(() => {
        if (this.readyState === 1) {
          this.onmessage({ data: JSON.stringify([joinRef, ref, topic, "phx_reply", { status, response }]) });
        }
      }, 1);
      if (seen.held && event === "event") seen.held.push(answer);
      else answer();
    }
    close() { this.readyState = 3; }
  }
  for (const script of [phoenix, liveView, paperHookSource]) w.eval(script);
  // The page is ready when every block's hook is on, however slow the machine.
  let ready = 0;
  let paper;
  const counted = (hook) => ({ ...hook, mounted() { hook.mounted.call(this); paper = this._exitCoordinator; ready++; } });
  const { BarkparkFieldBridge, BarkparkPaperCanvas } = w.BarkparkPaperEditorHooks;
  new w.LiveView.LiveSocket("/live", w.Phoenix.Socket, {
    params: {},
    transport: Network,
    hooks: {
      ...w.BarkparkPaperEditorHooks,
      BarkparkFieldBridge: counted(BarkparkFieldBridge),
      BarkparkPaperCanvas: counted(BarkparkPaperCanvas),
    },
  }).connect();
  for (let i = 0; i < 1000 && ready < blocks.length; i++) await wait(10);
  assert.equal(ready, blocks.length, "CONTROL: every block's hook is on");
  const at = (cid) => w.document.querySelector(`#block-${cid}-form input:not([type="hidden"])`);
  return {
    seen,
    asks,
    // Another person saves the paper, and the server draws it here.
    theirs(diff) { rev++; seen.push(diff); },
    at,
    close: () => w.close(),
    saved: () => seen.sent.filter(([event]) => event === "inner-flush").map(([, value]) => value.values),
    stored: () => [...seen.stored.values()],
    paper,
    choice: () => w.document.querySelector("[data-bp-paper-conflict]"),
    keepMine: () => w.document.querySelector('[data-bp-paper-conflict] [data-action="keep"]').click(),
    // What a link, Done and Move do: save all, then the action, or hear no.
    press: (action = () => {}) => Promise.race([paper.run(action), wait(1000).then(() => "no answer")]),
    write(text) {
      seen.seq = (seen.seq || 0) + 1;
      w.document.querySelector("bp-paper-canvas").dispatchEvent(new w.CustomEvent("bp-canvas-ops", {
        bubbles: true, detail: { seq: seen.seq, ops: [{ op: "patch-block", id: "t", patch: { text } }] },
      }));
    },
    hold() { seen.held = []; },
    release() { const held = seen.held; seen.held = null; held.forEach((answer) => answer()); },
    // What one field answers when it is told to save: true, false, or "no answer".
    flush(cid) {
      const waits = [];
      at(cid).form.dispatchEvent(new w.CustomEvent("bp-flush-pending", {
        detail: { waitUntil: (promise) => waits.push(promise) },
      }));
      return Promise.race([
        Promise.all(waits).then((saved) => saved.every(Boolean)),
        wait(1000).then(() => "no answer"),
      ]);
    },
    type(cid, value) {
      const el = at(cid);
      el.focus();
      el.value = value;
      el.dispatchEvent(new w.Event("input", { bubbles: true }));
    },
    // HTML's implicit submission: Enter sends a form with a submit button, or
    // with one single-line field. jsdom has the submit, not the key.
    async enter(cid) {
      const form = at(cid).form;
      const button = [...form.elements].some((el) => el.type === "submit");
      const lines = [...form.elements].filter((el) => el.localName === "input" && !["hidden", "checkbox", "radio"].includes(el.type));
      if (button || lines.length === 1) {
        const e = new w.SubmitEvent("submit", { bubbles: true, cancelable: true });
        if (form.dispatchEvent(e)) leave();
      }
      await wait(60);
    },
  };
}

let failures = 0;
async function check(name, run) {
  try {
    await run();
    console.log(`PASS  ${name}`);
  } catch (error) {
    failures++;
    console.log(`FAIL  ${name}\n      ${error.message}`);
  }
}

// Controls: the stand-ins do what the checks below lean on.
await check("CONTROL: typing alone is guarded, then saved, and the page stays", async () => {
  const page = await open(fieldBlock(1, HEAD.group, textField("title")));
  assert.equal(page.asks(), false, "nothing is unsaved yet");
  page.type(1, "New words");
  assert.equal(page.asks(), true, "unsaved words are guarded");
  await wait(500);
  assert.deepEqual(page.saved(), [{ title: "New words" }]);
  assert.equal(page.asks(), false, "saved words need no guard");
  assert.equal(page.seen.left, 0);
  page.close();
});
await check("CONTROL: with two text fields in the form, Enter sends nothing", async () => {
  const page = await open(fieldBlock(1, HEAD.group, textField("title") + textField("subtitle")));
  page.type(1, "New words");
  await page.enter(1);
  assert.equal(page.seen.left, 0);
  page.close();
});

for (const [name, head, body, values] of FIELDS) {
  await check(`Enter in ${name}: the page stays and the words are saved at once`, async () => {
    const page = await open(fieldBlock(1, head, body));
    page.type(1, "New words");
    await page.enter(1);
    assert.equal(page.seen.left, 0, "the page is not left");
    assert.deepEqual(page.saved(), [values], "Enter saves without waiting, through the paper's own queue");
    assert.equal(page.at(1).readOnly, false, "the field still takes words");
    await wait(500);
    assert.equal(page.saved().length, 1, "and saves once");
    page.close();
  });
}

await check("Enter in the code search: the page stays and nothing is saved", async () => {
  const page = await open(fieldBlock(1, HEAD.tree, codeSearch));
  await page.enter(1);
  assert.equal(page.seen.left, 0, "the page is not left");
  assert.deepEqual(page.saved(), []);
  page.close();
});

await check("Enter in one field, Stay, then new words and Enter in the next: they are not lost", async () => {
  const page = await open(
    fieldBlock(1, HEAD.group, textField("title")),
    fieldBlock(2, HEAD.group, textField("place")),
  );
  page.type(1, "First words");
  await page.enter(1);
  await wait(500);
  page.type(2, "Second words");
  await page.enter(2);
  await wait(500);
  const kept = page.saved().some((values) => values.place === "Second words");
  assert.ok(kept, `"Second words" never reached the server; the browser asked before it left: ${page.seen.asked}`);
  assert.equal(page.seen.left, 0, "the page is not left");
  page.close();
});

// The connection breaks, or someone else changed the paper.
await check("CONTROL: a save that failed is sent again as the same save, and stored once", async () => {
  const page = await open(fieldBlock(1, HEAD.group, textField("title")));
  page.seen.answer = "broken";
  page.type(1, "New words");
  await wait(500);
  assert.equal(page.saved().length, 1, "it was sent");
  assert.deepEqual(page.stored(), [], "and not stored");
  assert.equal(page.asks(), true, "the words are still guarded");
  page.seen.answer = "saved";
  assert.equal(await page.flush(1), true);
  assert.deepEqual(page.stored(), [{ title: "New words" }]);
  page.close();
});

await check("Enter four times while the connection is broken: the words are stored once", async () => {
  const page = await open(fieldBlock(1, HEAD.group, textField("title")));
  page.seen.answer = "broken";
  page.type(1, "New words");
  for (let i = 0; i < 4; i++) await page.enter(1);
  assert.equal(page.seen.left, 0, "the page is not left");
  assert.equal(page.asks(), true, "the words are still guarded");
  page.seen.answer = "saved";
  await page.enter(1);
  await wait(500);
  assert.deepEqual(page.stored(), [{ title: "New words" }], "Enter sends the save that waits, not one more");
  assert.equal(page.asks(), false, "saved words need no guard");
  page.close();
});

await check("Enter after a break, with new words typed since: the new words are stored", async () => {
  const page = await open(fieldBlock(1, HEAD.group, textField("title")));
  page.seen.answer = "broken";
  page.type(1, "New");
  await page.enter(1);
  page.type(1, "New words");
  page.seen.answer = "saved";
  await page.enter(1);
  await wait(500);
  assert.equal(page.seen.left, 0, "the page is not left");
  assert.deepEqual(page.stored().at(-1), { title: "New words" });
  assert.equal(page.asks(), false, "saved words need no guard");
  page.close();
});

await check("Enter after a break, when a press that saves first came in between: the new words are stored", async () => {
  const page = await open(fieldBlock(1, HEAD.group, textField("title")));
  page.seen.answer = "broken";
  page.type(1, "New");
  await wait(500);
  page.type(1, "New words");
  // A link or Done: it hears no, and the new words' own wait is over.
  assert.equal(await page.flush(1), false, "CONTROL: the press hears no");
  page.seen.answer = "saved";
  await page.enter(1);
  await wait(500);
  assert.equal(page.seen.left, 0, "the page is not left");
  assert.deepEqual(page.stored(), [{ title: "New" }, { title: "New words" }]);
  assert.equal(page.asks(), false, "saved words need no guard");
  page.close();
});

await check("Enter after the paper was changed elsewhere: Publish hears no at once", async () => {
  const page = await open(fieldBlock(1, HEAD.group, textField("title")));
  page.seen.answer = "changed elsewhere";
  page.type(1, "New words");
  await wait(500);
  await page.enter(1);
  assert.equal(page.seen.left, 0, "the page is not left");
  assert.equal(await page.flush(1), false, "no, and not no answer");
  assert.equal(page.asks(), true, "the words are still guarded");
  page.close();
});

// Saves that wait while the page is stopped: a press that saves first must hear
// no. Without an answer it does nothing, and then runs long after.
const TEXT = '<div id="paper-canvas-a-run-0" phx-hook="BarkparkPaperCanvas" data-canvas-blocks="[]"><bp-paper-canvas></bp-paper-canvas></div>';

await check("More words after a change elsewhere: a press hears no, and does not run after Keep mine", async () => {
  const page = await open(fieldBlock(1, HEAD.group, textField("title")));
  page.seen.answer = "changed elsewhere";
  page.type(1, "New");
  await wait(500);
  page.type(1, "New words");
  await wait(500);
  let ran = 0;
  assert.equal(await page.press(() => { ran++; }), false, "the press hears no");
  assert.equal(page.asks(), true, "the words are still guarded");
  page.seen.answer = "saved";
  page.keepMine();
  await wait(300);
  assert.equal(ran, 0, "the old press does not run now");
  assert.deepEqual(page.stored(), [{ title: "New" }, { title: "New words" }], "Keep mine saves both, in order");
  assert.equal(await page.press(() => { ran++; }), true);
  assert.equal(ran, 1, "a new press runs");
  assert.equal(page.asks(), false, "saved words need no guard");
  page.close();
});

await check("A field queued behind another when the page stops: a press hears no", async () => {
  const page = await open(
    fieldBlock(1, HEAD.group, textField("title")),
    fieldBlock(2, HEAD.group, textField("place")),
  );
  page.hold();
  page.type(1, "First words");
  await wait(500);
  page.type(2, "Second words");
  await wait(500);
  assert.equal(page.saved().length, 1, "CONTROL: the second waits for the first");
  const press = page.press();
  // As a terminal block does when it was changed elsewhere; made by hand here.
  page.paper.observeRevision({
    rev: 99, source: page.at(1).form, observedDocumentKey: "paper:a", reloadOnLatest: true, apply() {},
  });
  page.release();
  assert.equal(await press, false, "the press hears no");
  assert.ok(page.choice(), "CONTROL: the page is stopped");
  assert.deepEqual(page.stored(), [{ title: "First words" }]);
  assert.equal(page.asks(), true, "the second words are still guarded");
  page.close();
});

await check("The page stops with a save under way: that save gets its own answer, the one behind it hears no", async () => {
  const page = await open(
    fieldBlock(1, HEAD.group, textField("title")),
    fieldBlock(2, HEAD.group, textField("place")),
  );
  page.hold();
  page.type(1, "First words");
  await wait(500);
  page.type(2, "Second words");
  await wait(500);
  const first = page.flush(1);
  const second = page.flush(2);
  page.paper._setConflict({ current_rev: 99 }, page.at(2).form);
  page.release();
  assert.equal(await first, true, "the save under way was stored, and says so");
  assert.equal(await second, false, "the one behind it hears no");
  page.close();
});

await check("New words behind a save that failed for an hour: a press hears no", async () => {
  const page = await open(fieldBlock(1, HEAD.group, textField("title")));
  page.seen.answer = "broken";
  page.type(1, "New");
  await wait(500);
  const clock = page.at(1).ownerDocument.defaultView.Date;
  const now = clock.now;
  clock.now = () => now() + 61 * 60 * 1000;
  page.seen.answer = "saved";
  page.type(1, "New words");
  await wait(500);
  assert.equal(await page.press(), false, "the press hears no");
  assert.equal(page.asks(), true, "the words are still guarded");
  page.close();
});

await check("Text written while a field waits for the choice: a press hears no, and Keep mine saves it once", async () => {
  const page = await open(fieldBlock(1, HEAD.group, textField("title")), TEXT);
  page.seen.answer = "changed elsewhere";
  page.type(1, "New words");
  await wait(500);
  page.write("some text");
  assert.equal(await page.press(), false, "the press hears no");
  assert.equal(page.asks(), true, "the text is still guarded");
  page.seen.answer = "saved";
  page.keepMine();
  await wait(300);
  page.write("more text");
  await wait(300);
  const text = page.stored().filter(Array.isArray).map(([op]) => op.patch.text);
  assert.deepEqual(text, ["some text", "more text"], "each text is stored once, in order");
  assert.equal(await page.press(), true);
  assert.equal(page.asks(), false, "saved words need no guard");
  page.close();
});

// Words written after a save that failed, or behind one that waits. They are
// newer than that save: when it lands, they are still unsaved. The page asks
// until they are saved, and they are saved without one more press, once.
const askedUntilStored = async (page, words) => {
  const has = () => page.stored().some((values) => Object.values(values).includes(words));
  for (let i = 0; i < 300; i++) {
    const asks = page.asks();
    if (has()) return;
    assert.equal(asks, true, `"${words}" is not saved, and the page does not ask`);
    await wait(5);
  }
  assert.fail(`"${words}" is never saved`);
};
await check("More words after a break, a press, then another field: the new words are saved too, and the page asks until they are", async () => {
  const page = await open(
    fieldBlock(1, HEAD.group, textField("title")),
    fieldBlock(2, HEAD.group, textField("place")),
  );
  page.seen.answer = "broken";
  page.type(1, "a");
  await wait(500);
  page.type(1, "ab");
  assert.equal(await page.press(), false, "CONTROL: the press hears no");
  page.seen.answer = "saved";
  page.type(2, "other");
  await askedUntilStored(page, "ab");
  await wait(600);
  assert.deepEqual(page.stored(), [{ title: "a" }, { title: "ab" }, { place: "other" }], "in the order they were written, once");
  assert.equal(page.at(1).value, "ab");
  assert.equal(page.asks(), false, "saved words need no guard");
  page.close();
});

await check("More words and a press while the page waits for the choice: Keep mine saves them too, once", async () => {
  const page = await open(fieldBlock(1, HEAD.group, textField("title")));
  page.seen.answer = "changed elsewhere";
  page.type(1, "a");
  await wait(500);
  page.type(1, "ab");
  assert.equal(await page.press(), false, "CONTROL: the press hears no");
  page.seen.answer = "saved";
  page.keepMine();
  await askedUntilStored(page, "ab");
  await wait(600);
  assert.deepEqual(page.stored(), [{ title: "a" }, { title: "ab" }], "in order, once");
  assert.equal(page.asks(), false, "saved words need no guard");
  page.close();
});

await check("More words while the field's save waits behind another: they are guarded when that save lands", async () => {
  const page = await open(
    fieldBlock(1, HEAD.group, textField("title")),
    fieldBlock(2, HEAD.group, textField("place")),
  );
  page.hold();
  page.type(2, "other");
  await wait(500);
  page.type(1, "a");
  await wait(500);
  assert.equal(page.saved().length, 1, `CONTROL: "a" waits and is not sent`);
  page.type(1, "ab");
  page.release();
  for (let i = 0; i < 60 && page.stored().length < 2; i++) await wait(5);
  await wait(20);
  assert.deepEqual(page.stored(), [{ place: "other" }, { title: "a" }], `CONTROL: "ab" is not sent yet`);
  assert.equal(page.asks(), true, `"ab" is not saved yet, and is guarded`);
  await wait(1200);
  assert.deepEqual(page.stored(), [{ place: "other" }, { title: "a" }, { title: "ab" }], "and is saved once");
  assert.equal(page.asks(), false, "saved words need no guard");
  page.close();
});

await check("Words that already wait in the queue when Keep mine is pressed are not saved a second time", async () => {
  const page = await open(fieldBlock(1, HEAD.group, textField("title")));
  page.seen.answer = "changed elsewhere";
  page.type(1, "a");
  await wait(500);
  page.type(1, "ab");
  await wait(500);
  page.seen.answer = "saved";
  // The answer to "a" comes at once, and the answer to "ab" is slow.
  page.hold();
  page.keepMine();
  await wait(20);
  page.release();
  page.hold();
  await wait(600);
  assert.equal(page.saved().length, 3, `CONTROL: "a" twice and "ab" once are sent`);
  page.release();
  await wait(600);
  assert.deepEqual(page.stored(), [{ title: "a" }, { title: "ab" }]);
  assert.equal(page.asks(), false, "saved words need no guard");
  page.close();
});

await check("More words and a press while a slow save is under way, and then it fails: the words are saved once", async () => {
  const page = await open(fieldBlock(1, HEAD.group, textField("title")));
  page.seen.answer = "broken";
  page.hold();
  page.type(1, "a");
  await wait(500);
  page.type(1, "ab");
  await wait(500);
  const press = page.press();
  await wait(20);
  page.seen.answer = "saved";
  page.release();
  assert.equal(await press, false, "CONTROL: the press hears no");
  await wait(1200);
  assert.equal(await page.press(), true);
  assert.deepEqual(page.stored(), [{ title: "a" }, { title: "ab" }]);
  assert.equal(page.asks(), false, "saved words need no guard");
  page.close();
});

// The same, with a save of the field already waiting behind the one that stopped.
await check("Words queued while the page waits for the choice, then newer words and a press: Keep mine saves the newest too, once", async () => {
  const page = await open(fieldBlock(1, HEAD.group, textField("title")));
  page.seen.answer = "changed elsewhere";
  page.type(1, "a");
  await wait(500);
  page.type(1, "ab");
  await wait(500);
  page.type(1, "abc");
  assert.equal(await page.press(), false, "CONTROL: the press hears no");
  page.seen.answer = "saved";
  page.keepMine();
  await askedUntilStored(page, "abc");
  await wait(600);
  assert.deepEqual(page.stored(), [{ title: "a" }, { title: "ab" }, { title: "abc" }], "in order, once");
  assert.equal(page.asks(), false, "saved words need no guard");
  page.close();
});

for (const first of ["", "a link, then "]) {
  await check(`Words queued while the page waits for the choice, then newer words, ${first}Keep mine and a link at once: the link waits for the newest`, async () => {
    const page = await open(fieldBlock(1, HEAD.group, textField("title")));
    const { document } = page.at(1).ownerDocument.defaultView;
    const link = document.body.appendChild(document.createElement("a"));
    link.href = "/studio";
    const went = [];
    link.addEventListener("click", (event) => { event.preventDefault(); went.push(page.stored().at(-1)?.title); });
    page.seen.answer = "changed elsewhere";
    page.type(1, "a");
    await wait(500);
    page.type(1, "ab");
    await wait(500);
    page.type(1, "abc");
    if (first) {
      link.click();
      await wait(20);
      assert.deepEqual(went, [], "CONTROL: the link waits while the page is stopped");
    }
    page.seen.answer = "saved";
    page.keepMine();
    for (let i = 0; i < 60 && page.stored().length < 2; i++) await wait(5);
    await wait(20);
    link.click();
    await wait(1000);
    assert.deepEqual(went, ["abc"], "the link is followed once, when the newest words are saved");
    assert.deepEqual(page.stored(), [{ title: "a" }, { title: "ab" }, { title: "abc" }], "in order, once");
    page.close();
  });
}

// The server draws the field again in its answer to a save, with the words of
// that save. LiveView spares the input that has the focus, and no other: words
// written since, in an input you have left, were drawn over and never saved.
const title = (page, name = "title") => page.at(1).form.elements.namedItem(name);
const words = (page, name, value) => {
  const el = page.at(1).ownerDocument.querySelector(`[name="${name}"]`);
  el.focus();
  el.value = value;
  el.dispatchEvent(new el.ownerDocument.defaultView.Event("input", { bubbles: true }));
};
const focus = (page, name) => page.at(1).ownerDocument.querySelector(`[name="${name}"]`).focus();
const newest = (page, name) => page.stored().filter((values) => name in values).at(-1)?.[name];
const drawnPage = () => open(
  fieldBlock(1, HEAD.group, drawnField("title") + drawnField("subtitle")),
  fieldBlock(2, HEAD.group, drawnField("place")),
);
// "a" is on its way to the server, and its answer waits for `release`.
const sending = async (page, name = "title", value = "a") => {
  page.hold();
  words(page, name, value);
  await wait(500);
  assert.equal(page.saved().length, 1, "CONTROL: one save is on its way");
};

await check("CONTROL: the answer to a save draws the field", async () => {
  const page = await drawnPage();
  await sending(page);
  focus(page, "place");
  page.release();
  await wait(100);
  assert.equal(title(page).getAttribute("value"), "a");
  assert.equal(title(page).value, "a");
  page.close();
});

await check("More words while a save is under way, and you stay in the input: they are saved", async () => {
  const page = await drawnPage();
  await sending(page);
  words(page, "title", "ab");
  page.release();
  await askedUntilStored(page, "ab");
  page.close();
});

for (const [where, name] of [["the next input", "subtitle"], ["another field", "place"]]) {
  await check(`More words while a save is under way, then ${where} before the answer: they are saved, and stay on the page`, async () => {
    const page = await drawnPage();
    await sending(page);
    words(page, "title", "ab");
    focus(page, name);
    page.release();
    await wait(50);
    assert.equal(title(page).value, "ab", "the answer is not drawn over newer words");
    await askedUntilStored(page, "ab");
    await wait(600);
    assert.deepEqual(page.stored().map((values) => values.title), ["a", "ab"], "once");
    assert.equal(title(page).value, "ab");
    assert.equal(page.asks(), false, "saved words need no guard");
    page.close();
  });
}

await check("Words, a press, newer words and another field before the answer: the newest are saved", async () => {
  const page = await drawnPage();
  await sending(page);
  words(page, "title", "ab");
  const press = page.press();
  await wait(10);
  words(page, "title", "abc");
  focus(page, "place");
  page.release();
  await press;
  await askedUntilStored(page, "abc");
  await wait(600);
  assert.deepEqual(page.stored().map((values) => values.title), ["a", "ab", "abc"], "in order, once");
  assert.equal(title(page).value, "abc");
  page.close();
});

await check("The last letter, then a link the answer comes just before: the link waits for that letter", async () => {
  const page = await drawnPage();
  await sending(page, "title", "Titte");
  words(page, "title", "Tittel");
  // The mouse goes down on the link, the answer comes, the button goes up.
  title(page).blur();
  page.release();
  await wait(30);
  let saved;
  assert.equal(await page.press(() => { saved = newest(page, "title"); }), true);
  assert.equal(saved, "Tittel");
  assert.equal(title(page).value, "Tittel");
  page.close();
});

await check("A word in one input while the save of the next is under way, then back: both are saved", async () => {
  const page = await drawnPage();
  await sending(page, "subtitle", "s");
  words(page, "title", "Oslo");
  focus(page, "subtitle");
  page.release();
  await wait(30);
  words(page, "subtitle", "st");
  await askedUntilStored(page, "st");
  await wait(600);
  assert.deepEqual([newest(page, "title"), newest(page, "subtitle")], ["Oslo", "st"]);
  assert.equal(title(page).value, "Oslo");
  page.close();
});

await check("A save that failed, more words, another field and a press: they are saved", async () => {
  const page = await drawnPage();
  page.seen.answer = "broken";
  words(page, "title", "a");
  await wait(500);
  page.seen.answer = "saved";
  words(page, "title", "ab");
  focus(page, "place");
  assert.equal(await page.press(), true);
  await wait(600);
  assert.equal(newest(page, "title"), "ab");
  assert.equal(title(page).value, "ab");
  page.close();
});

await check("The paper was changed elsewhere, more words, another field and Keep mine: they are saved", async () => {
  const page = await drawnPage();
  page.seen.answer = "changed elsewhere";
  words(page, "title", "a");
  await wait(500);
  words(page, "title", "ab");
  focus(page, "place");
  assert.equal(await page.press(), false, "CONTROL: the press hears no");
  page.seen.answer = "saved";
  page.keepMine();
  await askedUntilStored(page, "ab");
  await wait(600);
  assert.equal(title(page).value, "ab");
  page.close();
});

await check("Unsaved words in an input you have left, and the line drops and comes back: they are kept, and a press saves them", async () => {
  const page = await drawnPage();
  words(page, "title", "ab");
  focus(page, "place");
  const { line } = page.seen;
  line.readyState = 3;
  line.onclose({ code: 1006 });
  for (let i = 0; i < 300 && page.seen.line === line; i++) await wait(10);
  await wait(100);
  assert.equal(title(page).value, "ab");
  assert.equal(await page.press(), true);
  assert.equal(newest(page, "title"), "ab");
  assert.equal(page.asks(), false, "saved words need no guard");
  page.close();
});

await check("What another writes is drawn: beside unsaved words at once, and over them once they are saved", async () => {
  const page = await drawnPage();
  words(page, "title", "ab");
  focus(page, "place");
  page.seen.push({ c: { 1: { 1: "theirs" } } });
  await wait(20);
  assert.deepEqual([title(page).value, title(page, "subtitle").value], ["ab", "theirs"]);
  await askedUntilStored(page, "ab");
  await wait(100);
  page.seen.push({ c: { 1: { 0: "theirs too" } } });
  await wait(20);
  assert.equal(title(page).value, "theirs too");
  page.close();
});

await check("Words in a list while a row above is being removed do not go over another row", async () => {
  const remove = '<button type="button" phx-click="inner-array-op" phx-value-action="remove_row" phx-value-index="0"></button>';
  const page = await open(
    fieldBlock(1, HEAD.chips, ["[0]", "[1]", "[2]"].map(drawnField).join("") + remove),
    fieldBlock(2, HEAD.group, drawnField("place")),
  );
  page.seen.push({ c: { 1: { 0: "A", 1: "B", 2: "C" } } });
  await wait(20);
  page.hold();
  page.at(1).form.querySelector("button").click();
  await wait(20);
  words(page, "[1]", "B more");
  focus(page, "place");
  page.seen.push({ c: { 1: { 0: "B", 1: "C", 2: "" } } });
  page.release();
  await wait(20);
  const { request_id } = page.seen.sent.at(-1)[1];
  page.seen.push({ e: [["bp:paper-field-save-result", { request_id, saved: true, rev: 50 }]] });
  await wait(600);
  assert.equal(title(page, "[1]").value, "C");
  assert.ok(page.saved().every((values) => values["[1]"] === "C"), "C is not saved over");
  page.close();
});

// A list's inputs are named by place, so when rows move, a name is another
// row's. Words in a row are never put back: they could be saved over that row.
const UNDO = '<button type="button" data-paper-history-action="undo">Undo</button>';
for (const [list, head, names] of [
  ["a list", HEAD.chips, ["[0]", "[1]", "[2]"]],
  ["a list whose rows have fields", HEAD.rows, ["[0].name", "[1].name", "[2].name"]],
  ["a list in a group", HEAD.group, ["tags[0]", "tags[1]", "tags[2]"]],
]) {
  const drawn = (rows) => ({ c: { 1: { ...rows } } });
  const openList = async (rows) => {
    const page = await open(
      fieldBlock(1, head, names.map(drawnField).join("")),
      fieldBlock(2, HEAD.group, drawnField("place") + UNDO),
    );
    page.seen.strict = true;
    page.seen.push(drawn(rows));
    await wait(20);
    return page;
  };
  const shown = (page) => names.map((name) => title(page, name).value);
  const storedRows = (page) => page.stored().filter((values) => names[0] in values).map((values) => names.map((name) => values[name]));

  for (const [move, theirs] of [["removes the row above", ["B", "C", ""]], ["turns the rows around", ["C", "B2", "A"]]]) {
    await check(`Words in ${list}, and another ${move} before they are sent: Keep mine saves no row over another`, async () => {
      const page = await openList(["A", "B", "C"]);
      words(page, names[1], "B more");
      focus(page, "place");
      page.theirs(drawn(theirs));
      await wait(600);
      assert.deepEqual(shown(page), theirs, "the rows as the other left them");
      assert.ok(page.choice(), "CONTROL: the page asks");
      page.keepMine();
      await wait(600);
      assert.deepEqual(storedRows(page), [theirs]);
      page.close();
    });
  }

  await check(`Words in ${list} while Undo brings a row back, then another field: the row is not saved over`, async () => {
    const page = await openList(["B", "C", ""]);
    words(page, "place", "x");
    await wait(600);
    page.seen.undone = drawn(["A", "B", "C"]);
    page.hold();
    page.at(2).form.querySelector("[data-paper-history-action]").click();
    await wait(20);
    assert.equal(page.seen.sent.at(-1)[0], "paper-history-step", "CONTROL: Undo is on its way");
    words(page, names[0], "B more");
    focus(page, "place");
    await wait(20);
    page.release();
    await wait(900);
    assert.deepEqual(shown(page), ["A", "B", "C"]);
    assert.ok(storedRows(page).every((rows) => rows.join() === "A,B,C"), JSON.stringify(storedRows(page)));
    page.close();
  });
}

await check("Words beside a list in the same group, and the list's own row is being removed: they are saved, and the rows are the server's", async () => {
  const remove = '<button type="button" phx-click="inner-array-op" phx-value-action="remove_row" phx-value-index="0"></button>';
  const page = await open(
    fieldBlock(1, HEAD.group, ["title", "tags[0]", "tags[1]"].map(drawnField).join("") + remove),
    fieldBlock(2, HEAD.group, drawnField("place")),
  );
  page.seen.push({ c: { 1: { 0: "", 1: "A", 2: "B" } } });
  await wait(20);
  page.hold();
  page.at(1).form.querySelector("button").click();
  await wait(20);
  words(page, "tags[0]", "A more");
  words(page, "title", "New words");
  focus(page, "place");
  page.seen.push({ c: { 1: { 1: "B", 2: "" } } });
  page.release();
  await wait(20);
  const { request_id } = page.seen.sent.at(-1)[1];
  page.seen.push({ e: [["bp:paper-field-save-result", { request_id, saved: true, rev: 50 }]] });
  await wait(600);
  assert.deepEqual(page.stored(), [{ title: "New words", "tags[0]": "B", "tags[1]": "" }]);
  assert.equal(title(page).value, "New words");
  assert.equal(page.asks(), false, "saved words need no guard");
  page.close();
});

if (failures) process.exit(1);
console.log("enter in a paper's field stays on the page: all checks passed");
process.exit(0);
