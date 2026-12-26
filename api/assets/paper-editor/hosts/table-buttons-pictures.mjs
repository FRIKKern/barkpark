#!/usr/bin/env node
// Pictures of the table's row and column buttons on main and with the change, at phone and desktop
// width, and a check of what each picture shows.
//
//   BP_CHROME=/path/to/chrome-headless-shell node hosts/table-buttons-pictures.mjs <empty output folder>
//
// Run from api/assets/paper-editor after `npm ci`. One run takes both versions: each is taken out of
// git into its own temporary folder, built there with that version's own scripts/build-local.mjs, and
// shown on that version's own src/canvas/__harness_generic.html. Nothing in the repository is written.
//
// Presses are real mouse presses, undo is a real key press. The orange outline round the caret's cell
// is drawn by this script, not by the editor; the file names say so.
// Exits 1 when a picture does not show what it should, and stops itself after 14 minutes.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import path from "node:path";
import { setTimeout as pause } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { evaluate, launchChrome, waitFor } from "./browser.mjs";

const SELF = fileURLToPath(import.meta.url);
const PACKAGE = path.resolve(path.dirname(SELF), "..");
const PACKAGE_PATH = "api/assets/paper-editor";
const LIMIT_MS = 14 * 60_000;

export const VERSIONS = {
  before: "fa372c9b874e7a9d30c19ce36fa37d23f86ca7ba",
  after: "529a04ea60869decfa62b362edc6e9475c0618a9",
};
export const SIZES = [[390, 844], [1440, 900]];

// ── the table, in made-up words ──────────────────────────────────────────────
const cells = (...words) => words.map((value) => (value ? [{ type: "text", value }] : []));
const page = (rows, extra = {}) => ({
  version: 1,
  blocks: [
    { id: "intro", type: "paragraph", content: [{ type: "text", value: "Fruit at the market this week." }] },
    { id: "fruit", type: "table", head: cells("Fruit", "Price", "Shop"), rows, ...extra },
  ],
});
export const FIXTURES = {
  plain: page([cells("pear", "4", "north"), cells("plum", "7", "south"), cells("fig", "9", "west"), cells("quince", "3", "east"), cells("cherry", "6", "harbour")]),
  merged: page([cells("pear", "4", "north"), cells("plum", "7", "south"), cells("", "9", "west"), cells("quince", "3", "east"), cells("cherry", "6", "harbour")],
    { spans: [{ row: 1, col: 0, colspan: 1, rowspan: 2 }] }),
};

// What the page must show, a line for each row; "-" is an empty cell.
const HEAD = "Fruit | Price | Shop";
const [PEAR, PLUM, FIG, QUINCE, CHERRY] = ["pear | 4 | north", "plum | 7 | south", "fig | 9 | west", "quince | 3 | east", "cherry | 6 | harbour"];
const START = [HEAD, PEAR, PLUM, FIG, QUINCE, CHERRY];
const MERGED = [HEAD, PEAR, "plum (2 rows) | 7 | south", "9 | west", QUINCE, CHERRY];
const EMPTY = "- | - | -";
const withColumn = (rows, at) => rows.map((row, i) => {
  const words = row.split(" | ");
  words.splice(at, 0, "-");
  return words.join(" | ");
});
const same = (want) => ({ before: want, after: want });

// `caret`: the cell the script clicks. `press`: the button's title. Per version: the rows, the caret's
// cell afterwards, and the sentence (null for none).
export const VIEWS = [
  { name: "a-start", caret: "plum", press: null, fixture: "plain", rows: same(START), ends: same("plum"), says: same(null) },
  { name: "b-minus-row", caret: "plum", press: "Remove row", fixture: "plain", undo: true,
    rows: { before: START.slice(0, -1), after: [HEAD, PEAR, FIG, QUINCE, CHERRY] }, ends: { before: "plum", after: "fig" }, says: same(null) },
  { name: "c-plus-row", caret: "plum", press: "Add row", fixture: "plain",
    rows: { before: [...START, EMPTY], after: [HEAD, PEAR, PLUM, EMPTY, FIG, QUINCE, CHERRY] }, ends: same("plum"), says: same(null) },
  { name: "d-plus-col", caret: "plum", press: "Add column", fixture: "plain",
    rows: { before: withColumn(START, 3), after: withColumn(START, 1) }, ends: same("plum"), says: same(null) },
  { name: "e-minus-row-in-header", caret: "Fruit", press: "Remove row", fixture: "plain",
    rows: { before: START.slice(0, -1), after: START }, ends: same("Fruit"),
    says: { before: null, after: 'This is the header row. To remove it, first press "header" to make it a normal row.' } },
  { name: "f-minus-row-in-merged-cell", caret: "plum", press: "Remove row", fixture: "merged",
    rows: { before: MERGED.slice(0, -1), after: MERGED }, ends: same("plum"),
    says: { before: null, after: 'This cell spans several rows. Press "split" first, then remove the row.' } },
];

// ── what runs in the page ────────────────────────────────────────────────────
// Each of these is sent to the page as text, so it may use nothing from this file.
export const inPage = {
  /** The middle of an element, and whether a press there reaches it. */
  spot({ kind, word }) {
    const canvas = document.getElementById("canvas");
    const el = kind === "cell" ? [...canvas.querySelectorAll("table.bp-table th, table.bp-table td")].find((each) => each.textContent.trim() === word)
      : kind === "button" ? canvas.querySelector(`button.bp-canvas-table__btn[title="${word}"]`)
        : kind === "table" ? canvas.querySelector("table.bp-table") : canvas.querySelector(".bp-canvas-table__controls > summary");
    if (!el) return null;
    const box = el.getBoundingClientRect();
    const [x, y] = [box.left + box.width / 2, box.top + box.height / 2];
    const top = document.elementFromPoint(x, y);
    return { x, y, reached: !!top && (el === top || el.contains(top)), disabled: el.disabled === true, over: top ? `${top.tagName} ${top.className}` : "nothing" };
  },
  /** Brings the table and its buttons up in the window. */
  lift() {
    const box = document.querySelector("#canvas .bp-canvas-table").getBoundingClientRect();
    if (box.bottom > innerHeight - 60) scrollTo(0, scrollY + box.top - 24);
  },
  /** What the page shows. `outline`: draw the outline round the caret's cell first. */
  look({ outline }) {
    const canvas = document.getElementById("canvas");
    const inside = (box) => box.width > 0 && box.height > 0 && box.left >= 0 && box.top >= 0 && box.right <= innerWidth && box.bottom <= innerHeight;
    const onTop = (el, points) => points.every(([x, y]) => { const top = document.elementFromPoint(x, y); return !!top && (el === top || el.contains(top)); });
    const text = (cell) => (cell.textContent.trim() || "-") + (cell.rowSpan > 1 ? ` (${cell.rowSpan} rows)` : "") + (cell.colSpan > 1 ? ` (${cell.colSpan} columns)` : "");
    const rows = [...canvas.querySelectorAll("table.bp-table tr")].map((row) => [...row.cells].map(text).join(" | "));

    const view = canvas._editor.view;
    const at = view.domAtPos(view.state.selection.from).node;
    const cell = (at.nodeType === 1 ? at : at.parentElement).closest("#canvas th, #canvas td");
    document.getElementById("caret-cell-outline")?.remove();
    if (cell && outline) {
      const box = cell.getBoundingClientRect();
      const mark = document.createElement("div");
      mark.id = "caret-cell-outline";
      mark.style.cssText = `position:fixed;pointer-events:none;box-sizing:border-box;z-index:10000;outline:2px solid #e8590c;left:${box.left}px;top:${box.top}px;width:${box.width}px;height:${box.height}px`;
      document.body.append(mark);
    }

    const notice = canvas.querySelector("[data-bp-paste-notice]");
    const box = notice?.getBoundingClientRect();
    const buttons = {};
    for (const title of ["Add row", "Remove row", "Add column", "Remove column"]) {
      const button = canvas.querySelector(`button.bp-canvas-table__btn[title="${title}"]`);
      const b = button?.getBoundingClientRect();
      buttons[title] = !b ? "missing" : !inside(b) ? "outside the picture"
        : !onTop(button, [[b.left + b.width / 2, b.top + b.height / 2], [b.left + 3, b.top + b.height / 2], [b.right - 3, b.top + b.height / 2]]) ? "covered" : "ok";
    }
    return {
      size: [innerWidth, innerHeight],
      rows,
      caret: cell ? { word: cell.textContent.trim(), row: cell.parentElement.rowIndex, cell: cell.cellIndex } : null,
      focused: document.activeElement === view.dom,
      says: notice ? notice.textContent : null,
      readAloud: canvas.querySelector("[data-bp-paste-status]")?.textContent || null,
      sentence: !notice ? "none" : !inside(box) ? "outside the picture"
        : notice.scrollHeight > notice.clientHeight + 1 || notice.scrollWidth > notice.clientWidth + 1 ? "cut"
          : !onTop(notice, [[box.left + 12, box.top + 6], [box.right - 12, box.top + 6], [box.left + 12, box.bottom - 6], [box.right - 12, box.bottom - 6], [box.left + box.width / 2, box.top + box.height / 2]]) ? "covered" : "ok",
      buttons,
      tableInside: inside(canvas.querySelector("table.bp-table").getBoundingClientRect()),
      letters: ["i", "W"].map((letter) => { const c = document.createElement("canvas").getContext("2d"); c.font = getComputedStyle(canvas.querySelector("table.bp-table")).font; return c.measureText(letter.repeat(10)).width; }),
    };
  },
};
const ask = (cdp, name, arg = {}) => evaluate(cdp, `({ ${inPage[name].toString()} }).${name}(${JSON.stringify(arg)})`);

// ── a hand on the mouse and the keys ─────────────────────────────────────────
const mouse = (cdp, type, x, y, more = {}) => cdp.send("Input.dispatchMouseEvent", { type, x, y, ...more });
async function click(cdp, kind, word) {
  const spot = await ask(cdp, "spot", { kind, word });
  const what = `${kind}${word ? ` "${word}"` : ""}`;
  assert.ok(spot, `there is no ${what} to press`);
  assert.ok(!spot.disabled, `the ${what} is off`);
  assert.ok(spot.reached, `a press on the ${what} would hit ${spot.over}`);
  await mouse(cdp, "mouseMoved", spot.x, spot.y);
  await mouse(cdp, "mousePressed", spot.x, spot.y, { button: "left", buttons: 1, clickCount: 1 });
  await mouse(cdp, "mouseReleased", spot.x, spot.y, { button: "left", buttons: 0, clickCount: 1 });
}
async function pressUndo(cdp) {
  const key = { key: "z", code: "KeyZ", windowsVirtualKeyCode: 90, nativeVirtualKeyCode: 90, modifiers: process.platform === "darwin" ? 4 : 2 };
  await cdp.send("Input.dispatchKeyEvent", { type: "rawKeyDown", ...key });
  await cdp.send("Input.dispatchKeyEvent", { type: "keyUp", ...key });
}

/** Opens the page fresh with the table's buttons out and the caret put by a click in the cell with `word`. */
async function open(cdp, url, word) {
  const token = `t${Date.now()}${Math.random()}`;
  await evaluate(cdp, `window.__pictureToken = ${JSON.stringify(token)}`);
  const { errorText } = await cdp.send("Page.navigate", { url });
  assert.ok(!errorText, `the page did not open: ${errorText}`);
  await waitFor(cdp, `window.__pictureToken !== ${JSON.stringify(token)} && (window.__harnessReady === true || !!window.__harnessError)`);
  const refused = await evaluate(cdp, "window.__harnessError");
  assert.ok(!refused, `the harness page said: ${refused}`);
  await waitFor(cdp, "document.querySelectorAll('#canvas table.bp-table tr').length > 0");
  const table = await ask(cdp, "spot", { kind: "table" });
  await mouse(cdp, "mouseMoved", table.x, table.y); // the controls come out under the pointer
  await pause(200);
  await click(cdp, "summary");
  await waitFor(cdp, "document.querySelector('#canvas .bp-canvas-table__controls').open");
  await ask(cdp, "lift");
  await pause(100);
  await click(cdp, "cell", word);
  await waitFor(cdp, `(() => { const s = window.__canvas._editor.view; return document.activeElement === s.dom && s.state.selection.$from.parent.textContent === ${JSON.stringify(word)}; })()`, { timeout: 5_000 });
}

// ── the pictures ─────────────────────────────────────────────────────────────
const pngSize = (png) => [png.readUInt32BE(16), png.readUInt32BE(20)];

/** Takes one picture and says what is on it. Returns what was wrong, a sentence each. */
export async function takeView({ cdp, base, out, version, size, view, say }) {
  const wrong = [];
  const expect = (ok, words) => { if (!ok) wrong.push(words); };
  await cdp.send("Emulation.setDeviceMetricsOverride", { width: size[0], height: size[1], deviceScaleFactor: 1, mobile: false });
  const name = `${view.name}--${version}--${size.join("x")}--caret-cell-outlined-by-script.png`;
  say(`\n${name}`);
  await open(cdp, `${base}/${version}/${PACKAGE_PATH}/src/canvas/__harness_generic.html?fixture=/${view.fixture}.json`, view.caret);
  const start = await ask(cdp, "look", { outline: false });
  const before = view.fixture === "merged" ? MERGED : START;
  expect(JSON.stringify(start.rows) === JSON.stringify(before), `the table did not start as it should: ${JSON.stringify(start.rows)}`);
  if (view.press) {
    await click(cdp, "button", view.press);
    await pause(500); // the editor's own pause before a save is 300 ms
  }
  const seen = await ask(cdp, "look", { outline: true });
  const png = Buffer.from((await cdp.send("Page.captureScreenshot", { format: "png" })).data, "base64");
  writeFileSync(path.join(out, name), png);

  say(`  pressed: ${view.press ?? "nothing"}, with the caret in "${view.caret}"`);
  for (const row of seen.rows) say(`    ${row}`);
  say(`  caret now in: ${seen.caret ? `"${seen.caret.word}", row ${seen.caret.row + 1}, cell ${seen.caret.cell + 1}` : "no cell"}`);
  say(`  sentence: ${seen.says ?? "none"}`);
  say(`  sentence in the picture, not cut or covered: ${seen.says == null ? "no sentence" : seen.sentence === "ok" ? "yes" : `NO, ${seen.sentence}`}`);
  const bad = Object.entries(seen.buttons).filter(([, state]) => state !== "ok");
  say(`  buttons in the picture, not cut or covered: ${bad.length ? `NO, ${bad.map(([title, state]) => `${title}: ${state}`).join("; ")}` : "yes"}`);

  expect(JSON.stringify(seen.rows) === JSON.stringify(view.rows[version]), `the rows should be ${JSON.stringify(view.rows[version])}`);
  expect(seen.caret?.word === view.ends[version], `the caret should be in "${view.ends[version]}"`);
  expect(seen.says === view.says[version], `the sentence should be ${JSON.stringify(view.says[version])}`);
  if (view.says[version] != null) {
    expect(seen.sentence === "ok", `the sentence is ${seen.sentence}`);
    expect(seen.readAloud === seen.says, `a screen reader would get ${JSON.stringify(seen.readAloud)}`);
  }
  expect(!bad.length, "a button is not fully in the picture");
  expect(seen.tableInside, "the table is not wholly in the picture");
  expect(JSON.stringify(seen.size) === JSON.stringify(size) && JSON.stringify(pngSize(png)) === JSON.stringify(size), `the size is ${seen.size} in the page and ${pngSize(png)} in the file`);
  expect(seen.letters[0] > 0 && seen.letters[1] > seen.letters[0], "the letters have no shape: this machine has no fonts");

  let undone = null;
  if (view.undo) {
    await pressUndo(cdp);
    await pause(500);
    const back = await ask(cdp, "look", { outline: false });
    const table = JSON.stringify(back.rows) === JSON.stringify(start.rows);
    const caret = !!start.caret && JSON.stringify(back.caret) === JSON.stringify(start.caret);
    undone = { table, caret };
    say(`  after one undo, the table is the same as in a: ${table ? "yes" : "no"}`);
    say(`  after one undo, the caret is in the same cell: ${caret ? "yes" : "no"}`);
    // On main this is only told: the change is what has to get it right.
    if (version === "after") expect(table && caret, "undo did not bring everything back");
  }
  say(wrong.length ? `  WRONG: ${wrong.join("; ")}` : "  as it should be");
  return { name, version, size, view: view.name, pressed: view.press, seen, undone, wrong };
}

// ── the two versions ─────────────────────────────────────────────────────────
/** Takes a version out of git into `dir` and builds it there. */
function buildVersion(repo, sha, dir, left) {
  mkdirSync(dir);
  const git = (...args) => execFileSync("git", ["-C", repo, ...args], { stdio: ["ignore", "pipe", "inherit"], timeout: left(), encoding: "utf8" });
  git("archive", "--format=tar", `--output=${dir}.tar`, sha, PACKAGE_PATH);
  execFileSync("tar", ["-xf", `${dir}.tar`, "-C", dir], { timeout: left() });
  rmSync(`${dir}.tar`);
  const at = path.join(dir, PACKAGE_PATH);
  // Copied, not linked: the build refuses a source file from outside its own package.
  cpSync(path.join(PACKAGE, "node_modules"), path.join(at, "node_modules"), { recursive: true, verbatimSymlinks: true });
  execFileSync(process.execPath, ["scripts/build-local.mjs"], { cwd: at, stdio: ["ignore", "ignore", "inherit"], timeout: left() });
  for (const file of ["bp-paper-editor.bundle.js", "bp-paper-editor.css"]) assert.ok(existsSync(path.join(at, "dist", file)), `${sha} built no ${file}`);
}

const TYPES = { ".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".css": "text/css; charset=utf-8", ".json": "application/json" };
/** Serves `root` and the fixtures on this machine only. */
export async function serve(root) {
  const server = createServer((req, res) => {
    const asked = decodeURIComponent(new URL(req.url, "http://localhost").pathname);
    res.setHeader("cache-control", "no-store");
    const fixture = FIXTURES[asked.match(/^\/(\w+)\.json$/)?.[1]];
    if (fixture) return res.setHeader("content-type", TYPES[".json"]).end(JSON.stringify(fixture));
    const file = path.join(root, path.normalize(asked));
    try {
      const bytes = readFileSync(file);
      return res.setHeader("content-type", TYPES[path.extname(file)] || "application/octet-stream").end(bytes);
    } catch {
      res.statusCode = 404;
      return res.end("not here");
    }
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  return { url: `http://127.0.0.1:${server.address().port}`, close: () => { server.close(); server.closeAllConnections(); } };
}

async function launch(chrome) {
  try {
    return await launchChrome({ chrome });
  } catch (error) {
    console.error(`Chrome did not start (${error.message}); once more`);
    return launchChrome({ chrome });
  }
}

async function main() {
  const [target, ...rest] = process.argv.slice(2);
  if (!target || rest.length || target.startsWith("-")) throw new Error("usage: BP_CHROME=/path/to/chrome-headless-shell node hosts/table-buttons-pictures.mjs <empty output folder>");
  const chrome = process.env.BP_CHROME;
  if (!chrome || !existsSync(chrome)) throw new Error(`BP_CHROME must be the path of a browser, got ${JSON.stringify(chrome ?? null)}`);
  if (!existsSync(path.join(PACKAGE, "node_modules/esbuild"))) throw new Error(`no node_modules in ${PACKAGE}: run npm ci there first`);
  const out = path.resolve(target);
  mkdirSync(out, { recursive: true });
  if (readdirSync(out).length) throw new Error(`${out} is not empty: old pictures would be taken for new ones`);

  const deadline = Date.now() + LIMIT_MS;
  const left = () => Math.max(1, deadline - Date.now());
  const lines = [];
  const say = (line) => { console.log(line); lines.push(line); };
  const results = [];
  const work = realpathSync(mkdtempSync(path.join(tmpdir(), "bp-table-pictures-")));
  // On any way out, also the one below: the folder goes, and tooling/chrome closes the browser.
  process.on("exit", () => rmSync(work, { recursive: true, force: true }));
  const limit = setTimeout(() => {
    console.error("14 minutes are up: stopping");
    writeFileSync(path.join(out, "report.txt"), `${lines.join("\n")}\n\nSTOPPED after 14 minutes, not finished\n`);
    process.exit(1);
  }, LIMIT_MS);

  let server;
  let browser;
  const failures = [];
  try {
    const repo = execFileSync("git", ["-C", PACKAGE, "rev-parse", "--show-toplevel"], { encoding: "utf8" }).trim();
    for (const [version, sha] of Object.entries(VERSIONS)) {
      try {
        execFileSync("git", ["-C", repo, "cat-file", "-e", `${sha}^{commit}`], { stdio: "ignore" });
      } catch {
        throw new Error(`this clone does not have ${version} (${sha}): clone without --depth`);
      }
      say(`${version}: ${sha}, building`);
      buildVersion(repo, sha, path.join(work, version), left);
    }
    server = await serve(work);
    browser = await launch({ path: chrome });
    const { product } = await browser.cdp.send("Browser.getVersion");
    say(`browser: ${product}`);
    await browser.cdp.send("Emulation.setFocusEmulationEnabled", { enabled: true });
    for (const version of Object.keys(VERSIONS)) for (const size of SIZES) for (const view of VIEWS) {
      try {
        const result = await takeView({ cdp: browser.cdp, base: server.url, out, version, size, view, say });
        results.push(result);
        if (result.wrong.length) failures.push(`${result.name}: ${result.wrong.join("; ")}`);
      } catch (error) {
        failures.push(`${view.name}, ${version}, ${size.join("x")}: ${error.message}`);
        say(`  WRONG: ${error.message}`);
      }
    }
  } catch (error) {
    failures.push(error.message);
  } finally {
    clearTimeout(limit);
    server?.close();
    try { await browser?.close(); } catch (error) { failures.push(`the browser did not close: ${error.message}`); }
  }
  const want = Object.keys(VERSIONS).length * SIZES.length * VIEWS.length;
  const taken = readdirSync(out).filter((name) => name.endsWith(".png")).length;
  if (taken !== want) failures.push(`${taken} of ${want} pictures`);
  say(`\n${taken} of ${want} pictures in ${out}`);
  say(failures.length ? `${failures.length} WRONG:\n- ${failures.join("\n- ")}` : "every picture shows what it should");
  writeFileSync(path.join(out, "report.txt"), `${lines.join("\n")}\n`);
  writeFileSync(path.join(out, "report.json"), `${JSON.stringify({ versions: VERSIONS, results, failures }, null, 2)}\n`);
  process.exit(failures.length ? 1 : 0);
}

if (process.argv[1] && realpathSync(process.argv[1]) === SELF) {
  main().catch((error) => {
    console.error(error.message);
    process.exit(1);
  });
}
