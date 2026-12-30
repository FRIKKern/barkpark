import assert from "node:assert/strict";
import { existsSync } from "node:fs";
import { register } from "node:module";
import { test } from "node:test";
import { pushes, unmount } from "./__test-live-search.mjs";

register(new URL("./__test-live-search.mjs", import.meta.url));
Object.assign(globalThis, { window: {} });
process.env.NEXT_PUBLIC_BARKPARK_WS_URL = "https://example.invalid/socket";
process.env.NEXT_PUBLIC_BARKPARK_WS_TOKEN = "demo";

const astro = new URL("../../astro-search-starter/src/finder/lib/use-live-search.ts", import.meta.url);
const starters = [new URL("./use-live-search.ts", import.meta.url)];
if (existsSync(astro)) starters.push(astro); // Also run the copy in a repository checkout.

for (const url of starters) {
  const name = url === astro ? "Astro" : "Next";
  const { useLiveSearch } = await import(url.href);
  function open() {
    pushes.length = 0;
    const { search } = useLiveSearch();
    return (q: string, signal?: AbortSignal) => search({ q, engine: "postgres", browse: !q, signal });
  }

  for (const event of ["ok", "error", "timeout"]) {
    test(`${name}: late oak ${event} cannot replace birch`, async () => {
      const search = open();
      const oak = search("oak");
      const birch = search("birch");
      pushes[1].ok({ hits: ["Birch"] });
      assert.deepEqual((await birch).hits, ["Birch"]);
      pushes[0][event]({});
      await assert.rejects(oak, { name: "AbortError" });
    });

    test(`${name}: clearing before the debounced browse ignores oak ${event}`, async () => {
      const search = open();
      const ctrl = new AbortController();
      const oak = search("oak", ctrl.signal);
      ctrl.abort();
      pushes[0][event]({});
      await assert.rejects(oak, { name: "AbortError" });
      const browse = search("");
      pushes[1].ok({ hits: ["All"] });
      assert.deepEqual((await browse).hits, ["All"]);
    });
  }

  test(`${name}: unmount invalidates a pending search`, async () => {
    const oak = open()("oak");
    unmount();
    pushes[0].timeout();
    await assert.rejects(oak, { name: "AbortError" });
  });

  test(`${name}: an earlier failure leaves the newest request to report its own error`, async () => {
    const search = open();
    const old = search("oak");
    const latest = search("birch");
    pushes[0].error({});
    await assert.rejects(old, { name: "AbortError" });
    pushes[1].error("unavailable");
    await assert.rejects(latest, /live search error: "unavailable"/);
  });

  test(`${name}: a follow-up request for the same query can time out`, async () => {
    const search = open();
    const first = search("birch");
    pushes[0].ok({ hits: ["Birch"] });
    await first;
    const repeat = search("birch");
    pushes[1].timeout();
    await assert.rejects(repeat, /live search timed out/);
  });
}
