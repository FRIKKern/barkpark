import assert from "node:assert/strict";
import { JSDOM } from "./jsdom.mjs";

const dom = new JSDOM("<!doctype html><html><head></head><body></body></html>", {
  pretendToBeVisual: true,
  url: "http://localhost/",
});
const { window } = dom;

for (const name of [
  "customElements",
  "CustomEvent",
  "document",
  "DOMParser",
  "Element",
  "Event",
  "EventTarget",
  "HTMLElement",
  "KeyboardEvent",
  "MouseEvent",
  "MutationObserver",
  "Node",
  "NodeFilter",
  "Selection",
  "Text",
]) {
  globalThis[name] = window[name];
}

globalThis.window = window;
globalThis.sessionStorage = window.sessionStorage;
Object.defineProperty(globalThis, "navigator", {
  configurable: true,
  value: window.navigator,
});
globalThis.getComputedStyle = window.getComputedStyle.bind(window);
globalThis.requestAnimationFrame = window.requestAnimationFrame.bind(window);
globalThis.cancelAnimationFrame = window.cancelAnimationFrame.bind(window);
globalThis.CSS ||= { escape: (value) => String(value) };
window.BP_PAPER_EDITOR_NO_INJECT = true;

const fetches = [];
const fetchMock = async (url, options = {}) => {
  fetches.push({ url: String(url), options });

  if (options.method === "POST") {
    return { ok: true, json: async () => ({}) };
  }

  return {
    ok: true,
    json: async () => ({
      searchEventId: "search-event-1",
      documents: [{ _id: "drafts.target-paper", title: "Target paper" }],
    }),
  };
};
globalThis.fetch = fetchMock;
window.fetch = fetchMock;

await import("../../priv/static/assets/bp-search-intel.js");
globalThis.BpSearchIntel = window.BpSearchIntel;
await import("../../priv/static/assets/bp-reference-picker.js");
const { BpPaperCanvas } = await import("../paper-editor/src/canvas/index.js");

assert.equal(customElements.get("bp-paper-canvas"), BpPaperCanvas);
assert.ok(customElements.get("bp-reference-picker"));

const canvas = document.createElement("bp-paper-canvas");
canvas.setAttribute("data-dataset", "production");
canvas.setAttribute("data-scope-prefix", "/w/default/p/default");
canvas.setAttribute("data-picker-browse", "true");
canvas.blocks = [
  {
    id: "public-reference",
    type: "field-reference",
    label: "Related paper",
    fieldName: "relatedPaper",
    refType: "paper",
    value: "",
  },
];

const batches = [];
canvas.addEventListener("bp-canvas-ops", (event) => batches.push(event.detail.ops));
document.body.appendChild(canvas);

try {
  await new Promise((resolve) => setTimeout(resolve, 350));
  batches.length = 0;

  const picker = canvas.querySelector(
    '[data-test-id="paper-field-field-reference"]'
  );
  assert.ok(picker, "the field-reference node mounts the real picker Web Component");
  assert.equal(picker.getAttribute("dataset"), "production");
  assert.equal(picker.getAttribute("scope-prefix"), "/w/default/p/default");
  assert.equal(picker.getAttribute("ref-type"), "paper");

  const input = picker.querySelector(".bp-ref-search-input");
  assert.ok(input, "the picker offers its real typeahead input");
  // A user types into a focused search (the list closes when focus leaves).
  input.focus();
  input.value = "target";
  input.dispatchEvent(new window.Event("input", { bubbles: true }));

  await new Promise((resolve) => setTimeout(resolve, 400));

  const result = picker.querySelector(".bp-ref-dropdown-item");
  assert.ok(result, "the mocked scoped search result renders as a picker option");
  assert.match(result.textContent, /Target paper/);
  // A real mouse press: mousedown keeps focus in the picker, click selects
  // (task-06efa9925540f212 moved selection to click so Enter/Space work).
  result.dispatchEvent(
    new window.MouseEvent("mousedown", { bubbles: true, cancelable: true })
  );
  result.dispatchEvent(new window.MouseEvent("click", { bubbles: true, cancelable: true }));

  canvas.flushPendingChanges();

  assert.deepEqual(batches, [
    [
      {
        op: "patch-block",
        id: "public-reference",
        patch: { value: "target-paper" },
      },
    ],
  ]);
  assert.equal(picker.value, "target-paper", "draft selection stores the canonical id");
  assert.equal(canvas.flushPendingChanges(), false, "a second flush emits no duplicate op");

  const search = fetches.find(({ options }) => options.method !== "POST");
  assert.equal(
    search.url,
    "/w/default/p/default/v1/data/search/production?q=target&perspective=raw&limit=50&preview=1&type=paper"
  );

  console.log("mounted public reference picker search/select/flush regression passed");

  // A stored value's name is read after the field mounts. Each read below waits
  // until the test answers it, so the answer can land after the field moved on.
  const names = { "held-a": "Paper A", "held-b": "Paper B" };
  const reads = [];
  globalThis.fetch = window.fetch = async (url, options = {}) => {
    const { pathname, searchParams } = new URL(String(url), "http://localhost/");
    if (options.method === "POST" || pathname.endsWith("/suggestions")) return fetchMock(url, options);
    const doc = pathname.match(/\/v1\/data\/doc\/[^/]+\/[^/]+\/([^/]+)$/);
    const id = doc ? decodeURIComponent(doc[1]) : searchParams.get("q");
    if (!doc && !names[id]) {
      // What a person typed: the one hit is Paper B.
      const documents = [{ _id: "held-b", _type: "paper", title: names["held-b"] }];
      return { ok: true, json: async () => ({ searchEventId: "search-event-2", documents }) };
    }
    return new Promise((resolve) => reads.push({ id, via: doc ? "doc" : "search", resolve }));
  };
  const settle = (ms = 0) => new Promise((resolve) => setTimeout(resolve, ms));
  const answer = async (id, via = "doc", ok = true) => {
    const at = reads.findIndex((read) => read.id === id && read.via === via);
    assert.notEqual(at, -1, `the field reads the name of ${id} (${via})`);
    const [read] = reads.splice(at, 1);
    const found = { _id: id, _type: "paper", title: names[id] };
    read.resolve({ ok, json: async () => (via === "doc" ? { result: found } : { documents: [found] }) });
    await settle();
  };
  const shown = (field) => field.querySelector(".ref-selected-title")?.textContent;
  const press = (field, label) =>
    [...field.querySelectorAll("button")].find((button) => button.textContent === label).click();
  const pickPaperB = async (field) => {
    press(field, "Change");
    const search = field.querySelector(".bp-ref-search-input");
    search.value = "paper";
    search.dispatchEvent(new window.Event("input", { bubbles: true }));
    await settle(400);
    field.querySelector('[role="option"]').click();
    assert.equal(field.value, "held-b");
    assert.equal(shown(field), "Paper B", "the pick shows its own name");
  };

  // Every case runs, so one run lists all that fail.
  const failures = [];
  const lateName = async (name, run, { types = "paper", desk = false } = {}) => {
    const host = document.createElement("div");
    if (desk) host.className = "dk-edit";
    const field = document.createElement("bp-reference-picker");
    field.setAttribute("ref-type", types);
    field.setAttribute("data-input-id", "related");
    field.setAttribute("value", "held-a");
    host.appendChild(field);
    document.body.appendChild(host);
    try {
      await run(field);
    } catch (error) {
      failures.push(`${name}: ${error.message}`);
    } finally {
      host.remove();
      reads.length = 0;
    }
  };

  await lateName("control: the held document's name lands", async (field) => {
    assert.equal(shown(field), "held-a");
    await answer("held-a");
    assert.equal(shown(field), "Paper A");
  });

  await lateName("a new pick keeps its name when the old one's arrives late", async (field) => {
    await pickPaperB(field);
    await answer("held-a");
    assert.equal(shown(field), "Paper B");
  });

  await lateName("the same for a field that takes several types", async (field) => {
    await pickPaperB(field);
    await answer("held-a", "search");
    assert.equal(shown(field), "Paper B");
  }, { types: "paper,author" });

  await lateName("a value set by the host keeps its name when the old one's arrives late", async (field) => {
    field.value = "held-b";
    await answer("held-b");
    assert.equal(shown(field), "Paper B");
    await answer("held-a");
    assert.equal(shown(field), "Paper B");
  });

  await lateName("a value set by the host never shows the name before it", async (field) => {
    await answer("held-a");
    field.value = "held-b";
    assert.equal(shown(field), "held-b", "its id until its own name is read");
    await answer("held-b");
    assert.equal(shown(field), "Paper B");
  });

  await lateName("a value the desk named before is named again when it comes back", async (field) => {
    const refs = [{ path: "related", id: "held-a", title: "Paper A", type: "paper" }];
    window.dispatchEvent(new window.CustomEvent("phx:desk:ref-targets", { detail: { refs } }));
    await answer("held-a");
    field.value = "held-b";
    await answer("held-b");
    field.value = "held-a";
    await answer("held-a");
    assert.equal(shown(field), "Paper A");
  }, { desk: true });

  await lateName("Cancel shows a name that arrived during Change", async (field) => {
    press(field, "Change");
    await answer("held-a");
    const search = field.querySelector(".bp-ref-search-input");
    assert.ok(search, "the search stays open");
    assert.equal(document.activeElement, search, "and keeps focus");
    press(field, "Cancel");
    assert.equal(field.value, "held-a");
    assert.equal(shown(field), "Paper A");
  });

  await lateName("Cancel shows a draft's name that arrived during Change", async (field) => {
    press(field, "Change");
    // Only a draft holds it: the published read finds nothing, the search does.
    await answer("held-a", "doc", false);
    await answer("held-a", "search");
    press(field, "Cancel");
    assert.equal(shown(field), "Paper A");
  });

  await lateName("control: a name that arrives after Remove leaves the field empty", async (field) => {
    press(field, "Remove");
    await answer("held-a");
    assert.equal(field.value, "");
    assert.equal(shown(field), undefined);
    assert.ok(field.querySelector(".bp-ref-search-input"));
  });

  assert.deepEqual(failures, [], "a reference field only shows the name of the document it holds");
  console.log("reference picker late names: ok");
} finally {
  canvas.remove();
  window.close();
}
