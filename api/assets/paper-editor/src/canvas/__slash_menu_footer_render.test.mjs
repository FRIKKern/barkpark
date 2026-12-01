// __slash_menu_footer_render.test.mjs — the "/" slash menu and the Cmd-P command palette
// stay inside a 280 px phone screen, and their shared footer (.bp-slash-foot) stays on one line.
//
// The slash menu was a fixed 280 px, so at a 280 px viewport it ended at x=288; its footer
// wrapped when a host's data-strings carried longer words. Same measuring method as
// __picker_footer_render.mjs (the [[ picker's twin check): a fresh temp build of this
// package's bundle and stylesheets, a real <bp-paper-canvas>, headless Chromium, at 280, 390
// and 1440 px (or BP_SLASH_WIDTHS), with the default English words and with longer host words.
//
//   Run:  node src/canvas/__slash_menu_footer_render.test.mjs   (or: npm test)
//   Env:  BP_CHROME=/path/to/chrome
//
// No Chromium prints SKIP and exits 0, so `npm test` still runs on a machine with none;
// under BP_REQUIRE_CHROME=1 a SKIP exits 1 (src/__rig.mjs).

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
// The slash menu and palette skins live in the shell stylesheet, not in bp-paper-editor.css.
const css = ["bp-paper-editor.css", "bp-paper-editor-shell.css"].map((f) => readFileSync(join(ASSETS, f), "utf8")).join("\n");
const bundle = join(ASSETS, "bp-paper-editor.bundle.js");

// Measure one popup: its box against the viewport, and how many lines its footer's text takes.
const probe = `
  const measure = (el) => {
    const foot = el.querySelector(".bp-slash-foot");
    const range = document.createRange();
    range.selectNodeContents(foot);
    const mids = [...range.getClientRects()].filter((r) => r.width > 0).map((r) => (r.top + r.bottom) / 2).sort((a, b) => a - b);
    const box = el.getBoundingClientRect();
    return { lines: mids.filter((m, i) => i === 0 || m - mids[i - 1] > 6).length, left: Math.round(box.left), right: Math.round(box.right), text: foot.textContent };
  };
  const canvas = document.createElement("bp-paper-canvas");
  canvas.setAttribute("editable", "");
  canvas.blocks = [{ id: "p1", type: "paragraph", content: [{ type: "text", value: "See " }] }];
  document.body.appendChild(canvas);
  setTimeout(() => {
    canvas._editor.commands.focus("end");
    canvas._openSlash("");
    setTimeout(() => {
      const slash = measure(document.querySelector(".bp-slash-menu:not(.bp-cmd-palette)"));
      canvas._closeSlash();
      canvas._openPalette();
      setTimeout(() => {
        const palette = measure(document.querySelector(".bp-slash-menu.bp-cmd-palette"));
        document.getElementById("__out").textContent = "RESULT" + JSON.stringify({ vw: window.innerWidth, slash, palette });
      }, 300);
    }, 300);
  }, 400);
`;

function render(width, strings) {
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

const LONG = { insert: "sett inn blokken her", run: "kjør den valgte kommandoen", navigate: "bla gjennom resultatene", dismiss: "lukk uten å velge noe" };
const rig = tally();
const check = (name, ok, got) => rig.record(name, ok, JSON.stringify(got));

for (const width of WIDTHS) {
  for (const [words, strings] of [["default", {}], ["a host's longer", LONG]]) {
    const r = render(width, strings);
    check(`the viewport is ${width} px (${words} words)`, r.vw === width, r);
    for (const name of ["slash menu", "palette"]) {
      const p = r[name === "slash menu" ? "slash" : "palette"];
      check(`the ${name} stays inside a ${width} px viewport (${words} words)`, p.left >= 0 && p.right <= r.vw, p);
      check(`the ${name} footer is one line at ${width} px (${words} words)`, p.lines === 1, p);
    }
  }
}

console.log(rig.failures ? `\n${rig.failures} failing` : "\nall pass");
exitRig(rig.passes, rig.failures);
