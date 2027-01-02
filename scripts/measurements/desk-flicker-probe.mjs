#!/usr/bin/env node
// desk-flicker-probe.mjs — what the desk's panes show, frame by frame, while
// panes open and close (task-32a5956065c81200: "the next pane flickers for a
// moment with content").
//
// It drives a running desk (/_desk) in headless Chrome, records every pane on
// each animation frame, and checks these after each click:
//
//   leaving  a pane the click closes (`data-desk-leaving`) is never drawn.
//   rows     a row never shows a half state: no opacity under 1 and no
//            background on its way between two colours (a transition).
//   title    a document pane's header text, once drawn, does not change.
//   width    a pane that stays open settles once: its x and width change at
//            most one time per click (a document opening beside two lists
//            narrows them to their 321 px minimum, as TanStack's and
//            Sanity's do); a second change is a bounce.
//   frame    a document pane looks the same from the frame bp-desk.js draws
//            at the click until its editor lands: the same header (title and
//            what else it shows, by tag, class and colour), the same bones
//            and form labels, no read-only copy of the form, one pane at its
//            place; and, at any one width it passes while it slides open, the
//            header's sizes and the labels' places hold too.
//   form     a document's frame is shaped like its form (`Desk.DocFrame`,
//            task-701530cce0789b8f): each field label the frame draws is where
//            the editor's same label settles, within 2 px across and down.
//            Run it on a document whose fields are empty: a filled field
//            grows, and moves the labels below it.
//
// It prints the frames and one line per broken check, and exits 1 when a
// check in --checks fails. A MANUAL MEASUREMENT, NOT a CI gate: it needs a
// running server, a signed-in user, and a list with at least two documents.
//
// Run against a local server, opened as localhost (the socket's origin check
// refuses 127.0.0.1): `PORT=4640 PHX_SERVER=true MIX_ENV=test mix phx.server`
// from api/, with a workspace admin and the lists the steps name seeded.
//   node scripts/measurements/desk-flicker-probe.mjs \
//     --base http://localhost:4640 \
//     --desk /w/default/p/default/d/production/studio/_desk \
//     --token-file tokens.txt \
//     --steps "0:Sheets,1:Budget,1:Rota,0:Papers,0:Sheets,1:Budget,close" \
//     --checks leaving,rows,title,width --out frames.txt
//
// --token-file holds magic-link tokens, one per line; each run uses the first
// and removes it (a token signs in once). --steps is "<pane index>:<row text>"
// or "close" (the last pane's close link). --width sets the window's width
// (1400 by default). Playwright is resolved from
// barkpark-studio/e2e (BP_PLAYWRIGHT_FROM overrides the package.json path).
import { createRequire } from "node:module";
import { readFileSync, writeFileSync } from "node:fs";
import { assertBrowserAllowed } from "../../tooling/chrome/no-browser.mjs";

const arg = (name, fallback) => {
  const at = process.argv.indexOf(`--${name}`);
  return at > 0 ? process.argv[at + 1] : fallback;
};

const HOVER = "246,246,248"; // --dk-card-hover: a row under the pointer.

// One action's frames → the checks it breaks. Pure, so it can be read alone.
export function judge(label, frames, checks) {
  const out = [];
  const bad = (check, text) => checks.includes(check) && out.push(`${check}: ${label}: ${text}`);

  for (const f of frames) {
    for (const p of f.panes) {
      if (p.leaving && p.w > 0) bad("leaving", `t=${f.t} pane ${p.index} is closing but drawn at ${p.x}+${p.w}`);
      for (const r of p.rows) {
        if (r.op < 1) bad("rows", `t=${f.t} row "${r.text}" at opacity ${r.op}`);
        const a = r.bg.split(",")[3];
        if (a !== undefined && Number(a) > 0 && Number(a) < 1) bad("rows", `t=${f.t} row "${r.text}" background half drawn (${r.bg})`);
      }
    }
  }

  // A row's background, frame after frame: anything between its first and
  // last colour (other than the pointer's hover) is a transition.
  const seq = new Map();
  for (const f of frames)
    for (const p of f.panes)
      if (!p.leaving)
        for (const r of p.rows) {
          const key = `${p.index}/${r.text}`;
          const s = seq.get(key) || [];
          if (s[s.length - 1] !== r.bg) s.push(r.bg);
          seq.set(key, s);
        }
  for (const [key, s] of seq) {
    const mid = s.slice(1, -1).filter((bg) => bg !== HOVER);
    if (mid.length) bad("rows", `row ${key} passes through ${mid.length} colour(s) between ${s[0]} and ${s[s.length - 1]}`);
  }

  // A pane drawn before the click (by index, kind and title), frame by frame
  // while it stays: one change of x or width is the layout settling, a
  // second is a bounce.
  const first = frames[0];
  for (const p of first ? first.panes.filter((p) => !p.leaving && p.w > 0) : []) {
    const boxes = [];
    for (const f of frames) {
      const q = f.panes.find((q) => q.index === p.index && q.kind === p.kind && q.title === p.title && !q.leaving && q.w > 0);
      if (!q) continue;
      const box = `${q.x}+${q.w}`;
      if (boxes[boxes.length - 1] !== box) boxes.push(box);
    }
    if (boxes.length > 2) bad("width", `pane ${p.index} "${p.title}" moved ${boxes.length - 1} times: ${boxes.join(" -> ")}`);
  }

  // A document pane's header text, from its first frame after the click on
  // (the frame before it may show the document the click replaces).
  const titles = new Map();
  for (const f of frames.slice(1))
    for (const p of f.panes)
      if (p.kind === "doc" && !p.leaving && p.w > 0 && p.title) {
        const s = titles.get(p.index) || [];
        if (s[s.length - 1] !== p.title) s.push(p.title);
        titles.set(p.index, s);
      }
  for (const [index, s] of titles) if (s.length > 1) bad("title", `doc pane ${index} header reads ${s.map((t) => JSON.stringify(t)).join(" -> ")}`);

  // A document pane before its editor: one look from the click's frame on.
  // A pane still sliding open lays it out again at each width it passes (its
  // header's buttons, the labels' x, a container-query step in their y), so
  // WHAT it shows is held across widths and WHERE only at one width
  // (task-5497f61fc1524407).
  const looks = new Map();
  for (const f of frames.slice(1)) {
    const shown = f.panes.filter((p) => p.kind === "doc" && !p.leaving && p.w > 0);
    for (const index of new Set(shown.map((p) => p.index))) {
      const here = shown.filter((p) => p.index === index);
      const s = looks.get(index) || { done: false, what: [], where: new Map() };
      if (s.done) continue;
      if (here.some((p) => p.editor)) {
        s.done = true;
        looks.set(index, s);
        continue;
      }
      if (here.length > 1) bad("frame", `t=${f.t} doc pane ${index} drawn ${here.length} times side by side`);
      const p = here[0];
      const what = JSON.stringify({ title: p.title, head: p.head.replace(/@\d+:\d+x\d+:/g, "@"), bones: p.bones, ro: p.ro, form: p.form.map((l) => l.text) });
      if (s.what[s.what.length - 1] !== what) s.what.push(what);
      const where = JSON.stringify({ head: p.head, form: p.form });
      const at = s.where.get(p.w) || [];
      if (at[at.length - 1] !== where) at.push(where);
      s.where.set(p.w, at);
      looks.set(index, s);
    }
  }
  for (const [index, s] of looks) {
    if (s.what.length > 1) bad("frame", `doc pane ${index} changes before its editor: ${s.what.join(" -> ")}`);
    for (const [w, at] of s.where)
      if (at.length > 1) bad("frame", `doc pane ${index} moves at width ${w} before its editor: ${at.join(" -> ")}`);
  }

  // Each look of a document's frame (its labels, before the editor) against
  // where the editor's labels settle (its last frame), at the same pane
  // width: a pane still sliding open lays its form out narrower.
  const framed = new Map();
  const settled = new Map();
  for (const f of frames.slice(1))
    for (const p of f.panes) {
      if (p.kind !== "doc" || p.leaving || !p.w || !p.form.length) continue;
      if (p.editor) settled.set(p.index, { w: p.w, form: p.form });
      else if (p.bones && !settled.has(p.index)) {
        const s = framed.get(p.index) || [];
        const key = JSON.stringify([p.w, p.form]);
        if (!s.some((x) => x.key === key)) s.push({ t: f.t, key, w: p.w, form: p.form });
        framed.set(p.index, s);
      }
    }
  for (const [index, seen] of framed) {
    const editor = settled.get(index);
    if (!editor) {
      bad("form", `doc pane ${index}: no editor labels to hold the frame against`);
      continue;
    }
    const same = seen.filter((look) => Math.abs(look.w - editor.w) <= 2);
    if (!same.length) bad("form", `doc pane ${index}: its frame is never drawn at the editor's width (${editor.w})`);
    for (const look of same) {
      const left = [...editor.form];
      for (const l of look.form) {
        const at = left.findIndex((e) => e.text === l.text);
        if (at < 0) {
          bad("form", `doc pane ${index} t=${look.t}: "${l.text}" is not in the editor`);
          continue;
        }
        const e = left.splice(at, 1)[0];
        if (Math.abs(e.x - l.x) > 2 || Math.abs(e.y - l.y) > 2)
          bad("form", `doc pane ${index} t=${look.t}: "${l.text}" at ${l.x},${l.y}; the editor's at ${e.x},${e.y}`);
      }
    }
  }

  return out;
}

async function main() {
  const base = arg("base", "http://localhost:4640");
  const desk = arg("desk");
  const tokenFile = arg("token-file");
  const steps = arg("steps", "0:Sheets,1:Budget,1:Rota,0:Papers,0:Sheets,1:Budget,close").split(",");
  const checks = arg("checks", "leaving,rows,title,width,frame,form").split(",");
  const outFile = arg("out");
  if (!desk || !tokenFile) {
    console.error("usage: --desk <desk path> --token-file <file> [--base] [--steps] [--checks] [--out]");
    process.exit(2);
  }

  const pool = readFileSync(tokenFile, "utf8").split("\n").filter(Boolean);
  if (!pool.length) throw new Error(`no token left in ${tokenFile}`);
  writeFileSync(tokenFile, pool.slice(1).join("\n") + "\n");

  assertBrowserAllowed();
  const from = process.env.BP_PLAYWRIGHT_FROM || "/Volumes/SATECHI/github/barkpark-studio/e2e/package.json";
  const { chromium } = createRequire(from)("@playwright/test");
  const browser = await chromium.launch({ channel: "chrome", headless: true });
  const page = await (await browser.newContext({ viewport: { width: Number(arg("width", "1400")), height: 860 } })).newPage();
  await page.goto(`${base}/auth/magic/${pool[0]}`);
  await page.click('form[action^="/auth/magic/"] button');
  await page.waitForURL((url) => !url.pathname.startsWith("/auth/magic/"));
  await page.goto(base + desk);
  await page.waitForSelector("#desk-panes a[data-desk-row]", { timeout: 15000 });
  await page.waitForTimeout(1500);

  await page.evaluate((hover) => {
    window.__frames = [];
    // The frame's labels (`Desk.DocFrame`) and the editor's.
    const LABELS =
      ".dk-docframe :is(.editor-field-label, fieldset > legend, .bp-subfield > .bp-field-label), " +
      "#editor-form :is(.editor-field-label, .editor-field > legend, .bp-field > legend, fieldset.fieldset-group > legend, .bp-subfield > .bp-field-label)";
    window.__hover = hover;
    const t0 = performance.now();
    let last = "";
    const opacity = (el) => {
      let o = 1;
      for (let e = el; e && e.nodeType === 1; e = e.parentElement) o *= Number(getComputedStyle(e).opacity);
      return Math.round(o * 100) / 100;
    };
    const snap = () => {
      const root = document.getElementById("desk-panes");
      const panes = root ? [...root.children].filter((el) => el.hasAttribute("data-pane-index")) : [];
      const shot = panes.map((el) => {
        const r = el.getBoundingClientRect();
        return {
          index: Number(el.getAttribute("data-pane-index")),
          kind: el.getAttribute("data-pane-kind"),
          id: el.id || (el.hasAttribute("data-desk-skeleton") ? "(skeleton)" : "?"),
          leaving: el.hasAttribute("data-desk-leaving"),
          x: Math.round(r.x),
          w: Math.round(r.width),
          title: (el.querySelector(".pane-header-title")?.textContent || "").replace(/\s+/g, " ").trim(),
          bones: !!el.querySelector(".dk-skeleton"),
          ro: !!el.querySelector("[data-desk-read-only]"),
          // What the header shows: each visible child by tag, class and size.
          head: [...(el.querySelector(".pane-header")?.children || [])]
            .filter((c) => c.getClientRects().length && getComputedStyle(c).visibility !== "hidden")
            .map((c) => {
              const b = c.getBoundingClientRect();
              const s = getComputedStyle(c);
              const ink = `${s.color}/${s.backgroundColor}/${s.opacity}`.replace(/rgba?\(|\)| /g, "");
              return `${c.tagName.toLowerCase()}.${[...c.classList].join(".")}@${Math.round(b.x - r.x)}:${Math.round(b.width)}x${Math.round(b.height)}:${ink}`;
            })
            .join(" "),
          editor: el.hasAttribute("data-pane-editing"),
          // A document's field labels, the frame's or the editor's: text and
          // place in the pane.
          form:
            el.getAttribute("data-pane-kind") === "doc"
              ? [...el.querySelectorAll(LABELS)].slice(0, 24).map((l) => {
                  const b = l.getBoundingClientRect();
                  const text = [...l.childNodes]
                    .filter((n) => !(n.nodeType === 1 && n.matches(".field-required, .sr-only, svg")))
                    .map((n) => n.textContent)
                    .join("")
                    .replace(/\s+/g, " ")
                    .trim();
                  return { text, x: Math.round(b.x - r.x), y: Math.round(b.y - r.y) };
                })
              : [],
          rows: [...el.querySelectorAll("a[data-desk-row]")].map((a) => ({
            text: (a.querySelector(".dk-row-title, .pane-item-label")?.textContent || a.textContent).replace(/\s+/g, " ").trim().slice(0, 24),
            op: opacity(a),
            bg: getComputedStyle(a).backgroundColor.replace(/rgba?\(|\)| /g, ""),
          })),
        };
      });
      const key = JSON.stringify(shot);
      if (key !== last) {
        window.__frames.push({ t: Math.round(performance.now() - t0), panes: shot });
        last = key;
      }
      requestAnimationFrame(snap);
    };
    requestAnimationFrame(snap);
  }, HOVER);

  const actions = [];
  for (const step of steps) {
    let from = await page.evaluate(() => window.__frames.length);
    let label = step;
    if (step === "close") {
      label = "close the last pane";
      await page.evaluate(() => {
        const links = [...document.querySelectorAll('#desk-panes > [data-pane-index]:not([data-desk-leaving]) a[aria-label^="Close"]')].filter((a) => a.getClientRects().length);
        links[links.length - 1]?.click();
      });
    } else {
      const [index, text] = step.split(":");
      label = `click "${text}" in pane ${index}`;
      const row = page.locator(`#desk-panes > [data-pane-index="${index}"]:not([data-desk-leaving]) a[data-desk-row]`, { hasText: text }).first();
      if (!(await row.count())) throw new Error(`no row "${text}" in pane ${index}: the steps do not fit this desk`);
      // The pointer rests on the row first, as a person's does: the hover's
      // read ahead (`warm`) is part of what a click shows.
      await row.hover();
      await page.waitForTimeout(300);
      from = await page.evaluate(() => window.__frames.length);
      await row.click();
    }
    await page.waitForTimeout(1500);
    const frames = await page.evaluate((n) => window.__frames.slice(n), from);
    // The frame before the click is the action's first.
    const before = await page.evaluate((n) => window.__frames[n - 1], from);
    actions.push({ label, frames: before ? [before, ...frames] : frames });
  }
  await browser.close();

  const lines = [];
  const broken = [];
  for (const a of actions) {
    lines.push(`=== ${a.label}`);
    for (const f of a.frames) {
      lines.push(`t=${f.t}ms`);
      for (const p of f.panes) {
        const rows = p.rows.map((r) => `${r.text}{${r.op === 1 ? "" : "op" + r.op + " "}${r.bg}}`).join(" ");
        const marks = [p.leaving && "LEAVING", p.bones && "bones", p.ro && "READONLY", p.editor && "editor", p.form.length && `form:${p.form.map((l) => `${l.text}@${l.x},${l.y}`).join("|")}`].filter(Boolean).join(" ");
        lines.push(`  ${p.index} ${p.kind} ${p.id} ${p.x}+${p.w} ${marks} [${p.title}] {${p.head}} ${rows}`);
      }
    }
    broken.push(...judge(a.label, a.frames, checks));
  }
  if (outFile) writeFileSync(outFile, lines.join("\n") + "\n");
  else console.log(lines.join("\n"));

  for (const check of checks) {
    const mine = broken.filter((b) => b.startsWith(check + ":"));
    console.log(`${mine.length ? "FAIL" : "PASS"} ${check} (${mine.length})`);
    mine.slice(0, 8).forEach((b) => console.log("  " + b));
  }
  process.exit(broken.length ? 1 : 0);
}

if (import.meta.url === `file://${process.argv[1]}`) await main();
