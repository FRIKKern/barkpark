// __slash_menu_footer_render.test.mjs — the slash menu and the command palette fit a 280 px
// phone, and their shared footer (.bp-slash-foot) stays on one line.
//
// The slash menu was a fixed 280 px wide, so at a 280 px viewport it ran 8 px off screen, and
// its footer wrapped to two lines when a host supplied longer words (data-strings). The [[
// picker got the same fix in 1.17.0; this is __picker_footer_render.mjs's measuring method
// pointed at the slash menu and the palette. Line boxes are layout, so it is measured in
// headless Chromium: a fresh temp build of this package's bundle, stylesheet and shell
// stylesheet, a real <bp-paper-canvas>, the slash menu opened, then the palette, at 280, 390
// and 1440 px (or BP_SLASH_WIDTHS), with English words and with a host's longer words.
//
//   Run:  node src/canvas/__slash_menu_footer_render.test.mjs
//   Env:  BP_CHROME=/path/to/chrome
// It needs node_modules for that build.
//
// No Chromium prints SKIP and exits 0, like __picker_footer_render.mjs; with BP_REQUIRE_CHROME=1 a SKIP exits 1.

import { execFileSync } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { join } from "node:path";
import { buildLocal } from "../../scripts/build-local.mjs";
import { exitRig, skip, tally } from "../__rig.mjs";

const WIDTHS = (process.env.BP_SLASH_WIDTHS || "280,390,1440").split(",").map(Number);

function findChrome() {
  if (process.env.BP_CHROME) return process.env.BP_CHROME;
  const cache = join(homedir(), ".cache/puppeteer");
  for (const kind of ["chrome-headless-shell", "chrome"]) {
    const root = join(cache, kind);
    if (!existsSync(root)) continue;
    const bin = kind === "chrome" ? "Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing" : kind;
    for (const build of readdirSync(root)) {
      for (const dir of [`${kind}-mac-arm64`, `${kind}-mac-x64`, `${kind}-linux64`]) {
        const p = join(root, build, dir, kind === "chrome" && dir.endsWith("linux64") ? "chrome" : bin);
        if (existsSync(p)) return p;
      }
    }
  }
  for (const p of ["/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", "/usr/bin/google-chrome", "/usr/bin/chromium"]) {
    if (existsSync(p)) return p;
  }
  return null;
}

const CHROME = findChrome();
if (!CHROME) {
  process.exit(skip("__slash_menu_footer_render.test.mjs — no Chromium found. Set BP_CHROME or install chrome-headless-shell."));
}

const ASSETS = mkdtempSync(join(tmpdir(), "bp-slash-dist-"));
const TMP = mkdtempSync(join(tmpdir(), "bp-slash-foot-"));
process.on("exit", () => {
  rmSync(ASSETS, { recursive: true, force: true });
  rmSync(TMP, { recursive: true, force: true });
});
await buildLocal({ outDir: ASSETS, logLevel: "warning" });
// The slash menu's chrome lives in the shell stylesheet, the canvas's in the bundle's.
const css = ["bp-paper-editor.css", "bp-paper-editor-shell.css"].map((f) => readFileSync(join(ASSETS, f), "utf8")).join("\n");
const bundle = join(ASSETS, "bp-paper-editor.bundle.js");

// Opens the slash menu the way the block handle's + does (_openSlash("")), measures it,
// closes it, then opens the palette the way Mod-p does (_openPalette()) and measures that.
const probe = `
  function read(sel) {
    const el = [...document.querySelectorAll(sel)].find((e) => getComputedStyle(e).display !== "none");
    if (!el) return { missing: sel };
    const foot = el.querySelector(".bp-slash-foot");
    const range = document.createRange();
    range.selectNodeContents(foot);
    const mids = [...range.getClientRects()].filter((r) => r.width > 0).map((r) => (r.top + r.bottom) / 2).sort((a, b) => a - b);
    const lines = mids.filter((m, i) => i === 0 || m - mids[i - 1] > 6).length;
    const box = el.getBoundingClientRect();
    return { lines, left: Math.round(box.left), right: Math.round(box.right), width: Math.round(box.width), text: foot.textContent };
  }
  const out = (r) => { document.getElementById("__out").textContent = "RESULT" + JSON.stringify(r); };
  const canvas = document.createElement("bp-paper-canvas");
  canvas.setAttribute("editable", "");
  canvas.blocks = [{ id: "p1", type: "paragraph", content: [{ type: "text", value: "See " }] }];
  document.body.appendChild(canvas);
  setTimeout(() => {
    try {
      canvas._editor.commands.focus("end");
      canvas._openSlash("");
    } catch (e) { return out({ error: "slash: " + e.message }); }
    setTimeout(() => {
      const slash = read(".bp-slash-menu:not(.bp-cmd-palette)");
      try {
        canvas._closeSlash();
        canvas._openPalette();
      } catch (e) { return out({ vw: window.innerWidth, slash, error: "palette: " + e.message }); }
      setTimeout(() => {
        out({ vw: window.innerWidth, slash, palette: read(".bp-slash-menu.bp-cmd-palette") });
      }, 300);
    }, 300);
  }, 400);
`;

function measure(width, strings) {
  const file = join(TMP, "case.html");
  const attr = JSON.stringify(strings).replace(/&/g, "&amp;").replace(/"/g, "&quot;");
  writeFileSync(file, `<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><style>html,body{margin:0}${css}</style><script>window.BP_PAPER_EDITOR_NO_INJECT = true;</script></head><body data-strings="${attr}"><pre id="__out">pending</pre><script src="file://${bundle}"></script><script>${probe}</script></body></html>`);
  const dom = execFileSync(CHROME, [
    "--headless", "--disable-gpu", "--no-sandbox", "--hide-scrollbars",
    `--window-size=${width},900`, "--virtual-time-budget=5000", "--dump-dom", `file://${file}`,
  ], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"], maxBuffer: 16 * 1024 * 1024 });
  const m = dom.match(/RESULT(\{.*?\})<\/pre>/s);
  if (!m) throw new Error("the page produced no RESULT marker");
  return JSON.parse(m[1].replace(/&quot;/g, '"').replace(/&amp;/g, "&").replace(/&lt;/g, "<").replace(/&gt;/g, ">"));
}

const LONG = {
  insert: "sett inn blokken her",
  run: "kjør kommandoen nå",
  navigate: "bla gjennom resultatene",
  dismiss: "lukk uten å velge noe",
};
const rig = tally();
const check = (name, ok, got) => rig.record(name, ok, JSON.stringify(got));
const inside = (box, vw) => Boolean(box) && box.left >= 0 && box.right <= vw;

for (const width of WIDTHS) {
  for (const [words, strings] of [["English words", {}], ["a host's longer words", LONG]]) {
    const r = measure(width, strings);
    check(`the page rendered at ${width} px with ${words}`, r.vw === width && !r.error, r);
    for (const kind of ["slash", "palette"]) {
      const box = r[kind];
      const name = kind === "slash" ? "slash menu" : "command palette";
      check(`the ${name} stays inside a ${width} px viewport with ${words}`, inside(box, r.vw), box);
      check(`the ${name} footer is one line at ${width} px with ${words}`, box?.lines === 1, box);
    }
  }
}

console.log(rig.failures ? `\n${rig.failures} failing` : "\nall pass");
exitRig(rig.passes, rig.failures);
