#!/usr/bin/env node
// Pictures of a block dragged to the bottom edge of the screen, before and after the page scrolls with it,
// a number for each picture, and how long the frames take in a paper of 500 blocks.
//
//   BP_CHROME=/path/to/chrome-headless-shell node hosts/drag-scroll-pictures.mjs <empty output folder> [<before> <after>]
//
// Run from api/assets/paper-editor after `npm ci`. <before> and <after> are full commit ids; without them,
// VERSIONS below. Each is taken out of git into its own temporary folder, built there with that version's
// own scripts/build-local.mjs, and shown on that version's own src/canvas/__harness_generic.html. Nothing
// in the repository is written.
//
// The drag is a real mouse drag at both widths; 390 px is a narrow window, NOT touch. The orange arrow is
// the pointer, drawn by this script. Block 2 is taken by its handle, carried to the bottom edge, held
// still for 2 seconds, and let go.
//
//   <page>--<version>--<width>/<number>-<ms>.png   a picture each 100 ms, or as often as the browser can
//   report.json                                    what the page said just before and just after each one
//   report.txt                                     the same in short
//
// Exits 1 when the block does not land where the line was, when the new version did not scroll, or when
// something was not recorded. Stops itself after 14 minutes.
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
const EVERY_MS = 100;
const HOLD_MS = 2000;

export const VERSIONS = {
  before: "fa372c9b874e7a9d30c19ce36fa37d23f86ca7ba",
  after: "fcc7f1ccf764b13908b0d65273cecf343f5d1c90",
};
export const SIZES = [[1280, 800], [390, 844]];
export const PAGES = ["canvas-scrolls", "window-scrolls"];
const MOVED = 1; // block 2, counted from 0

// ── the paper, in made-up words ──────────────────────────────────────────────
const WORDS = "amber lantern harbour willow copper kettle meadow velvet pebble orchard ribbon thimble gravel feather saddle cinder marble thistle barrel canyon".split(" ");
const LENGTHS = [9, 22, 14, 31, 6, 18];
const paper = (count) => ({
  version: 1,
  blocks: Array.from({ length: count }, (_, i) => {
    const words = Array.from({ length: LENGTHS[i % LENGTHS.length] }, (_each, n) => WORDS[(i * 7 + n * 3 + (n >> 2)) % WORDS.length]);
    return { id: `block-${i + 1}`, type: "paragraph", content: [{ type: "text", value: `Block ${i + 1}: ${words.join(" ")}.` }] };
  }),
});
export const FIXTURES = { short: paper(40), long: paper(500) };

// ── what runs in the page ────────────────────────────────────────────────────
// Sent to the page as text, so it may use nothing from this file.
export function install({ page }) {
  const canvas = document.getElementById("canvas");
  const view = canvas._editor.view;
  const style = document.createElement("style");
  // The rest of the harness page goes, so what scrolls is the paper. The handle needs 52 px beside the text.
  style.textContent = `
    h1, .meta, .ops { display: none !important; }
    body { padding: 0 !important; }
    .surface { border: 0 !important; border-radius: 0 !important; padding: 0 !important; }
    #canvas { box-sizing: border-box; padding: 24px 16px 24px 64px; }
    ${page === "canvas-scrolls" ? "body { padding: 40px 0 0 !important; } #canvas { height: calc(100vh - 120px); overflow-y: auto; outline: 1px solid #999; }" : ""}
    #script-pointer { position: fixed; left: 0; top: 0; z-index: 10000; pointer-events: none; }`;
  document.head.append(style);
  const arrow = document.createElement("div");
  arrow.id = "script-pointer";
  arrow.innerHTML = '<svg width="18" height="26" viewBox="0 0 18 26" style="display:block"><path d="M1 1v19l5-4 3.5 8 4-2-3.5-7.5H17z" fill="#e8590c" stroke="#fff" stroke-width="1.5"/></svg>';
  document.body.append(arrow);

  const scroller = page === "canvas-scrolls" ? canvas : document.scrollingElement;
  const sight = () => {
    const window_ = { top: 0, bottom: innerHeight };
    if (scroller !== canvas) return window_;
    const box = canvas.getBoundingClientRect();
    return { top: Math.max(0, box.top), bottom: Math.min(innerHeight, box.bottom) };
  };
  const film = {
    pointer: null,
    atDrop: null,
    cancelled: false,
    frames: null,
    order() {
      const ids = [];
      view.state.doc.forEach((node) => ids.push(node.attrs.bpId));
      return ids;
    },
    box(i) {
      let found = null;
      view.state.doc.forEach((_node, offset, index) => { if (index === i) found = view.nodeDOM(offset).getBoundingClientRect(); });
      return found;
    },
    /** What the page shows now. `points`: before which block the line stands (0 is the first), read off the boxes. */
    look() {
      const line = canvas.querySelector(".bp-block-drop");
      const box = line && getComputedStyle(line).display !== "none" ? line.getBoundingClientRect() : null;
      let points = null;
      let off = Infinity;
      if (box) {
        const y = box.top + 1; // the editor draws the line 1 px above the place
        view.state.doc.forEach((_node, offset, i) => {
          const r = view.nodeDOM(offset).getBoundingClientRect();
          for (const [index, edge] of [[i, r.top], [i + 1, r.bottom]]) if (Math.abs(y - edge) < off) { off = Math.abs(y - edge); points = index; }
        });
      }
      const { top, bottom } = sight();
      return {
        ms: performance.now(),
        scroll: scroller.scrollTop,
        line: box ? { top: box.top, points, off: Math.round(off * 100) / 100, inSight: box.top >= top - 1 && box.bottom <= bottom + 1 } : null,
        pointer: film.pointer,
      };
    },
    sight,
    /** The handle, when a press on it would reach it. */
    grip() {
      const handle = canvas.querySelector(".bp-block-handle");
      const grip = canvas.querySelector(".bp-block-handle__grip");
      if (!handle || getComputedStyle(handle).display === "none") return null;
      const r = grip.getBoundingClientRect();
      const [x, y] = [r.left + r.width / 2, r.top + r.height / 2];
      const over = document.elementFromPoint(x, y);
      return { x, y, reached: !!over && grip.contains(over) };
    },
    /** From here on: when each frame came, and where the page stood. */
    startFrames() {
      const frames = [];
      film.frames = frames;
      const next = (now) => {
        if (film.frames !== frames) return;
        frames.push([now, scroller.scrollTop]);
        requestAnimationFrame(next);
      };
      requestAnimationFrame(next);
    },
    stopFrames() {
      const frames = film.frames;
      film.frames = null;
      return frames;
    },
    letters() {
      const c = document.createElement("canvas").getContext("2d");
      c.font = getComputedStyle(view.dom).font;
      return ["i", "W"].map((letter) => c.measureText(letter.repeat(10)).width);
    },
  };
  const follow = (event) => {
    film.pointer = [event.clientX, event.clientY];
    arrow.style.transform = `translate(${event.clientX}px, ${event.clientY}px)`;
  };
  addEventListener("pointermove", follow, true);
  addEventListener("pointerdown", follow, true);
  // Before the editor hears of it: the line as it stood when the block was let go.
  addEventListener("pointerup", () => { film.atDrop = film.look(); }, true);
  addEventListener("pointercancel", () => { film.cancelled = true; }, true);
  window.__film = film;
}
const ask = (cdp, call) => evaluate(cdp, `window.__film.${call}`);

// ── a hand on the mouse ──────────────────────────────────────────────────────
const mouse = (cdp, type, x, y, more = {}) => cdp.send("Input.dispatchMouseEvent", { type, x, y, ...more });
const HELD = { button: "left", buttons: 1 };

async function open(cdp, url, page) {
  const token = `t${Date.now()}${Math.random()}`;
  await evaluate(cdp, `window.__pictureToken = ${JSON.stringify(token)}`);
  const { errorText } = await cdp.send("Page.navigate", { url });
  assert.ok(!errorText, `the page did not open: ${errorText}`);
  await waitFor(cdp, `window.__pictureToken !== ${JSON.stringify(token)} && (window.__harnessReady === true || !!window.__harnessError)`);
  const refused = await evaluate(cdp, "window.__harnessError");
  assert.ok(!refused, `the harness page said: ${refused}`);
  await evaluate(cdp, `(${install.toString()})(${JSON.stringify({ page })})`);
  await pause(300);
}

/** Takes the handle of block 2 and presses it. Returns where the pointer is. */
async function grab(cdp) {
  const box = await evaluate(cdp, `(() => { const r = window.__film.box(${MOVED}); return { left: r.left, top: r.top, height: r.height }; })()`);
  await mouse(cdp, "mouseMoved", box.left + 20, box.top + box.height / 2);
  await waitFor(cdp, "window.__film.grip() !== null", { timeout: 5000 });
  const grip = await ask(cdp, "grip()");
  assert.ok(grip.reached, "a press on the handle would hit something else");
  await mouse(cdp, "mouseMoved", grip.x, grip.y);
  await mouse(cdp, "mousePressed", grip.x, grip.y, { ...HELD, clickCount: 1 });
  return grip;
}
async function carry(cdp, from, y) {
  const steps = 25;
  for (let i = 1; i <= steps; i++) {
    await mouse(cdp, "mouseMoved", from.x, from.y + ((y - from.y) * i) / steps, HELD);
    await pause(20);
  }
}
const letGo = (cdp, x, y) => mouse(cdp, "mouseReleased", x, y, { button: "left", buttons: 0, clickCount: 1 });

/** Whether the block landed where the line stood when it was let go. */
export function landing(start, order, atDrop) {
  const id = start[MOVED];
  const points = atDrop?.line?.points ?? null;
  const landed = order.indexOf(id);
  const want = points == null ? null : points > MOVED ? points - 1 : points;
  const others = (list) => JSON.stringify(list.filter((each) => each !== id));
  return { linePointedAt: points, shouldLandAt: want, landedAt: landed, same: want != null && atDrop.line.off <= 1.5 && landed === want && others(start) === others(order) && order.length === start.length };
}
const checkLanding = (version, land, atDrop, cancelled, wrong) => {
  if (cancelled) wrong.push("the browser cancelled the drag");
  if (!atDrop) wrong.push("letting go was not recorded");
  else if (!atDrop.line) wrong.push("there was no line when the block was let go");
  // The old version may put the line just below the edge: that is told in the report, not counted.
  else if (version === "after" && !atDrop.line.inSight) wrong.push("the line was out of sight when the block was let go");
  if (!land.same) wrong.push(`the block landed on ${land.landedAt}, the line said ${land.shouldLandAt}`);
};

// ── the pictures ─────────────────────────────────────────────────────────────
const pngSize = (png) => [png.readUInt32BE(16), png.readUInt32BE(20)];

/** Takes pictures until stopped, each with what the page said just before and just after it. */
function camera(cdp, dir) {
  const shots = [];
  const started = performance.now();
  let on = true;
  let zero = null;
  const done = (async () => {
    for (let tick = 0; on;) {
      const wait = started + tick * EVERY_MS - performance.now();
      if (wait > 0) await pause(wait);
      if (!on) break;
      const seen = await ask(cdp, "look()");
      const png = Buffer.from((await cdp.send("Page.captureScreenshot", { format: "png" })).data, "base64");
      const then = await ask(cdp, "look()");
      zero ??= seen.ms;
      for (const each of [seen, then]) each.ms = Math.round(each.ms - zero);
      const file = `${String(shots.length).padStart(3, "0")}-${String(seen.ms).padStart(4, "0")}ms.png`;
      writeFileSync(path.join(dir, file), png);
      shots.push({ file, size: pngSize(png), ...seen, justAfter: then });
      tick = Math.max(tick + 1, Math.ceil((performance.now() - started) / EVERY_MS));
    }
  })();
  done.catch(() => {}); // told by stop()
  return { stop: async () => { on = false; await done; return shots; } };
}

async function film({ cdp, base, out, version, page, size, say }) {
  const name = `${page}--${version}--${size[0]}`;
  const dir = path.join(out, name);
  mkdirSync(dir);
  say(`\n${name} (mouse, not touch)`);
  await cdp.send("Emulation.setDeviceMetricsOverride", { width: size[0], height: size[1], deviceScaleFactor: 1, mobile: false });
  await open(cdp, `${base}/${version}/${PACKAGE_PATH}/src/canvas/__harness_generic.html?fixture=/short.json`, page);
  const wrong = [];
  const start = await ask(cdp, "order()");
  const letters = await ask(cdp, "letters()");
  if (!(letters[0] > 0 && letters[1] > letters[0])) wrong.push("the letters have no shape: this machine has no fonts");
  const { bottom } = await ask(cdp, "sight()");
  const shown = await evaluate(cdp, `window.__film.order().filter((_id, i) => window.__film.box(i).top < ${bottom}).length`);
  const edge = Math.floor(bottom) - 6;

  const shoot = camera(cdp, dir);
  let shots = [];
  let at;
  try {
    at = await grab(cdp);
    await pause(200);
    await carry(cdp, at, edge);
    await pause(HOLD_MS);
  } finally {
    if (at) await letGo(cdp, at.x, edge);
    await pause(400);
    shots = await shoot.stop();
  }
  const [order, atDrop, cancelled] = [await ask(cdp, "order()"), await ask(cdp, "atDrop"), await ask(cdp, "cancelled")];
  const land = landing(start, order, atDrop);
  checkLanding(version, land, atDrop, cancelled, wrong);
  const scrolled = (atDrop?.scroll ?? 0) - (shots[0]?.scroll ?? 0);
  if (version === "after") {
    if (!(scrolled > 0)) wrong.push("the page did not scroll");
    if (land.landedAt < shown) wrong.push(`the block landed on ${land.landedAt}, on the screen from the start (${shown} blocks)`);
  }
  if (shots.length < 10) wrong.push(`only ${shots.length} pictures`);
  if (shots.some((shot) => JSON.stringify(shot.size) !== JSON.stringify(size))) wrong.push("a picture has the wrong size");
  if (!shots.some((shot) => shot.line)) wrong.push("no picture shows the line");
  const gaps = shots.slice(1).map((shot, i) => shot.ms - shots[i].ms);

  say(`  ${shots.length} pictures, ${median(gaps)} ms apart at the middle, ${Math.max(0, ...gaps)} at most`);
  say(`  scrolled ${Math.round(scrolled)} px; ${shown} of ${start.length} blocks were on the screen at the start`);
  say(`  the line pointed before block ${land.linePointedAt} (0 is the first); the block should land on ${land.shouldLandAt} and landed on ${land.landedAt}: ${land.same ? "the same" : "NOT the same"}`);
  if (atDrop?.line) say(`  the line was ${atDrop.line.inSight ? "in" : "OUT of"} sight when the block was let go`);
  say(wrong.length ? `  WRONG: ${wrong.join("; ")}` : "  as it should be");
  return { name, page, version, size, input: "mouse, not touch", blocksOnScreenAtStart: shown, scrolled, atDrop, ...land, pictures: shots, wrong };
}

// ── how long the frames take ─────────────────────────────────────────────────
const round = (n) => Math.round(n * 100) / 100;
export const median = (list) => {
  if (!list.length) return null;
  const sorted = [...list].sort((a, b) => a - b);
  const half = sorted.length >> 1;
  return round(sorted.length % 2 ? sorted[half] : (sorted[half - 1] + sorted[half]) / 2);
};
async function work(cdp) {
  const { metrics } = await cdp.send("Performance.getMetrics");
  return metrics.find((each) => each.name === "TaskDuration").value * 1000;
}

/**
 * 500 blocks, no pictures taken meanwhile. "still": the pointer is held at the edge. "moving": it goes 1 px
 * up and down there. The old version never scrolls in a drag, so its numbers are for the same hand, not the same scroll.
 */
async function time({ cdp, base, version, page, hand, say }) {
  const name = `500 blocks, ${page}, ${version}, pointer ${hand}`;
  const size = SIZES[0];
  await cdp.send("Emulation.setDeviceMetricsOverride", { width: size[0], height: size[1], deviceScaleFactor: 1, mobile: false });
  await open(cdp, `${base}/${version}/${PACKAGE_PATH}/src/canvas/__harness_generic.html?fixture=/long.json`, page);
  const wrong = [];
  const start = await ask(cdp, "order()");
  const edge = Math.floor((await ask(cdp, "sight()")).bottom) - 6;
  const at = await grab(cdp);
  let frames = [];
  let busy = 0;
  try {
    await carry(cdp, at, edge);
    await pause(400); // up to speed
    const before = await work(cdp);
    await ask(cdp, "startFrames()");
    const until = performance.now() + HOLD_MS;
    if (hand === "still") await pause(HOLD_MS);
    else for (let i = 0; performance.now() < until; i++) { await mouse(cdp, "mouseMoved", at.x, edge - (i % 2), HELD); await pause(8); }
    frames = await ask(cdp, "stopFrames()");
    busy = (await work(cdp)) - before;
  } finally {
    await letGo(cdp, at.x, edge);
  }
  await pause(400);
  const [order, atDrop, cancelled] = [await ask(cdp, "order()"), await ask(cdp, "atDrop"), await ask(cdp, "cancelled")];
  const land = landing(start, order, atDrop);
  checkLanding(version, land, atDrop, cancelled, wrong);
  const gaps = frames.slice(1).map(([ms], i) => ms - frames[i][0]);
  const scrolled = frames.length ? frames.at(-1)[1] - frames[0][1] : 0;
  if (gaps.length < 10) wrong.push(`only ${gaps.length} frames`);
  if (version === "after" && !(scrolled > 0)) wrong.push("the page did not scroll");
  const result = {
    name, version, page, hand, blocks: start.length, frames: gaps.length, scrolled: Math.round(scrolled),
    medianMs: median(gaps), longestMs: gaps.length ? round(Math.max(...gaps)) : null, workPerFrameMs: gaps.length ? round(busy / gaps.length) : null,
    ...land, wrong,
  };
  say(`\n${name}`);
  say(`  ${result.frames} frames: median ${result.medianMs} ms, longest ${result.longestMs} ms; the page's own work ${result.workPerFrameMs} ms a frame; scrolled ${result.scrolled} px${result.scrolled ? "" : " (no scroll to measure)"}`);
  say(wrong.length ? `  WRONG: ${wrong.join("; ")}` : "  as it should be");
  return result;
}

// ── the two versions ─────────────────────────────────────────────────────────
/** Takes a version out of git into `dir` and builds it there. */
function buildVersion(repo, sha, dir, left) {
  mkdirSync(dir);
  execFileSync("git", ["-C", repo, "archive", "--format=tar", `--output=${dir}.tar`, sha, PACKAGE_PATH], { stdio: ["ignore", "ignore", "inherit"], timeout: left() });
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
    try {
      const file = path.join(root, path.normalize(asked));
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

/** Every take and every timing, in order. A failure in one does not stop the next. */
export async function takeAll({ cdp, base, out, say }) {
  const films = [];
  const timings = [];
  const failures = [];
  const attempt = async (what, into, run) => {
    try {
      const result = await run();
      into.push(result);
      if (result.wrong.length) failures.push(`${what}: ${result.wrong.join("; ")}`);
    } catch (error) {
      failures.push(`${what}: ${error.message}`);
      say(`  WRONG: ${error.message}`);
    }
  };
  await cdp.send("Performance.enable");
  await cdp.send("Emulation.setFocusEmulationEnabled", { enabled: true });
  for (const page of PAGES) for (const size of SIZES) for (const version of Object.keys(VERSIONS))
    await attempt(`${page}, ${version}, ${size[0]} px`, films, () => film({ cdp, base, out, version, page, size, say }));
  for (const page of PAGES) for (const hand of ["still", "moving"]) for (const version of Object.keys(VERSIONS))
    await attempt(`500 blocks, ${page}, ${version}, ${hand}`, timings, () => time({ cdp, base, version, page, hand, say }));
  return { films, timings, failures };
}

async function main() {
  const usage = "usage: BP_CHROME=/path/to/chrome-headless-shell node hosts/drag-scroll-pictures.mjs <empty output folder> [<before> <after>]";
  const [target, ...versions] = process.argv.slice(2);
  if (!target || target.startsWith("-") || ![0, 2].includes(versions.length) || versions.some((sha) => !/^[0-9a-f]{40}$/.test(sha))) throw new Error(usage);
  if (versions.length) [VERSIONS.before, VERSIONS.after] = versions;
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
  const work = realpathSync(mkdtempSync(path.join(tmpdir(), "bp-drag-pictures-")));
  // On any way out, also the one below: the folder goes, and tooling/chrome closes the browser.
  process.on("exit", () => rmSync(work, { recursive: true, force: true }));
  const limit = setTimeout(() => {
    console.error("14 minutes are up: stopping");
    writeFileSync(path.join(out, "report.txt"), `${lines.join("\n")}\n\nSTOPPED after 14 minutes, not finished\n`);
    process.exit(1);
  }, LIMIT_MS);

  let server;
  let browser;
  let taken = { films: [], timings: [], failures: [] };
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
    say(`browser: ${(await browser.cdp.send("Browser.getVersion")).product}`);
    taken = await takeAll({ cdp: browser.cdp, base: server.url, out, say });
    failures.push(...taken.failures);
  } catch (error) {
    failures.push(error.message);
  } finally {
    clearTimeout(limit);
    server?.close();
    try { await browser?.close(); } catch (error) { failures.push(`the browser did not close: ${error.message}`); }
  }
  const { films, timings } = taken;
  const want = PAGES.length * Object.keys(VERSIONS).length;
  if (films.length !== want * SIZES.length) failures.push(`${films.length} of ${want * SIZES.length} drags filmed`);
  if (timings.length !== want * 2) failures.push(`${timings.length} of ${want * 2} timings`);
  say(failures.length ? `\n${failures.length} WRONG:\n- ${failures.join("\n- ")}` : "\nevery block landed where the line was");
  writeFileSync(path.join(out, "report.txt"), `${lines.join("\n")}\n`);
  writeFileSync(path.join(out, "report.json"), `${JSON.stringify({ versions: VERSIONS, input: "mouse at both widths, not touch", films, timings, failures }, null, 2)}\n`);
  process.exit(failures.length ? 1 : 0);
}

if (process.argv[1] && realpathSync(process.argv[1]) === SELF) {
  main().catch((error) => {
    console.error(error.message);
    process.exit(1);
  });
}
