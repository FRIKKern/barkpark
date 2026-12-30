import { resolvePlaywright } from "../../../scripts/studio-desk-measure.mjs";
import { createInterface } from "node:readline";
const lines = createInterface({ input: process.stdin });
const { origin, history, cookies, row } = JSON.parse((await lines[Symbol.asyncIterator]().next()).value);
lines.close();
const browser = await resolvePlaywright().pw.chromium.launch();
const page = await browser.newPage({ viewport: { width: 390, height: 844 } });
page.setDefaultTimeout(6000);
await page.context().addCookies(Object.entries(cookies).map(([name, value]) => ({ name, value, url: origin })));
// Hold replies until focus has moved off the chosen row.
await page.addInitScript(() => {
  window.WebSocket = class extends WebSocket {
    set onmessage(fn) {
      super.onmessage = e => window.hold ? window.hold.push(() => fn.call(this, e)) : fn.call(this, e);
    }
  };
});
const back = "[data-desk-revision-back]";
const actions = '.dk-edit .pane-header button[id$="-actions-button"]';
const size = width => page.setViewportSize({ width, height: 844 });
async function open() {
  await page.goto(origin + history);
  await page.waitForSelector("[data-phx-main].phx-connected");
  await page.waitForFunction(() => !!window.BarkparkDeskRevisionFocus);
  await page.locator(row).focus();
}
async function focused(selector) {
  await page.waitForSelector(selector);
  await page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))));
  return page.locator(selector).evaluate(el => el === document.activeElement);
}
await open();
await page.evaluate(() => { window.hold = []; });
await page.keyboard.press("Enter");
await page.locator(actions).focus();
await page.evaluate(() => { const held = window.hold; window.hold = null; held.forEach(run => run()); });
await page.waitForSelector(back);
const late = await focused(actions);

await size(1280);
await open();
await page.keyboard.press("Enter");
const wide = await focused(row + '[aria-current=true]');
await size(390);
const narrow = await focused(back);
await page.locator(back).focus();
await size(1280);
const again = await focused(row);

await size(390);
await open();
await page.keyboard.press("Enter");
const selected = await focused(back);
await page.locator(back).press("Enter");
const returned = await focused('.history [role="tab"][aria-selected="true"]');
await browser.close();
console.log(JSON.stringify({ late, wide, narrow, again, selected, returned }));
