import assert from 'node:assert/strict';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const [app, startPath, acsPath] = process.argv.slice(2);
const { pw } = resolvePlaywright();
const finishPath = acsPath.replace(/\/acs$/, '/finish');
const isFinish = (response) => {
  const url = new URL(response.url());
  return url.origin === app && url.pathname === finishPath;
};
const timeout = 12_000;

const idp = new URL(app);
idp.hostname = '127.0.0.1';

async function checkFlow(browser, url, cookieFromStart) {
  const context = await browser.newContext({ ignoreHTTPSErrors: true });
  try {
    const page = await context.newPage();
    page.setDefaultTimeout(timeout);
    const finish = [];

    page.on('response', (response) => {
      if (isFinish(response)) finish.push(response);
    });

    await page.goto(url);
    assert.equal(new URL(page.url()).origin, idp.origin);
    const binding = (await context.cookies(app)).find((cookie) => cookie.name === '__Host-bp_saml_bind');
    assert.equal(binding?.sameSite, cookieFromStart ? 'Lax' : undefined);

    const [acs] = await Promise.all([
      page.waitForResponse(app + acsPath),
      page.waitForResponse((response) => isFinish(response) && response.status() !== 200),
      page.getByRole('button', { name: 'Continue' }).click(),
    ]);
    assert.equal(acs.status(), 303);
    assert.equal(acs.request().method(), 'POST');
    assert.deepEqual(finish.map((response) => response.status()), [200, 302],
      'the finish path must bounce once and then sign in');
    const [bounce, final] = finish;
    assert.equal(bounce.request().method(), 'GET');
    assert.equal(final.request().method(), 'GET');
  } finally {
    await context.close();
  }
}

async function check(engine) {
  const exposeNetwork = [new URL(app).host, idp.host].join(',');
  const browserServer = process.env['BP_SAML_' + engine.toUpperCase() + '_BROWSER_WS']
    ?? process.env.BP_SAML_BROWSER_WS;
  const browser = browserServer
    ? await pw[engine].connect(browserServer, { exposeNetwork, timeout })
    : await pw[engine].launch({ timeout });
  try {
    await checkFlow(browser, app + startPath, true);
    console.log('%s %s: start cookie survived the ACS bounce', engine, browser.version());

    await checkFlow(browser, idp.origin + '/test-idp?initiated=1', false);
    console.log('%s %s: ACS cookie survived the IdP-initiated bounce', engine, browser.version());
  } finally {
    await browser.close();
  }
}

for (const engine of ['chromium', 'firefox', 'webkit']) {
  try {
    await check(engine);
  } catch (error) {
    console.error('%s: %s', engine, error.message);
    process.exitCode = 1;
  }
}
