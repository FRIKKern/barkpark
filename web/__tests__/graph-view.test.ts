import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { runInNewContext } from "node:vm";
import ts from "typescript";
import type { GraphNode } from "../lib/graph.ts";

const source = readFileSync(new URL("../components/graph-view.tsx", import.meta.url), "utf8");
const { outputText } = ts.transpileModule(source, {
  fileName: "graph-view.tsx",
  compilerOptions: {
    jsx: ts.JsxEmit.ReactJSX,
    module: ts.ModuleKind.CommonJS,
    target: ts.ScriptTarget.ES2022,
  },
});

const script = readFileSync(new URL("../public/bp-graph.js", import.meta.url), "utf8");

// The real renderer handles focus, hit testing and dragging. Reduced motion
// makes focus center a node synchronously, without needing a paint loop.
class ElementStub {
  style = {};
  children: ElementStub[] = [];
  parentNode?: ElementStub;
  attributes = new Map<string, string>();
  listeners = new Map<string, (event: object) => void>();
  textContent = "";
  tag: string;
  constructor(tag: string) { this.tag = tag; }
  setAttribute(key: string, value: string) { this.attributes.set(key, value); }
  set innerHTML(value: string) { if (!value) this.children = []; }
  appendChild(child: ElementStub) { this.children.push(child); child.parentNode = this; }
  removeChild(child: ElementStub) { this.children.splice(this.children.indexOf(child), 1); }
  addEventListener(name: string, fn: (event: object) => void) { this.listeners.set(name, fn); }
  removeEventListener(name: string) { this.listeners.delete(name); }
  fire(name: string, event = {}) { this.listeners.get(name)?.({ preventDefault() {}, ...event }); }
  focus() { this.fire("focus"); }
  getBoundingClientRect() { return { width: 800, height: 600, left: 0, top: 0 }; }
  getContext() { return {}; }
}

type ScriptProps = { onError?: () => void; onReady?: () => void; onLoad?: () => void };

function mount(mode: "immediate" | "delayed" | "real" | "no-canvas" | "throws" = "immediate") {
  const titles: string[] = [];
  const record = (nodes: GraphNode[]) => titles.push(nodes[0].title);
  function renderer(_host: unknown, data: { nodes: GraphNode[] }) {
    if (mode === "throws") throw new Error("renderer failed");
    record(data.nodes);
    return { update: record, setMatches() {}, setHovered() {}, destroy() {} };
  }
  const host = new ElementStub("div");
  const browser = {
    BarkparkGraphRenderer: mode === "delayed" ? undefined : renderer,
    addEventListener() {},
    removeEventListener() {},
    matchMedia: (q: string) => ({ matches: q.includes("reduced-motion") }),
  };
  let announce: (() => void) | undefined;
  if (mode === "real" || mode === "no-canvas") {
    runInNewContext(script, {
      window: browser,
      document: {
        createElement(tag: string) {
          const el = new ElementStub(tag);
          if (mode === "no-canvas") Object.assign(el, { getContext: () => null });
          return el;
        },
      },
      getComputedStyle: () => ({ position: "relative" }),
      requestAnimationFrame() {},
      setTimeout(fn: () => void) { announce = fn; return 1; },
      clearTimeout() {},
    });
  }

  let timeout: (() => void) | undefined;
  let poll: (() => void) | undefined;
  let props: ScriptProps = {};
  let status = "";
  const refs: { current: unknown }[] = [];
  const deps: unknown[][] = [];
  const effects: (() => void)[] = [];
  const cleanups: Array<void | (() => void)> = [];
  let refIndex = 0;
  let effectIndex = 0;
  const hooks = {
    useRef(value: unknown) {
      return (refs[refIndex++] ??= { current: value });
    },
    useState(initial: unknown) {
      const state = hooks.useRef(undefined);
      if (state.current === undefined) state.current = typeof initial === "function" ? initial() : initial;
      return [state.current, (value: unknown) => { state.current = value; }];
    },
    useMemo: (compute: () => unknown) => compute(),
    useEffect(effect: () => void | (() => void), next: unknown[]) {
      const i = effectIndex++;
      const prev = deps[i];
      deps[i] = next;
      if (!prev || next.some((v, j) => !Object.is(v, prev[j]))) {
        effects.push(() => { cleanups[i]?.(); cleanups[i] = effect(); });
      }
    },
  };
  const Script = Symbol("Script");
  function jsx(type: unknown, p: ScriptProps & {
    ref?: { current: unknown }; role?: string; children?: string;
  }) {
    if (type === Script) props = p;
    if (p.ref) p.ref.current = host;
    if (p.role === "status") status = String(p.children);
  }
  const modules = new Map<string, unknown>([
    ["react", hooks],
    ["react/jsx-runtime", { jsx, jsxs: jsx }],
    ["next/script", { default: Script }],
  ]);
  const load = new Function(
    "exports", "require", "window", "document", "setInterval", "clearInterval",
    "setTimeout", "clearTimeout", outputText + "\nreturn exports.GraphView;",
  );
  const GraphView = load(
    {},
    (id: string) => modules.get(id),
    browser,
    { documentElement: { dataset: {} } },
    (fn: () => void) => { poll = fn; return 1; },
    () => { poll = undefined; },
    (fn: () => void) => { timeout = fn; return 2; },
    () => { timeout = undefined; },
  );

  const opened: string[] = [];
  const hovered: string[] = [];
  function render(title: string, sibling = false) {
    refIndex = effectIndex = 0;
    status = "";
    const node = (id: string, title: string) => ({ id, doc_id: id, type: "guide", title });
    const nodes = [node("a", title), node("root", "Root")];
    if (sibling) nodes.push(node("b", "Beta"));
    GraphView({
      nodes, rootId: "root",
      edges: nodes.filter(n => n.id !== "root").map(n => ({ from_id: "root", to_id: n.id })),
      onNodeClick: (n: GraphNode) => opened.push(n.title),
      onNodeHover: (n: GraphNode | null) => hovered.push(n?.title ?? ""),
    });
    for (const effect of effects.splice(0)) effect();
    return status;
  }
  function ready() {
    browser.BarkparkGraphRenderer = renderer;
    props.onLoad?.();
    props.onReady?.();
    poll?.();
  }
  // The renderer appears on window, but Script never calls onLoad or onReady again.
  function arrive() {
    browser.BarkparkGraphRenderer = renderer;
    poll?.();
  }
  // Behind the hint, keep looking for a missing script but never retry a broken one.
  function fallback(looking: boolean) {
    assert.match(render("Alpha"), /graph is unavailable.*search on the left/i);
    assert.equal(poll !== undefined, looking);
    assert.equal(timeout, undefined);
  }
  return {
    render, titles, ready, arrive, fallback, host, opened, hovered,
    fail: () => props.onError?.(), missing: () => props.onReady?.(),
    expire: () => timeout?.(), announce: () => announce?.(),
  };
}

test("the home graph updates a renamed node once even when its links stay the same", () => {
  const graph = mount();
  graph.render("Old title");
  graph.render("New title");
  graph.render("New title");
  assert.deepEqual(graph.titles, ["Old title", "New title"]);
});

test("a title received while the graph script loads appears on the first draw", () => {
  const graph = mount("delayed");
  graph.render("Old title");
  graph.render("New title");
  graph.ready();
  assert.equal(graph.render("New title"), "");
  assert.deepEqual(graph.titles, ["New title"]);
});

for (const event of ["fail", "missing", "expire"] as const) {
  test(`the finder remains a way forward when the graph script reports ${event}`, () => {
    const graph = mount("delayed");
    graph.render("Alpha");
    graph[event]();
    graph.fallback(true);
  });
}

// On a third visit during one download, next/script calls onReady at once and
// never calls onLoad.
test("the graph replaces the hint when the script arrives without another load event", () => {
  const graph = mount("delayed");
  graph.render("Alpha");
  graph.missing();
  assert.match(graph.render("Alpha"), /graph is unavailable/i);
  graph.arrive();
  assert.equal(graph.render("Zulu"), "");
  assert.deepEqual(graph.titles, ["Zulu"]);
});

for (const mode of ["no-canvas", "throws"] as const) {
  test(`graph startup failure shows a way forward (${mode})`, () => {
    const graph = mount(mode);
    graph.render("Alpha");
    graph.fallback(false);
  });
}

test("a slow script can still draw after the fallback appears", () => {
  const graph = mount("delayed");
  graph.render("Alpha");
  graph.expire();
  graph.fallback(true);
  graph.ready();
  assert.equal(graph.render("Zulu"), "");
  assert.deepEqual(graph.titles, ["Zulu"]);
});

test("renaming a focused sibling preserves the tree item, zoom control and keyboard target", () => {
  const graph = mount("real");
  graph.render("Alpha", true);
  const tree = graph.host.children.find(el => el.attributes.get("role") === "tree")!;
  const zoom = () => graph.host.children.flatMap(el => el.children)
    .flatMap(el => el.children).find(el => el.attributes.get("aria-label") === "Zoom in");
  const button = zoom();
  assert.ok(button);
  tree.children[0].focus();
  tree.children[0].fire("keydown", { key: "ArrowDown" });
  const focused = tree.children[1];
  assert.match(focused.attributes.get("aria-label")!, /^Alpha\./);
  graph.render("Zulu", true);
  assert.equal(tree.children[1], focused);
  assert.equal(zoom(), button);
  assert.match(focused.attributes.get("aria-label")!, /^Zulu\./);
  graph.announce();
  const live = graph.host.children.find(el => el.attributes.has("aria-live"))!;
  assert.match(live.textContent, /Focused: Zulu/);
  focused.fire("keydown", { key: "Enter" });
  focused.fire("keydown", { key: "ArrowDown" });
  assert.equal(tree.children[2].attributes.get("tabindex"), "0");
  assert.deepEqual(graph.opened, ["Zulu"]);
});

test("a renamed node follows the drag and stays where it was dropped", () => {
  const graph = mount("real");
  graph.render("Alpha");
  const canvas = graph.host.children.find(el => el.tag === "canvas")!;
  const tree = graph.host.children.find(el => el.attributes.get("role") === "tree")!;
  tree.children[1].focus();
  canvas.fire("pointerdown", { button: 0, clientX: 400, clientY: 300 });
  graph.render("Beta");
  const end = { clientX: 200, clientY: 220 };
  canvas.fire("pointermove", end);
  canvas.fire("pointerup", end);
  canvas.fire("pointermove", end);
  assert.deepEqual(graph.hovered, ["Beta"]);
  canvas.fire("pointerleave");
  graph.render("Zulu");
  canvas.fire("pointermove", end);
  assert.deepEqual(graph.hovered, ["Beta", "", "Zulu"]);
});
