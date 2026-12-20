// The browser-only E02 check runs the same keys as the full capture, without
// requiring ffmpeg, screenshots, other journeys or an E12 candidate.
import assert from "node:assert/strict";
import test from "node:test";
import { buildLocal } from "../scripts/build-local.mjs";
import { start } from "../src/testing-ground/server.mjs";
import { evaluate, launchChrome, navigate } from "./browser.mjs";
import { e02Keys } from "./run.mjs";
import { startHostServer } from "./server.mjs";

test("E02 Backspace in the paper editor", async (t) => {
  const { outDir } = await buildLocal();
  const ground = await start({ builds: [{ label: "source", sha: process.env.GITHUB_SHA, dir: outDir }] });
  t.after(() => ground.close());
  const host = await startHostServer({ testingGround: ground });
  t.after(() => host.close());
  const browser = await launchChrome();
  t.after(() => browser.close());
  await navigate(browser.cdp, `${host.url}/hosts/reader-edit/?doc=drill:D04`);
  await evaluate(browser.cdp, `(() => {
    window.e02Keys = [];
    const canvas = window.testingGround.state.canvases[0];
    canvas.addEventListener("keydown", event => {
      if (event.isTrusted) window.e02Keys.push(event.key);
    }, true);
  })()`);
  await e02Keys(browser.cdp);
  assert.deepEqual(await evaluate(browser.cdp, "window.e02Keys"),
    ["Enter", "Backspace", "Backspace", "Backspace"], "trusted keydowns received by the canvas");
});
