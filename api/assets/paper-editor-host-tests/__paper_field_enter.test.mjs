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

async function open(...blocks) {
  const before = `<main class="bp-paper-editor" data-paper-doc-key="paper:a" data-paper-rev="r1">`;
  const statics = [before, ...blocks.slice(1).map(() => ""), "</main>"];
  // Each block is a LiveComponent of its own, as in Studio.
  const rendered = { s: statics, c: {} };
  blocks.forEach((html, i) => {
    rendered[i] = i + 1;
    rendered.c[i + 1] = { s: [html], r: 1 };
  });
  const page = new JSDOM(
    `<!doctype html><body><div id="phx-1" data-phx-main data-phx-session="s" data-phx-static="t">${before}${blocks.join("")}</main></div></body>`,
    { url: "http://studio.test/studio/production/paper/a?desk=d", runScripts: "outside-only", pretendToBeVisual: true },
  );
  const w = page.window;
  const seen = { left: 0, sent: [], stored: new Map(), answer: "saved" };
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
      setTimeout(() => { this.readyState = 1; this.onopen({}); }, 0);
    }
    send(message) {
      const [joinRef, ref, topic, event, payload] = JSON.parse(message);
      let response = {};
      let status = "ok";
      if (event === "phx_join") response = { rendered, liveview_version: w.LiveView.LiveSocket.prototype.version() };
      if (event === "event") {
        response = { diff: {} };
        seen.sent.push([payload.event, payload.value]);
        if (payload.event === "inner-flush") {
          const { request_id, values } = payload.value;
          if (seen.answer === "broken") status = "error";
          else {
            // Like the server, one request sent twice is stored once.
            if (seen.answer === "saved" && !seen.stored.has(request_id)) {
              seen.stored.set(request_id, values);
              rev++;
            }
            response.diff.e = [["bp:paper-field-save-result", seen.answer === "saved"
              ? { request_id, saved: true, rev: `r${rev}` }
              : { request_id, saved: false, conflict: true, current_rev: "r99" }]];
          }
        }
      }
      setTimeout(() => {
        if (this.readyState === 1) {
          this.onmessage({ data: JSON.stringify([joinRef, ref, topic, "phx_reply", { status, response }]) });
        }
      }, 1);
    }
    close() { this.readyState = 3; }
  }
  for (const script of [phoenix, liveView, paperHookSource]) w.eval(script);
  // The page is ready when every block's hook is on, however slow the machine.
  const bridge = w.BarkparkPaperEditorHooks.BarkparkFieldBridge;
  let ready = 0;
  new w.LiveView.LiveSocket("/live", w.Phoenix.Socket, {
    params: {},
    transport: Network,
    hooks: {
      ...w.BarkparkPaperEditorHooks,
      BarkparkFieldBridge: { ...bridge, mounted() { bridge.mounted.call(this); ready++; } },
    },
  }).connect();
  for (let i = 0; i < 1000 && ready < blocks.length; i++) await wait(10);
  assert.equal(ready, blocks.length, "CONTROL: every block's hook is on");
  const at = (cid) => w.document.querySelector(`#block-${cid}-form input:not([type="hidden"])`);
  return {
    seen,
    asks,
    at,
    close: () => w.close(),
    saved: () => seen.sent.filter(([event]) => event === "inner-flush").map(([, value]) => value.values),
    stored: () => [...seen.stored.values()],
    // What Publish waits for: true, false, or "no answer".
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

if (failures) process.exit(1);
console.log("enter in a paper's field stays on the page: all checks passed");
process.exit(0);
