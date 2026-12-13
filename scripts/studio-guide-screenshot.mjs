#!/usr/bin/env node
// studio-guide-screenshot.mjs: one screenshot of the first Studio page after
// the self-host guide (plan v2 journey CA06, task-b2da55053ced5837).
//
//   node scripts/studio-guide-screenshot.mjs --ci --out <file.png> [--base URL] [--guide-env PATH]
//
// It runs in compose-smoke right after the step "Self-host guide, timed (README
// to admin token)", on the same runner, against the stack that step left up
// (scripts/self-host-guide-timed.sh --keep-stack). In order:
//   1. reads the admin token from ~/barkpark/.env (BARKPARK_SEED_ADMIN_TOKEN),
//      the file the guide wrote. The token is never printed;
//   2. signs in through the app's normal token login (GET /login for the CSRF
//      token, POST /login with the token in the form BODY). The token is never
//      in a URL;
//   3. follows /studio with that session cookie: every hop must be a redirect
//      or a 200, the last one must be 200, and it must not be /login;
//   4. starts Chrome only through tooling/chrome/process.mjs (own profile,
//      process-group teardown), hands it the session cookie over CDP, opens
//      /studio at 1440x900 and checks the main document answered 200 and the
//      page shows no token (text, input values, HTML);
//   5. takes one PNG of the first page and refuses it when it is empty (0
//      bytes), not a PNG, not 1440 wide, or blank (every pixel one colour);
//   6. closes Chrome, then (with --ci) takes the compose stack down and removes
//      ~/barkpark, the teardown self-host-guide-timed.sh skipped.
//
// Exit: 0 the screenshot is saved and judged good · 1 a check failed · 2 the
// script could not run (bad arguments, no Chrome).
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { inflateSync } from "node:zlib";
import { fileURLToPath } from "node:url";
import { setTimeout as sleep } from "node:timers/promises";
import { assertBrowserAllowed } from "../tooling/chrome/no-browser.mjs";

const WIDTH = 1440;
const HEIGHT = 900;
const DEVTOOLS_CAP_MS = 60_000; // a cold Chrome on a hosted runner can be slow to write DevToolsActivePort
const OVERALL_CAP_MS = 150_000; // under the step's timeout-minutes: 3, so teardown still runs
const TOKEN_KEY = "BARKPARK_SEED_ADMIN_TOKEN";

// ─── PNG judgement (pure; scripts/studio-guide-screenshot.test.mjs) ─────────

const PNG_SIG = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
const CHANNELS = { 0: 1, 2: 3, 4: 2, 6: 4 }; // grey, RGB, grey+alpha, RGBA

function paeth(a, b, c) {
  const p = a + b - c;
  const pa = Math.abs(p - a), pb = Math.abs(p - b), pc = Math.abs(p - c);
  if (pa <= pb && pa <= pc) return a;
  return pb <= pc ? b : c;
}

// Decodes an 8-bit, non-interlaced grey/RGB/grey+alpha/RGBA PNG (what Chrome's
// Page.captureScreenshot writes). Anything else throws: an image this cannot
// read is an image nobody has judged.
export function decodePng(buf) {
  if (buf.length < PNG_SIG.length || !buf.subarray(0, 8).equals(PNG_SIG)) throw new Error("not a PNG (bad signature)");
  let off = 8, ihdr = null;
  const idat = [];
  while (off + 8 <= buf.length) {
    const len = buf.readUInt32BE(off);
    const type = buf.toString("latin1", off + 4, off + 8);
    const data = buf.subarray(off + 8, off + 8 + len);
    if (data.length !== len) throw new Error(`truncated ${type} chunk`);
    if (type === "IHDR") ihdr = data;
    else if (type === "IDAT") idat.push(data);
    else if (type === "IEND") break;
    off += 12 + len;
  }
  if (!ihdr) throw new Error("no IHDR chunk");
  const width = ihdr.readUInt32BE(0), height = ihdr.readUInt32BE(4);
  const depth = ihdr[8], colourType = ihdr[9], interlace = ihdr[12];
  const channels = CHANNELS[colourType];
  if (depth !== 8 || !channels) throw new Error(`unsupported PNG format (bit depth ${depth}, colour type ${colourType})`);
  if (interlace !== 0) throw new Error("interlaced PNG is not supported");
  if (!width || !height) throw new Error(`PNG has no pixels (${width}x${height})`);
  if (!idat.length) throw new Error("no IDAT chunk");
  const raw = inflateSync(Buffer.concat(idat));
  const stride = width * channels;
  if (raw.length < height * (stride + 1)) throw new Error("image data is shorter than its size says");
  const px = Buffer.alloc(height * stride);
  for (let y = 0; y < height; y++) {
    const filter = raw[y * (stride + 1)];
    const src = raw.subarray(y * (stride + 1) + 1, (y + 1) * (stride + 1));
    const row = px.subarray(y * stride, (y + 1) * stride);
    const prev = y ? px.subarray((y - 1) * stride, y * stride) : null;
    for (let i = 0; i < stride; i++) {
      const a = i >= channels ? row[i - channels] : 0;
      const b = prev ? prev[i] : 0;
      const c = prev && i >= channels ? prev[i - channels] : 0;
      let v;
      switch (filter) {
        case 0: v = src[i]; break;
        case 1: v = src[i] + a; break;
        case 2: v = src[i] + b; break;
        case 3: v = src[i] + ((a + b) >> 1); break;
        case 4: v = src[i] + paeth(a, b, c); break;
        default: throw new Error(`bad PNG row filter ${filter} on row ${y}`);
      }
      row[i] = v & 0xff;
    }
  }
  return { width, height, channels, pixels: px };
}

// The verdict the step stands on. ok=false for: no file content, not a PNG,
// an unreadable PNG, the wrong width, or one colour across every pixel.
export function judgePng(buf, { width: wantWidth } = {}) {
  if (!buf || buf.length === 0) return { ok: false, reason: "the PNG is empty (0 bytes)" };
  let img;
  try { img = decodePng(buf); } catch (e) { return { ok: false, reason: `the PNG cannot be read: ${e.message}` }; }
  const { width, height, channels, pixels } = img;
  if (wantWidth && width !== wantWidth) return { ok: false, reason: `the PNG is ${width} wide, not ${wantWidth}`, width, height };
  const first = pixels.subarray(0, channels);
  for (let i = channels; i < pixels.length; i += channels) {
    for (let k = 0; k < channels; k++) {
      if (pixels[i + k] !== first[k]) return { ok: true, reason: `${width}x${height}, more than one colour`, width, height };
    }
  }
  return { ok: false, reason: `the PNG is blank: all ${width}x${height} pixels are one colour (${[...first].join(",")})`, width, height };
}

// ─── the run ────────────────────────────────────────────────────────────────

const say = (s) => process.stdout.write(`studio-guide-screenshot: ${s}\n`);
class Refusal extends Error {}
const fail = (s) => { throw new Refusal(s); };

function parseArgs(argv) {
  const o = { ci: false, out: "", base: "http://localhost:4000", envFile: path.join(os.homedir(), "barkpark", ".env") };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--ci") o.ci = true;
    else if (a === "--out") o.out = argv[++i] ?? "";
    else if (a === "--base") o.base = (argv[++i] ?? "").replace(/\/+$/, "");
    else if (a === "--guide-env") o.envFile = argv[++i] ?? "";
    else throw new Error(`unknown argument ${a}`);
  }
  if (!o.ci) throw new Error("refusing to run without --ci (it takes ~/barkpark's compose stack down at the end)");
  if (!o.out.endsWith(".png")) throw new Error("--out <file.png> is required");
  return o;
}

function readToken(envFile) {
  let text;
  try { text = fs.readFileSync(envFile, "utf8"); } catch (e) { fail(`cannot read ${envFile} (${e.code}); did the guide step run and keep its stack?`); }
  const line = text.split("\n").find((l) => l.startsWith(`${TOKEN_KEY}=`));
  const token = line ? line.slice(TOKEN_KEY.length + 1).trim() : "";
  if (!token.startsWith("bp_")) fail(`${envFile} has no ${TOKEN_KEY} that looks like a token`);
  return token;
}

// A minimal cookie jar: name -> parsed Set-Cookie, host-only, one origin.
function storeCookies(jar, res) {
  for (const sc of res.headers.getSetCookie()) {
    const [pair, ...attrs] = sc.split(";").map((s) => s.trim());
    const eq = pair.indexOf("=");
    if (eq < 1) continue;
    const c = { name: pair.slice(0, eq), value: pair.slice(eq + 1), path: "/", httpOnly: false, secure: false, sameSite: undefined, expired: false };
    for (const at of attrs) {
      const [k, v = ""] = at.split("=");
      const key = k.toLowerCase();
      if (key === "path") c.path = v || "/";
      else if (key === "httponly") c.httpOnly = true;
      else if (key === "secure") c.secure = true;
      else if (key === "samesite" && v) c.sameSite = v[0].toUpperCase() + v.slice(1).toLowerCase();
      else if (key === "max-age" && Number(v) <= 0) c.expired = true;
    }
    if (c.expired) jar.delete(c.name); else jar.set(c.name, c);
  }
}
const cookieHeader = (jar) => [...jar.values()].map((c) => `${c.name}=${c.value}`).join("; ");

async function request(jar, url, init = {}) {
  let res;
  try {
    res = await fetch(url, { ...init, redirect: "manual", headers: { ...(init.headers || {}), cookie: cookieHeader(jar) }, signal: AbortSignal.timeout(20_000) });
  } catch (e) {
    fail(`${init.method || "GET"} ${new URL(url).pathname} got no answer (${e.cause?.code || e.name}): is the guide's stack still up?`);
  }
  storeCookies(jar, res);
  return res;
}

// Sign in the way a person does: the /login form, token in the POST body.
async function signIn(base, token) {
  const jar = new Map();
  const page = await request(jar, `${base}/login`);
  if (page.status !== 200) fail(`GET /login answered ${page.status}, not 200`);
  const html = await page.text();
  const csrf = html.match(/name="_csrf_token"[^>]*value="([^"]+)"/)?.[1] ?? html.match(/value="([^"]+)"[^>]*name="_csrf_token"/)?.[1];
  if (!csrf) fail("GET /login carried no _csrf_token in its form");
  const body = new URLSearchParams({ _csrf_token: csrf, token, return_to: "/studio" });
  const res = await request(jar, `${base}/login`, { method: "POST", body, headers: { "content-type": "application/x-www-form-urlencoded" } });
  await res.arrayBuffer();
  if (res.status !== 302 && res.status !== 303) fail(`POST /login answered ${res.status}, not a redirect: the admin token was not accepted`);
  const to = res.headers.get("location") || "";
  if (new URL(to, base).pathname === "/login") fail("POST /login sent the browser back to /login: the admin token was not accepted");
  say(`signed in through POST /login (${res.status} to ${new URL(to, base).pathname})`);
  return jar;
}

// /studio must END in a 200 that is not the login page. Hops are logged as
// paths only (Studio URLs carry workspace/project slugs, never credentials).
async function followStudio(base, jar, token) {
  let url = `${base}/studio`;
  for (let hop = 0; hop < 8; hop++) {
    const res = await request(jar, url);
    const where = new URL(url).pathname;
    if (res.status >= 300 && res.status < 400) {
      await res.arrayBuffer();
      const next = new URL(res.headers.get("location") || "", url);
      say(`  GET ${where} -> ${res.status} ${next.pathname}`);
      if (next.origin !== new URL(base).origin) fail(`/studio redirected off the box to another origin`);
      url = next.href;
      continue;
    }
    const html = await res.text();
    say(`  GET ${where} -> ${res.status}`);
    if (res.status !== 200) fail(`/studio ended at ${where} with ${res.status}, not 200`);
    if (where === "/login") fail("/studio ended at /login: the session was not signed in");
    if (html.includes(token)) fail("the Studio HTML contains the admin token");
    return url;
  }
  fail("/studio redirected more than 8 times");
}

function findChrome() {
  if (process.env.CHROME) {
    try { fs.accessSync(process.env.CHROME, fs.constants.X_OK); return process.env.CHROME; } catch { return null; }
  }
  for (const c of [
    "/usr/bin/google-chrome", "/usr/bin/google-chrome-stable", "/usr/bin/chromium", "/usr/bin/chromium-browser",
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
  ]) {
    try { fs.accessSync(c, fs.constants.X_OK); return c; } catch { /* next */ }
  }
  return null;
}

class Cdp {
  constructor(ws) {
    this.ws = ws; this.seq = 0; this.pending = new Map(); this.listeners = [];
    ws.addEventListener("message", (ev) => {
      const msg = JSON.parse(ev.data);
      if (msg.method) { for (const fn of this.listeners) fn(msg); return; }
      const p = this.pending.get(msg.id);
      if (!p) return;
      this.pending.delete(msg.id);
      if (msg.error) p.reject(new Error(`${p.method}: ${msg.error.message}`)); else p.resolve(msg.result);
    });
    ws.addEventListener("close", () => { for (const p of this.pending.values()) p.reject(new Error("CDP socket closed")); this.pending.clear(); });
  }
  static async connect(url) {
    const ws = new WebSocket(url);
    await new Promise((resolve, reject) => {
      ws.addEventListener("open", resolve, { once: true });
      ws.addEventListener("error", () => reject(new Error("CDP connect failed")), { once: true });
    });
    return new Cdp(ws);
  }
  send(method, params = {}, sessionId) {
    const id = ++this.seq;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject, method });
      this.ws.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }));
    });
  }
  close() { try { this.ws.close(); } catch { /* gone */ } }
}

async function shoot({ base, jar, token, studioUrl, out }) {
  // Refuse on a no-browser machine before Chrome is even looked for. The
  // launcher below checks too; this call is the one the launcher census in
  // chrome-process.test.mjs can see, since the launcher is a dynamic import.
  assertBrowserAllowed();
  const { chromeProfile, spawnChrome, closeChrome } = await import("../tooling/chrome/process.mjs");
  const bin = findChrome();
  if (!bin) { const e = new Error(process.env.CHROME ? `CHROME=${process.env.CHROME} is not executable` : "no Chrome/Chromium found; set CHROME"); e.exit = 2; throw e; }
  const profile = chromeProfile("studio-guide-shot-");
  const chrome = spawnChrome(bin, [
    "--headless=new", "--no-sandbox", "--disable-gpu", "--disable-dev-shm-usage",
    "--use-mock-keychain", "--password-store=basic",
    "--no-first-run", "--no-default-browser-check", "--disable-extensions", "--disable-background-networking",
    "--hide-scrollbars", `--window-size=${WIDTH},${HEIGHT}`, "--remote-debugging-port=0", "about:blank",
  ], { profile, stdio: ["ignore", "ignore", "pipe"] });
  let stderr = "";
  chrome.stderr.setEncoding("utf8");
  chrome.stderr.on("data", (t) => { stderr = (stderr + t).slice(-4096); });
  let spawnError = null;
  chrome.on("error", (e) => { spawnError = e; });
  let cdp = null;
  try {
    let port = 0;
    const t0 = Date.now();
    while (!port && Date.now() - t0 < DEVTOOLS_CAP_MS && !spawnError) {
      try { port = Number(fs.readFileSync(path.join(profile, "DevToolsActivePort"), "utf8").split("\n")[0]) || 0; } catch { /* not yet */ }
      if (!port) await sleep(100);
    }
    if (!port) fail(`Chrome did not start within ${DEVTOOLS_CAP_MS / 1000}s${spawnError ? ` (${spawnError.message})` : ""}\n${stderr.trim()}`);
    say(`Chrome up in ${((Date.now() - t0) / 1000).toFixed(1)}s through tooling/chrome/process.mjs`);
    const version = await (await fetch(`http://127.0.0.1:${port}/json/version`)).json();
    cdp = await Cdp.connect(version.webSocketDebuggerUrl);

    const { targetId } = await cdp.send("Target.createTarget", { url: "about:blank" });
    const { sessionId } = await cdp.send("Target.attachToTarget", { targetId, flatten: true });
    const s = (m, p) => cdp.send(m, p, sessionId);
    await s("Network.enable");
    await s("Page.enable");
    await s("Emulation.setDeviceMetricsOverride", { width: WIDTH, height: HEIGHT, deviceScaleFactor: 1, mobile: false });
    // The session cookie from the /login form; the token itself never reaches Chrome.
    await s("Network.setCookies", {
      cookies: [...jar.values()].map((c) => ({
        name: c.name, value: c.value, url: base, path: c.path, httpOnly: c.httpOnly, secure: c.secure,
        ...(c.sameSite ? { sameSite: c.sameSite } : {}),
      })),
    });

    const mainFrame = (await s("Page.getFrameTree")).frameTree.frame.id;
    let docStatus = null, docPath = null;
    const loaded = new Promise((resolve) => {
      cdp.listeners.push((msg) => {
        if (msg.sessionId !== sessionId) return;
        if (msg.method === "Network.responseReceived" && msg.params.type === "Document" && msg.params.frameId === mainFrame) {
          docStatus = msg.params.response.status;
          docPath = new URL(msg.params.response.url).pathname;
        }
        if (msg.method === "Page.loadEventFired") resolve();
      });
    });
    await s("Page.navigate", { url: studioUrl });
    await Promise.race([loaded, sleep(30_000, null, { ref: false }).then(() => fail("/studio did not finish loading in Chrome within 30s"))]);
    say(`  Chrome: ${docPath} -> ${docStatus}`);
    if (docStatus !== 200) fail(`Chrome got ${docStatus} for ${docPath}, not 200`);
    if (docPath === "/login") fail("Chrome landed on /login: the session cookie was not accepted");

    // Let the LiveView connect and paint; a page without one just waits out the cap.
    const evalJs = async (expression) => (await s("Runtime.evaluate", { expression, returnByValue: true })).result.value;
    for (let w = 0; w < 10_000; w += 250) {
      if (await evalJs("!document.querySelector('[data-phx-main]') || !!document.querySelector('.phx-connected')")) break;
      await sleep(250);
    }
    await sleep(750);

    // The image must not show the token: no text, no field value, no markup
    // carries it. The page content comes back to node and is searched here, so
    // the token is never sent to Chrome.
    const page = await evalJs(`[document.body.innerText,
      [...document.querySelectorAll('input, textarea')].map((e) => e.value).join('\\n'),
      document.documentElement.outerHTML]`);
    if (!Array.isArray(page) || page.length !== 3) fail("could not read the page content back from Chrome");
    if (page.some((part) => String(part).includes(token))) fail("the Studio page in Chrome shows the admin token; no screenshot taken");
    say("  the page shows no token (text, field values and HTML checked)");

    const { data } = await s("Page.captureScreenshot", { format: "png", captureBeyondViewport: false });
    const png = Buffer.from(data, "base64");
    fs.mkdirSync(path.dirname(out), { recursive: true });
    fs.writeFileSync(out, png);
    if (png.includes(Buffer.from(token))) fail("the PNG bytes contain the admin token");
    return png;
  } finally {
    if (cdp) {
      await Promise.race([cdp.send("Browser.close").catch(() => {}), sleep(3000)]);
      cdp.close();
    }
    await closeChrome(chrome);
    say("Chrome closed");
  }
}

function teardownStack(envFile) {
  const dest = path.dirname(envFile);
  if (!fs.existsSync(dest)) return;
  try { execFileSync("docker", ["compose", "down", "-v", "--remove-orphans"], { cwd: dest, stdio: "ignore", timeout: 60_000 }); } catch { /* best effort */ }
  fs.rmSync(dest, { recursive: true, force: true });
  say(`took the guide's stack down and removed ${dest}`);
}

async function main() {
  let opts;
  try { opts = parseArgs(process.argv.slice(2)); } catch (e) { process.stderr.write(`studio-guide-screenshot: ${e.message}\n`); return 2; }
  const out = path.resolve(opts.out);
  fs.rmSync(out, { force: true }); // a PNG left from an earlier run is never this run's proof
  let code = 1;
  try {
    const token = readToken(opts.envFile);
    const run = (async () => {
      const jar = await signIn(opts.base, token);
      const studioUrl = await followStudio(opts.base, jar, token);
      return shoot({ base: opts.base, jar, token, studioUrl, out });
    })();
    let timer;
    const png = await Promise.race([run, new Promise((_, rej) => { timer = setTimeout(() => rej(new Refusal(`gave up after ${OVERALL_CAP_MS / 1000}s`)), OVERALL_CAP_MS); })]).finally(() => clearTimeout(timer));
    const v = judgePng(png, { width: WIDTH });
    if (!v.ok) fail(v.reason);
    say(`PASS  ${out} (${png.length} bytes, ${v.reason})`);
    if (process.env.GITHUB_STEP_SUMMARY) {
      fs.appendFileSync(process.env.GITHUB_STEP_SUMMARY, `### Studio after the self-host guide\n\nFirst page saved (${v.width}x${v.height}, ${png.length} bytes); see the \`studio-guide-screenshot\` artifact.\n`);
    }
    code = 0;
  } catch (e) {
    process.stderr.write(`studio-guide-screenshot: FAIL  ${e.message}\n`);
    code = e.exit === 2 ? 2 : 1;
    if (code !== 0) fs.rmSync(out, { force: true }); // no proof file from a failed run
  } finally {
    teardownStack(opts.envFile);
  }
  return code;
}

if (process.argv[1] && fileURLToPath(import.meta.url) === path.resolve(process.argv[1])) {
  // An explicit exit: a timed-out run may still hold timers or a socket, and
  // process.mjs's exit hook kills any Chrome group still alive.
  process.exit(await main());
}
