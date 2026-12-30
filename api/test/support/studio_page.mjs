// Chrome for the tests that use Studio one act at a time (studio_page.ex).
// A line in is something the person does; a line out is what the page then
// shows. The test reads the store in between.
import { createInterface } from 'node:readline';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

// BP_STUDIO_BROWSER_CHROME names an installed Chrome, which then runs in its
// own sandbox. Without it: Playwright's browser, as in the other tests here.
export function startChrome() {
  const installed = process.env.BP_STUDIO_BROWSER_CHROME;
  const { pw } = resolvePlaywright();
  return pw.chromium.launch(
    installed ? { executablePath: installed, chromiumSandbox: true } : {});
}

// Runs in the page before its own scripts. `testLine` is the page's line to
// the server: what was asked, and answers that can be held back and let go in
// their order. `testReads` is how many fetched answers are not yet read.
export function watch() {
  const line = { asks: [], waiting: [], held: false };
  window.testLine = line;
  const parts = (data) => {
    try {
      const said = JSON.parse(data);
      return Array.isArray(said) ? said : [];
    } catch {
      return [];
    }
  };
  window.WebSocket = class extends window.WebSocket {
    #asks = new Map();
    send(data) {
      const [, ref, , kind, payload] = parts(data);
      if (kind === 'event') {
        const ask = { event: payload.event, state: 'sent' };
        this.#asks.set(ref, ask);
        line.asks.push(ask);
      }
      super.send(data);
    }
    set onmessage(hear) {
      super.onmessage = (message) => {
        const [, ref, , kind] = parts(message.data);
        const ask = kind === 'phx_reply' ? this.#asks.get(ref) : undefined;
        const deliver = () => {
          hear.call(this, message);
          if (ask) ask.state = 'answered';
        };
        if (!line.held) return deliver();
        if (ask) ask.state = 'held';
        line.waiting.push(deliver);
      };
    }
  };

  window.testReads = 0;
  const counted = (promise) => {
    const done = () => { window.testReads -= 1; };
    window.testReads += 1;
    promise.then(done, done);
    return promise;
  };
  const { fetch } = window;
  window.fetch = (...args) => counted(fetch.apply(window, args));
  for (const how of ['json', 'text']) {
    const read = Response.prototype[how];
    Response.prototype[how] = function () { return counted(read.call(this)); };
  }
}

export const hold = (page) => page.evaluate(() => { window.testLine.held = true; });

export const letGo = (page) => page.evaluate(() => {
  window.testLine.held = false;
  while (window.testLine.waiting.length) window.testLine.waiting.shift()();
});

// How many times the page has asked the server for `event`.
export const asked = (page, event) => page.evaluate((name) =>
  window.testLine.asks.filter((ask) => ask.event === name).length, event);

// The newest ask for `event`, past the first `before` ones, has its answer
// back from the server, held.
export const answerHeld = (page, event, before) => page.waitForFunction(([name, n]) => {
  const asks = window.testLine.asks.filter((ask) => ask.event === name);
  return asks.length > n && asks.at(-1).state === 'held';
}, [event, before]);

// All that was asked is answered, and the page has drawn after it.
export async function settled(page) {
  await page.waitForFunction(() => window.testLine.asks.every((ask) => ask.state === 'answered'));
  await page.evaluate(() => new Promise((drawn) =>
    requestAnimationFrame(() => requestAnimationFrame(drawn))));
}

// Every fetched answer is read, and the page has drawn after it.
export async function readAll(page) {
  await page.waitForFunction(() => window.testReads === 0);
  await page.evaluate(() => new Promise((drawn) =>
    requestAnimationFrame(() => requestAnimationFrame(drawn))));
}

export async function visit(page, url) {
  await page.goto(url, { waitUntil: 'domcontentloaded' });
  await page.locator('[data-phx-main].phx-connected').waitFor();
}

// The fetched answers that `which` picks, by address and text, are held on
// their way to the page. `came` is when the first one is in from the server.
export async function holdAnswers(page, address, which = () => true) {
  let come;
  let go;
  const came = new Promise((resolve) => { come = resolve; });
  const going = new Promise((resolve) => { go = resolve; });
  const late = new Promise((_, fail) =>
    setTimeout(() => fail(new Error(`no answer came from ${address}`)), 15_000));
  late.catch(() => {});
  await page.route(address, async (route) => {
    const answer = await route.fetch();
    if (which(await answer.text())) {
      come(answer.status());
      await going;
    }
    await route.fulfill({ response: answer });
  });
  return { came: Promise.race([came, late]), letGo: go };
}

// `acts` is what the test can ask for, by name. Each gets the page and what
// the test sent with it, and gives back what the test is to read.
export async function drive({ context: options, acts }) {
  const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
  const { origin, cookies } = JSON.parse((await lines.next()).value);
  const browser = await startChrome();
  try {
    const context = await browser.newContext({
      viewport: { width: 1500, height: 1200 }, locale: 'en-GB', ...options });
    context.setDefaultTimeout(15_000);
    await context.addCookies(
      Object.entries(cookies).map(([name, value]) => ({ name, value, url: origin })));
    await context.addInitScript(watch);
    const page = await context.newPage();
    const broken = [];
    page.on('pageerror', (e) => broken.push(e.message));
    for (;;) {
      const { value, done } = await lines.next();
      if (done) break;
      const { act, ...details } = JSON.parse(value);
      if (act === 'leave') break;
      let said;
      try {
        said = (await acts[act]({ page, context, origin, ...details })) ?? {};
      } catch (e) {
        said = { failed: `${e.message.slice(0, 1500)}\nerrors on the page: ${JSON.stringify(broken)}` };
      }
      process.stdout.write(`${JSON.stringify(said)}\n`);
    }
  } finally {
    await browser.close();
  }
  process.exit(0);
}
