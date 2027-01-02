/**
 * Reader links and the /d/[type]/[slug] route. Run with the web test script
 * so the Node loader resolves the proxy's Next.js imports and path aliases.
 */

import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { getDynamicParam } from "next/dist/shared/lib/router/utils/get-dynamic-param.js";
import { getRouteMatcher } from "next/dist/shared/lib/router/utils/route-matcher.js";
import { getRouteRegex } from "next/dist/shared/lib/router/utils/route-regex.js";
import { NextRequest } from "next/server";
import { jsx } from "react/jsx-runtime";
import ts from "typescript";
import { readerHref } from "../lib/find.ts";
import { metadataFromPreview } from "../lib/preview-metadata.ts";
import { proxy } from "../proxy.ts";

test("encodes a space in the slug", () => {
  assert.equal(readerHref("post", "my post"), "/d/post/my%20post");
});

test("encodes a reserved '#' in the slug", () => {
  assert.equal(readerHref("post", "a#b"), "/d/post/a%23b");
});

test("leaves a plain kebab slug byte-identical (no double-encoding)", () => {
  assert.equal(readerHref("post", "hello-world"), "/d/post/hello-world");
});

// Run the page and generateMetadata without a Next server or a CMS.
const source = new URL("../app/(finder)/d/[type]/[slug]/page.tsx", import.meta.url);
const { outputText } = ts.transpileModule(readFileSync(source, "utf8"), {
  fileName: "page.tsx",
  compilerOptions: {
    module: ts.ModuleKind.CommonJS,
    target: ts.ScriptTarget.ES2022,
    jsx: ts.JsxEmit.ReactJSX,
  },
});

function loadReader() {
  const reads: string[][] = [];
  const modules: Record<string, unknown> = {
    "react/jsx-runtime": { jsx },
    "next/navigation": {
      notFound() {
        throw new Error("not found");
      },
    },
    "@/lib/get-document": {
      getDocument(type: string, slug: string) {
        reads.push([type, slug]);
        return { doc: {} };
      },
    },
    "@/lib/find": { readerHref },
    "@/lib/bp-env": { PUBLIC_API_URL: "https://api.example.test" },
    "@/lib/preview-metadata": { metadataFromPreview },
    "@/components/document-detail": { DocumentDetail: () => null },
  };
  const route = {} as typeof import("../app/(finder)/d/[type]/[slug]/page.tsx");
  new Function("exports", "require", outputText)(route, (id: string) => modules[id]);
  return { reads, page: route.default, metadata: route.generateMetadata };
}

const match = getRouteMatcher(getRouteRegex("/d/[type]/[slug]"));

test("reader links open the same document that supplies the metadata", async () => {
  for (const slug of ["my æøå", "a/b?#", "100%", "keep%20this", "hello-world"]) {
    const { reads, page, metadata } = loadReader();
    const href = readerHref("post", slug);
    const response = proxy(new NextRequest(new URL(href, "https://example.test")));
    assert.equal(response.headers.get("x-middleware-next"), "1");

    // Next 16.3.6 passes matched params to metadata and dynamic segment
    // values to the page. Use its own matcher and encoder for both steps.
    const matched = match(href);
    assert.ok(matched);
    const raw = { type: "post", slug };
    assert.deepEqual(matched, raw);
    const meta = await metadata({ params: Promise.resolve(raw) });
    assert.equal(meta.openGraph?.url, href);

    const segment = (key: string) => {
      const { value } = getDynamicParam(matched, key, "d", null, null);
      assert.ok(typeof value === "string");
      return value;
    };
    const params = { type: segment("type"), slug: segment("slug") };
    const detail = await page({ params: Promise.resolve(params) });
    assert.deepEqual(detail.props, raw);
    assert.deepEqual(reads, [["post", slug], ["post", slug]]);
  }
});

test("invalid escapes and unknown types stop before lookup", async () => {
  const { reads, page } = loadReader();
  for (const params of [
    { type: "post", slug: "%E0%A4" },
    { type: "%", slug: "ok" },
    { type: "%2570ost", slug: "ok" },
  ]) {
    await assert.rejects(page({ params: Promise.resolve(params) }), /not found/);
  }
  assert.deepEqual(reads, []);
});

test("malformed reader paths go to the 404 page before Next matches them", () => {
  for (const path of ["/d/post/%E0%A4", "/d/%ZZ/hello", "/d/post/%"]) {
    const response = proxy(new NextRequest(new URL(path, "https://example.test")));
    assert.equal(response.status, 404);
    assert.equal(
      response.headers.get("x-middleware-rewrite"),
      "https://example.test/404",
    );
  }
});
