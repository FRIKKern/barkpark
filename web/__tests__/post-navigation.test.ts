import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import dynamicParam from "next/dist/shared/lib/router/utils/get-dynamic-param.js";
import routeMatcher from "next/dist/shared/lib/router/utils/route-matcher.js";
import routeRegex from "next/dist/shared/lib/router/utils/route-regex.js";
import ts from "typescript";
import * as find from "../lib/find.ts";

// Run the components' JSX and event handlers in Node. Capture the props passed
// to each element before any effects, timers or network requests can run.
type Props = Record<string, unknown>;
function loadTsx<T>(file: string, imports: Record<string, unknown>) {
  const path = new URL(file, import.meta.url);
  const source = readFileSync(path, "utf8");
  const { outputText } = ts.transpileModule(source, {
    fileName: path.pathname,
    compilerOptions: {
      module: ts.ModuleKind.CommonJS,
      target: ts.ScriptTarget.ES2022,
      jsx: ts.JsxEmit.ReactJSX,
    },
  });
  const elements: Props[] = [];
  const jsx = (_type: unknown, props: Props) => elements.push(props);
  const exports = {};
  const load = (id: string) => {
    if (id === "react/jsx-runtime") return { jsx, jsxs: jsx };
    assert.ok(id in imports, `Unexpected import: ${id}`);
    return imports[id];
  };
  new Function("exports", "require", outputText)(exports, load);
  return { exports: exports as T, elements };
}

function component(file: string, imports: Record<string, unknown>) {
  type Components = Record<string, (props: Props) => unknown>;
  const { exports, elements } = loadTsx<Components>(
    `../components/${file}.tsx`,
    imports,
  );
  return (name: string, props: Props = {}) => {
    elements.length = 0;
    exports[name](props);
    return elements;
  };
}

async function checkPost(param: string, slug: string, path: string) {
  const lookups: string[][] = [];
  const { exports: page } = loadTsx<
    typeof import("../app/w/[workspace]/p/[project]/posts/[slug]/page")
  >("../app/w/[workspace]/p/[project]/posts/[slug]/page.tsx", {
    "next/navigation": { notFound: () => assert.fail("Unexpected 404") },
    "@/components/post-article": { PostArticle: "article" },
    "@/lib/get-post": {
      getPost: async (...args: string[]) => {
        lookups.push(args);
        return { post: { title: "Example" }, error: null };
      },
    },
  });
  const params = Promise.resolve({
    workspace: "acme",
    project: "news",
    slug: param,
  });
  const metadata = await page.generateMetadata({ params });
  await page.default({ params });
  assert.deepEqual(lookups, [
    [slug, "acme", "news"],
    [slug, "acme", "news"],
  ]);
  assert.equal(metadata.openGraph?.url, path);
}

test("the list, post page and metadata use the same slug", async () => {
  const render = component("posts-list", {
    "next/link": { default: "a" },
    "@/components/empty-state": {},
    "@/lib/posts": { postSlug: (post: Props) => post.slug },
  });
  const match = routeMatcher.getRouteMatcher(
    routeRegex.getRouteRegex("/w/[workspace]/p/[project]/posts/[slug]"),
  );
  const basePath = "/w/acme/p/news/posts";
  for (const slug of ["hello-world", "blå bær/#1?x=2", "100%", "literal%23"]) {
    const rows = render("PostsList", {
      basePath,
      error: null,
      posts: [{ _id: "1", slug }],
    });
    const link = rows.find((row) => String(row.href).startsWith(basePath));
    assert.ok(link);
    const url = new URL(String(link.href), "https://example.org");
    assert.equal(url.search + url.hash, "");
    const params = match(url.pathname);
    assert.ok(params);
    assert.equal(params.slug, slug);
    // App Router encodes the matched value again before passing it to the page.
    const { value } = dynamicParam.getDynamicParam(
      params,
      "slug",
      "d",
      null,
      null,
    );
    assert.ok(typeof value === "string");
    await checkPost(value, slug, url.pathname);
  }
});

test("the post page treats an incomplete percent escape as text", async () => {
  await checkPost("bad%2", "bad%2", "/w/acme/p/news/posts/bad%252");
});

function switcher(loading = false) {
  const pushed: string[] = [];
  // Start with an open switcher and one completed search. Apply input state
  // updates and render again before the debounce can start the next fetch.
  const hit = { id: "1", type: "post", slug: "old", title: "Old" };
  const state: unknown[] = [true, loading ? "new" : "old", [hit], loading, 0];
  let cursor = 0;
  const render = component("quick-switcher", {
    "@/lib/find": find,
    "next/navigation": {
      useRouter: () => ({ push: (url: string) => pushed.push(url) }),
    },
    react: {
      useCallback: (fn: unknown) => fn,
      useMemo: (fn: () => unknown) => fn(),
      useEffect: () => {},
      useId: () => "switcher",
      useRef: (current: unknown) => ({ current }),
      useState: () => {
        const index = cursor++;
        return [state[index], (value: unknown) => (state[index] = value)];
      },
    },
  });
  function view() {
    cursor = 0;
    const rows = render("QuickSwitcher");
    const input = rows.find((row) => row.role === "combobox");
    assert.ok(input);
    const option = rows.find((row) => row.role === "option");
    return {
      change(value: string) {
        (input.onChange as (event: Props) => void)({ target: { value } });
      },
      open(action: string) {
        if (action === "Enter") {
          (input.onKeyDown as (event: Props) => void)({
            key: "Enter",
            preventDefault() {},
          });
        } else {
          (option?.onClick as (() => void) | undefined)?.();
        }
      },
    };
  }
  return { view, pushed };
}

for (const action of ["Enter", "click"]) {
  test(`${action} opens a current quick-switcher result`, () => {
    const { view, pushed } = switcher();
    view().open(action);
    assert.deepEqual(pushed, ["/d/post/old"]);
  });

  test(`${action} cannot open a dimmed result during a fetch`, () => {
    const { view, pushed } = switcher(true);
    view().open(action);
    assert.deepEqual(pushed, []);
  });

  test(`${action} cannot open the previous result after editing the query`, () => {
    for (const value of ["new", ""]) {
      const { view, pushed } = switcher();
      view().change(value);
      view().open(action);
      assert.deepEqual(pushed, []);
    }
  });
}
