// Barkifact's same-host frame in a real browser: popups, service workers and
// storage (decision 0015, point 3). Driven by
// test/barkpark_web/barkifact/same_host_threats_test.exs on the hosted
// studio-browser job; resolvePlaywright refuses a machine marked no-browser.
//
// argv: <Studio origin> <shell path>. stdin: one JSON line {cookieName: value}.
// The last stdout line is a JSON report; the exit status is 0 only when every
// check held.
import assert from 'node:assert/strict';
import { createInterface } from 'node:readline';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const [origin, shellPath] = process.argv.slice(2);
const input = createInterface({ input: process.stdin });
const line = await new Promise((resolve) => input.once('line', resolve));
input.close();

const cookies = Object.entries(JSON.parse(line)).map(([name, value]) => ({ name, value, url: origin }));

// Runs unchanged in Studio's own page (the control) and in the frame.
const probe = async () => {
  const out = { origin: self.origin };
  const sync = (name, fn) => {
    try { fn(); out[name] = 'open'; } catch (e) { out[name] = 'blocked:' + (e && e.name); }
  };
  const later = async (name, fn) => {
    try { await fn(); out[name] = 'open'; } catch (e) { out[name] = 'blocked:' + (e && e.name); }
  };
  sync('localStorage', () => { localStorage.setItem('bp-probe', '1'); localStorage.removeItem('bp-probe'); });
  sync('sessionStorage', () => { sessionStorage.setItem('bp-probe', '1'); sessionStorage.removeItem('bp-probe'); });
  sync('cookie', () => { void document.cookie; });
  await later('indexedDB', () => new Promise((resolve, reject) => {
    const req = indexedDB.open('bp-probe');
    req.onsuccess = () => { req.result.close(); resolve(); };
    req.onerror = () => reject(req.error);
  }));
  await later('caches', async () => { await caches.open('bp-probe'); await caches.delete('bp-probe'); });
  await later('serviceWorker', async () => {
    const sw = navigator.serviceWorker;
    if (!sw) throw Object.assign(new Error('absent'), { name: 'Absent' });
    await sw.getRegistrations();
  });
  return out;
};

const STORAGE = ['localStorage', 'sessionStorage', 'cookie', 'indexedDB', 'caches'];
const report = { settled: [] };
const { pw } = resolvePlaywright();
const browser = await pw.chromium.launch();

try {
  const context = await browser.newContext();
  await context.addCookies(cookies);
  const page = await context.newPage();
  await page.goto(origin + shellPath, { waitUntil: 'load' });

  const framed = page.frameLocator('#barkifact-frame');
  await framed.locator('#marker').waitFor({ timeout: 15_000 });
  const frame = page.frames().find((f) => f.url().includes('/frame/'));
  assert.ok(frame, 'the shell has no Barkifact frame');

  const top = await page.evaluate(probe);
  const inner = await frame.evaluate(probe);
  report.top = top;
  report.frame = inner;
  assert.equal(top.origin, origin, 'the control did not run on Studio');
  assert.equal(inner.origin, 'null', 'the frame is not an opaque origin');

  // Storage: open to Studio, closed to the page.
  for (const name of STORAGE) {
    assert.equal(top[name], 'open', `control: ${name} should be open on Studio`);
    assert.match(inner[name], /^blocked:/, `the frame reached ${name}`);
  }

  // Service workers: the API exists here, and the page can't use it.
  assert.equal(top.serviceWorker, 'open', 'control: no service worker API in this browser');
  assert.match(inner.serviceWorker, /^blocked:/, 'the frame reached the service worker API');
  report.register = await frame.evaluate(async () => {
    try { await navigator.serviceWorker.register('sw.js'); return 'open'; } catch (e) { return 'blocked:' + (e && e.name); }
  });
  assert.match(report.register, /^blocked:/, 'the frame registered a service worker');

  // Fetches: its own file loads, Studio does not.
  await framed.locator('#fetches').filter({ hasText: 'studio' }).waitFor();
  report.fetches = JSON.parse(await framed.locator('#fetches').textContent());
  assert.equal(report.fetches.own, 'open', 'control: the page could not fetch its own file');
  assert.match(report.fetches.studio, /^blocked:/, 'the page fetched a Studio page');

  // Popups: the page's own URL opened top-level is refused, never run.
  const [selfPopup] = await Promise.all([
    context.waitForEvent('page'),
    framed.locator('#pop-self').click(),
  ]);
  await selfPopup.getByText('Open this page in Barkpark.').waitFor({ timeout: 15_000 });
  const selfText = await selfPopup.evaluate(() => document.body.innerText);
  assert.ok(!selfText.includes('Same-host probe'), 'the page ran top-level on Studio');

  // A Studio page in a popup: the page holds no handle that can read it.
  const [shellPopup] = await Promise.all([
    context.waitForEvent('page'),
    framed.locator('#pop-shell').click(),
  ]);
  await shellPopup.locator('[data-test-id="barkifact-shell"]').waitFor({ timeout: 15_000 });

  await framed.locator('#read').click();
  await framed.locator('#reads').filter({ hasText: 'shell' }).waitFor();
  report.popups = JSON.parse(await framed.locator('#reads').textContent());
  for (const [name, value] of Object.entries(report.popups)) {
    assert.match(value, /^(blocked:|no-handle$)/, `the page read its ${name} popup: ${value}`);
  }

  // The order the test expects; storage and workers were checked above.
  report.settled = ['popups', 'service workers', 'storage'];
} catch (error) {
  report.settled = [];
  report.error = String(error && error.stack || error);
  process.exitCode = 1;
} finally {
  await browser.close();
  process.stdout.write(JSON.stringify(report) + '\n');
}
