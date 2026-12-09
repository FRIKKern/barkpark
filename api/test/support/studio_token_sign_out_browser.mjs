import assert from 'node:assert/strict';
import { createInterface } from 'node:readline';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const [origin, path] = process.argv.slice(2);
const input = createInterface({ input: process.stdin });
const line = await new Promise((resolve) => input.once('line', resolve));
input.close();

const cookies = Object.entries(JSON.parse(line)).map(([name, value]) => ({
  name,
  value,
  url: origin,
}));

const { pw } = resolvePlaywright();
const browser = await pw.chromium.launch();
try {
  const context = await browser.newContext();
  await context.addCookies(cookies);
  const page = await context.newPage();

  const redirects = [];
  page.on('websocket', (socket) => {
    if (new URL(socket.url()).pathname !== '/live/websocket') return;
    socket.on('framereceived', ({ payload }) => {
      if (typeof payload !== 'string') return;
      const [, , , event, response] = JSON.parse(payload);
      if (event === 'redirect') redirects.push(response);
    });
  });

  await page.goto(origin + path, { waitUntil: 'domcontentloaded' });
  await page.locator('[data-phx-main].phx-connected').waitFor();
  process.stdout.write('joined\n');

  const flash = page.getByText('You were signed out — sign in again', { exact: true });
  await flash.waitFor({ timeout: 12_000 });
  assert.equal(new URL(page.url()).pathname, '/login');
  assert.ok(redirects.some(({ to, flash }) => to === '/login' && flash));
} finally {
  await browser.close();
}
