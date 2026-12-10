import assert from 'node:assert/strict';
import { once } from 'node:events';
import { readFile, writeFile } from 'node:fs/promises';
import { createServer } from 'node:https';
import { resolvePlaywright } from '../../../scripts/studio-desk-measure.mjs';

const [app, acsPath, fixture, keyfile, certfile, sameSiteFile] = process.argv.slice(2);
const assertions = JSON.parse(await readFile(fixture, 'utf8'));
const { pw } = resolvePlaywright();
const finishPath = acsPath.replace(/\/acs$/, '/finish');
const isFinish = (response) => {
  const url = new URL(response.url());
  return url.origin === app && url.pathname === finishPath;
};
const timeout = 12_000;

const tls = { key: await readFile(keyfile), cert: await readFile(certfile) };
const idp = createServer(tls, (req, res) => {
  const assertion = assertions[req.url.slice(1)];
  if (!assertion) {
    res.writeHead(404).end();
    return;
  }
  res.writeHead(200, { 'Content-Type': 'text/html' }).end(`<!doctype html>
    <form method="post" action="${app + acsPath}">
      <input type="hidden" name="SAMLResponse" value="${assertion}">
      <button>Continue</button>
    </form>`);
});
idp.listen(0, '127.0.0.1');
await once(idp, 'listening');
const idpOrigin = `https://127.0.0.1:${idp.address().port}`;

async function check(engine) {
  await writeFile(sameSiteFile, '');
  const exposeNetwork = `${new URL(app).host},${new URL(idpOrigin).host}`;
  const browserServer = process.env[`BP_SAML_${engine.toUpperCase()}_BROWSER_WS`]
    ?? process.env.BP_SAML_BROWSER_WS;
  const browser = browserServer
    ? await pw[engine].connect(browserServer, { exposeNetwork, timeout })
    : await pw[engine].launch({ timeout });
  try {
    const context = await browser.newContext({ ignoreHTTPSErrors: true });
    const page = await context.newPage();
    page.setDefaultTimeout(timeout);
    const finish = [];

    page.on('response', (response) => {
      if (isFinish(response)) finish.push(response);
    });

    await page.goto(`${idpOrigin}/${engine}`);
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

    // Read the server's value because WebKit can hide redirect headers.
    const sameSite = await readFile(sameSiteFile, 'utf8');
    assert.ok(sameSite, 'the ACS must set SameSite on the binding cookie');
    console.log(`${engine} ${browser.version()}: ACS binding cookie SameSite=${sameSite}`);
  } finally {
    await browser.close();
  }
}

try {
  for (const engine of ['chromium', 'firefox', 'webkit']) {
    try {
      await check(engine);
    } catch (error) {
      console.error(`${engine}: ${error.message}`);
      process.exitCode = 1;
    }
  }
} finally {
  idp.close();
}
