// A page with the editor built from source, in Chromium, WebKit or Firefox, for checks that press real keys.
// Needs Playwright: PLAYWRIGHT_DIR="$(npm root -g)/playwright".
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { buildLocal } from "../scripts/build-local.mjs";
import { assertBrowserAllowed } from "./no-browser.mjs";

assertBrowserAllowed();
const playwright = createRequire(import.meta.url)(process.env.PLAYWRIGHT_DIR || "playwright");
const dir = mkdtempSync(join(tmpdir(), "bp-real-keys-")); // each check builds its own: they run side by side
let BUNDLE;
try {
  await buildLocal({ outDir: dir, logLevel: "warning" });
  BUNDLE = readFileSync(join(dir, "bp-paper-editor.bundle.js"), "utf8");
} finally {
  rmSync(dir, { recursive: true, force: true });
}

/** Runs `check(t, browser)` once in each browser. */
export function inEachBrowser(check) {
  for (const name of ["chromium", "webkit", "firefox"]) {
    test(name, async (t) => {
      const browser = await playwright[name].launch();
      t.after(() => browser.close());
      await check(t, browser);
    });
  }
}

export async function openPage(browser, platform = "Linux x86_64") {
  const page = await browser.newPage();
  await page.addInitScript((name) => {
    Object.defineProperty(Navigator.prototype, "platform", { configurable: true, get: () => name });
    window.BP_PAPER_EDITOR_NO_INJECT = true;
  }, platform);
  await page.route("**/*", (route) => (new URL(route.request().url()).pathname === "/"
    ? route.fulfill({ contentType: "text/html", body: "<!doctype html><meta charset=utf-8><title>Editor</title><body></body>" })
    : route.fulfill({ status: 404, body: "" })));
  await page.goto("http://editor.test/");
  await page.addScriptTag({ content: BUNDLE });
  return page;
}

/** Waits for the editor in `window.host` and gives it the focus. */
export async function focusEditor(page) {
  await page.waitForFunction(() => window.host._editor?.view.dom.isConnected);
  await page.evaluate(() => window.host._editor.view.focus());
  await page.waitForFunction(() => document.activeElement === window.host._editor.view.dom);
}

export const words = (page) => page.evaluate(() => window.host._editor.getText());
