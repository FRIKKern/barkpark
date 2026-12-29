import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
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

// Run GraphView's own effects across renders. Stand in for the browser and
// record the labels the canvas receives at construction and on each update.
function mount(delayed = false) {
  const titles: string[] = [];
  const record = (nodes: GraphNode[]) => titles.push(nodes[0].title);
  function renderer(_host: unknown, data: { nodes: GraphNode[] }) {
    record(data.nodes);
    return { update: record, setMatches() {}, setHovered() {} };
  }
  const browser = {
    BarkparkGraphRenderer: delayed ? undefined : renderer,
    addEventListener() {},
  };
  let poll: (() => void) | undefined;
  const refs: { current: unknown }[] = [];
  const deps: unknown[][] = [];
  const effects: (() => void)[] = [];
  let refIndex = 0;
  let effectIndex = 0;
  const hooks = {
    useRef(value: unknown) {
      return (refs[refIndex++] ??= { current: value });
    },
    useMemo: (compute: () => unknown) => compute(),
    useEffect(effect: () => void, next: unknown[]) {
      const prev = deps[effectIndex];
      deps[effectIndex++] = next;
      if (!prev || next.some((v, i) => !Object.is(v, prev[i]))) effects.push(effect);
    },
  };
  const runtime = {
    jsx(_type: unknown, props: { ref?: { current: unknown } }) {
      if (props.ref) props.ref.current ??= {};
    },
    jsxs() {},
  };
  const modules = new Map<string, unknown>([
    ["react", hooks],
    ["react/jsx-runtime", runtime],
    ["next/script", {}],
  ]);
  const load = new Function(
    "exports", "require", "window", "document", "setInterval", "clearInterval",
    outputText + "\nreturn exports.GraphView;",
  );
  const GraphView = load(
    {},
    (id: string) => modules.get(id),
    browser,
    { documentElement: { dataset: {} } },
    (fn: () => void) => {
      poll = fn;
      return 1;
    },
    () => {},
  );

  function render(title: string) {
    refIndex = effectIndex = 0;
    const node = { id: "a", doc_id: "a", type: "guide", title };
    GraphView({ nodes: [node], edges: [], rootId: node.id });
    for (const effect of effects.splice(0)) effect();
  }
  function ready() {
    browser.BarkparkGraphRenderer = renderer;
    assert.ok(poll);
    poll();
  }
  return { render, titles, ready };
}

test("the home graph updates a renamed node once even when its links stay the same", () => {
  const graph = mount();
  graph.render("Old title");
  graph.render("New title");
  graph.render("New title");
  assert.deepEqual(graph.titles, ["Old title", "New title"]);
});

test("a title received while the graph script loads appears on the first draw", () => {
  const graph = mount(true);
  graph.render("Old title");
  graph.render("New title");
  graph.ready();
  assert.deepEqual(graph.titles, ["New title"]);
});
