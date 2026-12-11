#!/usr/bin/env node
// desk-click-to-content.mjs — how long a desk row click takes to show the
// document's real content (task-9ab81c8272e0aa6b, /papers/desk-schema-skeleton).
//
// It drives a running desk (/_desk/<type>) in headless Chrome and times each
// click from the row's `click` event to two moments, read on animation frames:
//
//   frame    the clicked document's pane is drawn (the frame or the bones).
//   content  that pane holds the editor (`data-pane-editing`) and no bones:
//            the document's own fields are on screen.
//
// Four series, each over `--n` clicks (10 by default):
//
//   cold         a new browser (empty cache, new socket) per click; the row
//                is one no earlier click opened.
//   cold-hover   the same, with the pointer resting `--hover` ms (300) on the
//                row first, so the desk's hover read (`warm`) has started.
//   warm         one page; each click re-opens a document this page opened
//                before, with no pointer rest.
//   warm-hover   the same, with the pointer rest.
//
// A MANUAL MEASUREMENT, NOT a CI gate. Run against a local server opened as
// localhost (the socket's origin check refuses 127.0.0.1), with a type whose
// rows are titled "<prefix> 01" .. "<prefix> NN":
//   node scripts/measurements/desk-click-to-content.mjs \
//     --base http://localhost:4741 \
//     --desk /w/default/p/default/d/production/studio/_desk/spd_post \
//     --prefix "Speed post" --token-file tokens.txt --out result.json
//
// --token-file holds magic-link tokens, one per line; each browser uses one
// and removes it (a token signs in once): 2 × n + 1 are used. Playwright is
// resolved from barkpark-studio/e2e (BP_PLAYWRIGHT_FROM overrides).
import { createRequire } from "node:module";
import { readFileSync, writeFileSync } from "node:fs";
import { assertBrowserAllowed } from "../../tooling/chrome/no-browser.mjs";

const arg = (name, fallback) => {
  const at = process.argv.indexOf(`--${name}`);
  return at > 0 ? process.argv[at + 1] : fallback;
};

const base = arg("base", "http://localhost:4741");
const desk = arg("desk");
const prefix = arg("prefix", "Speed post");
const tokenFile = arg("token-file");
const n = Number(arg("n", "10"));
const hoverMs = Number(arg("hover", "300"));
const outFile = arg("out");
const series = arg("series", "cold,cold-hover,warm,warm-hover").split(",");
if (!desk || !tokenFile) {
  console.error("usage: --desk <list path> --token-file <file> [--base] [--prefix] [--n] [--hover] [--series] [--out]");
  process.exit(2);
}

assertBrowserAllowed();
const from = process.env.BP_PLAYWRIGHT_FROM || "/Volumes/SATECHI/github/barkpark-studio/e2e/package.json";
const { chromium } = createRequire(from)("@playwright/test");

function token() {
  const pool = readFileSync(tokenFile, "utf8").split("\n").filter(Boolean);
  if (!pool.length) throw new Error(`no token left in ${tokenFile}`);
  writeFileSync(tokenFile, pool.slice(1).join("\n") + "\n");
  return pool[0];
}

const title = (i) => `${prefix} ${String(i).padStart(2, "0")}`;

// In the page: time from a row's click to the moments above, for the pane
// whose header shows `want`.
const WATCH = () => {
  window.__clicks = [];
  document.addEventListener(
    "click",
    (e) => {
      const row = e.target.closest && e.target.closest("a[data-desk-row]");
      if (!row) return;
      const want = (row.getAttribute("data-desk-title") || row.textContent).replace(/\s+/g, " ").trim();
      const rec = { want, t0: performance.now(), frame: null, content: null };
      window.__clicks.push(rec);
      const look = () => {
        const panes = [...document.querySelectorAll("#desk-panes > [data-pane-index]:not([data-desk-leaving])")];
        const pane = panes.filter((p) => p.getAttribute("data-pane-kind") === "doc").pop();
        const head = pane && (pane.querySelector(".pane-header-title")?.textContent || "").replace(/\s+/g, " ").trim();
        const now = performance.now();
        if (pane && head === want) {
          if (rec.frame === null) rec.frame = now - rec.t0;
          if (pane.hasAttribute("data-pane-editing") && !pane.querySelector(".dk-skeleton")) {
            rec.content = now - rec.t0;
            return;
          }
        }
        if (now - rec.t0 < 15000) requestAnimationFrame(look);
      };
      requestAnimationFrame(look);
    },
    true
  );
};

async function open(browser) {
  const context = await browser.newContext({ viewport: { width: 1400, height: 860 } });
  const page = await context.newPage();
  await page.goto(`${base}/auth/magic/${token()}`);
  await page.goto(base + desk);
  await page.waitForSelector("#desk-panes a[data-desk-row]", { timeout: 15000 });
  // The socket is up and the first reads have landed.
  await page.waitForSelector("[data-phx-main].phx-connected", { timeout: 15000 });
  await page.waitForTimeout(1000);
  await page.evaluate(WATCH);
  return { context, page };
}

async function click(page, text, rest) {
  const row = page.locator('#desk-panes a[data-desk-row]', { hasText: text }).first();
  if (!(await row.count())) throw new Error(`no row "${text}": seed the type first`);
  await row.scrollIntoViewIfNeeded();
  if (rest) {
    await row.hover();
    await page.waitForTimeout(rest);
  }
  await row.click();
  await page.waitForFunction(() => {
    const c = window.__clicks[window.__clicks.length - 1];
    return !!c && c.content !== null;
  }, null, { timeout: 15000, polling: 50 });
  const c = await page.evaluate(() => window.__clicks[window.__clicks.length - 1]);
  if (c.want !== text) throw new Error(`clicked "${c.want}", wanted "${text}"`);
  return { doc: text, frame_ms: Math.round(c.frame), content_ms: Math.round(c.content) };
}

function stats(xs) {
  const s = [...xs].sort((a, b) => a - b);
  const q = (p) => s[Math.min(s.length - 1, Math.ceil(p * s.length) - 1)];
  return { n: s.length, min: s[0], median: q(0.5), p90: q(0.9), max: s[s.length - 1] };
}

const browserOpts = { channel: "chrome", headless: true };
const results = {};
let next = 1;

for (const name of series) {
  const rest = name.endsWith("-hover") ? hoverMs : 0;
  const clicks = [];
  if (name.startsWith("cold")) {
    for (let i = 0; i < n; i++) {
      // A new browser: no HTTP cache, no socket, no hover read from before.
      const browser = await chromium.launch(browserOpts);
      const { page } = await open(browser);
      clicks.push(await click(page, title(next++), rest));
      await browser.close();
    }
  } else {
    const browser = await chromium.launch(browserOpts);
    const { page } = await open(browser);
    // Each document is opened once first, then re-opened; only the re-opens count.
    const docs = Array.from({ length: Math.min(5, n) }, () => title(next++));
    for (const d of docs) await click(page, d, 0);
    for (let i = 0; i < n; i++) {
      await page.waitForTimeout(300);
      clicks.push(await click(page, docs[(i + 1) % docs.length], rest));
    }
    await browser.close();
  }
  results[name] = {
    hover_rest_ms: rest,
    clicks,
    frame_ms: stats(clicks.map((c) => c.frame_ms)),
    content_ms: stats(clicks.map((c) => c.content_ms)),
  };
  const r = results[name];
  console.log(
    `${name.padEnd(11)} content median ${r.content_ms.median} ms, p90 ${r.content_ms.p90} ms (min ${r.content_ms.min}, max ${r.content_ms.max}); frame median ${r.frame_ms.median} ms`
  );
}

if (outFile) writeFileSync(outFile, JSON.stringify({ base, desk, taken_utc: new Date().toISOString(), results }, null, 1) + "\n");
