// Barkpark Cloud's console in Chrome: the keys in a list row, and a site's
// GitHub dialog when an answer comes late. The page is the console's own files;
// the API is a small stand-in below, which keeps what the page saves.
//
//   node cloud/test/support/console_site_rows_browser.mjs [part of a test's name]
//
// Needs Playwright, as the Studio's browser tests do; BP_STUDIO_BROWSER_CHROME
// names an installed Chrome. No CI job runs this file. It ends with 1 when a
// test fails and when no test has the name.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { extname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { readAll, startChrome, watch } from '../../../api/test/support/studio_page.mjs';

const FILES = fileURLToPath(new URL('../../priv/static/', import.meta.url));
const TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css',
  '.svg': 'image/svg+xml', '.ico': 'image/x-icon', '.woff2': 'font/woff2' };
const CONSOLE = 'https://console.example.test';
const BOX = 'https://box.example.test';
const THEN = '2026-01-05T09:00:00Z';

const site = (id, branch) => ({
  id, name: `${id} shop`, slug: id, framework: 'astro', domains: [`${id}.example.test`],
  barkpark_id: 'box', github_repo: null, github_branch: branch, github_webhook_configured: false,
  previews_enabled: true, current_deployment_id: `${id}-build`, content_bound: false,
  bootstrap_dataset: null, theme: null, inserted_at: THEN, updated_at: THEN
});

// `repoReads` holds the answers to "which repositories are there", one for
// each time the page asks: calling one sends it.
function standIn() {
  const sites = [site('harbour', 'trunk'), site('market', 'release')];
  const box = { id: 'box', name: 'Example box', slug: 'box', host: 'box.example.test', url: BOX,
    provision_status: 'succeeded', health_status: 'up', agent_status: 'online', provider: 'hetzner',
    inserted_at: THEN, updated_at: THEN };
  const repos = ['example/harbour', 'example/market'].map((name) => ({ full_name: name, private: false }));
  const repoReads = [];
  const saved = [];
  const fixed = {
    'GET /v1/me': { user: { id: 'person', email: 'person@example.test' },
      team: { id: 'team', name: 'Example team' }, role: 'owner' },
    'GET /v1/barkparks': { barkparks: [box] },
    'GET /v1/github/installation': { configured: true, connected: true, account_login: 'example' },
    'POST /v1/barkparks/box/studio-link': { url: `${BOX}/studio` }
  };

  async function answer(method, path, body) {
    const asked = `${method} ${path}`;
    if (fixed[asked]) return [200, fixed[asked]];
    if (asked === 'GET /v1/sites') return [200, { sites }];
    if (asked === 'GET /v1/github/repos')
      return new Promise((send) => repoReads.push(() => send([200, { repos }])));
    if (asked === 'POST /v1/auth/sse-ticket') return [403, { error: 'forbidden' }];
    const [, id, rest] = path.match(/^\/v1\/sites\/([^/]+)(.*)$/) ?? [];
    const one = sites.find((s) => s.id === id);
    if (one && asked === `GET /v1/sites/${id}`) return [200, { site: one }];
    if (one && method === 'GET' && rest === '/deployments') return [200, { deployments: [] }];
    if (one && method === 'GET' && rest === '/previews') return [200, { previews: [] }];
    if (one && method === 'POST' && rest === '/github/connect') {
      Object.assign(one, { github_repo: body.repo_full_name, github_branch: body.branch });
      saved.push({ site: id, repo: body.repo_full_name, branch: body.branch });
      return [200, { site: one }];
    }
    return [404, { error: 'not_found' }];
  }
  return { answer, repoReads, saved };
}

async function serve(context, api) {
  await context.route('**/*', async (route) => {
    const request = route.request();
    const { origin, host, pathname } = new URL(request.url());
    if (origin !== CONSOLE)
      return route.fulfill({ contentType: 'text/html', body: `<title>${host}</title>` });
    if (pathname.startsWith('/v1/')) {
      const [status, json] = await api.answer(request.method(), pathname, request.postDataJSON());
      return route.fulfill({ status, json });
    }
    const file = pathname === '/' ? 'index.html' : pathname.slice(1);
    const body = await readFile(join(FILES, file)).catch(() => null);
    return body
      ? route.fulfill({ contentType: TYPES[extname(file)] ?? 'application/octet-stream', body })
      : route.fulfill({ status: 404, body: '' });
  });
  await context.addInitScript(watch);
  await context.addInitScript((origin) => {
    if (location.origin === origin)
      localStorage.setItem('bpcloud.session', JSON.stringify({ token: 'example', team_id: 'team' }));
  }, CONSOLE);
}

async function soon(what, holds) {
  for (let i = 0; i < 200; i += 1) {
    if (await holds()) return;
    await new Promise((wait) => setTimeout(wait, 50));
  }
  assert.fail(`${what} did not come`);
}

async function open(page, hash, row) {
  await page.goto(`${CONSOLE}/${hash}`, { waitUntil: 'domcontentloaded' });
  await page.locator(row).first().waitFor();
  await readAll(page);
}

// From the row with Tab to a link or button inside it.
async function tabTo(page, row, inside) {
  await page.locator(row).focus();
  for (let i = 0; i < 6; i += 1) {
    await page.keyboard.press('Tab');
    const there = await page.evaluate((wanted) => document.activeElement.matches(wanted), `${row} ${inside}`);
    if (there) return;
  }
  assert.fail(`Tab does not reach ${inside}`);
}

// Where Enter takes the person: a new tab, or another page in this one.
async function enter(page) {
  const before = new URL(page.url()).hash;
  const now = () => {
    const tab = page.context().pages().find((other) => other !== page);
    return { tab: tab?.url().startsWith('https:') ? tab.url() : null, here: new URL(page.url()).hash };
  };
  await page.keyboard.press('Enter');
  await soon('what Enter opens', () => now().tab || now().here !== before);
  return now();
}

const TESTS = {
  'row: Enter on Visit opens the site, not the row': async (page) => {
    await open(page, '#sites', '.site-row[data-id]');
    await tabTo(page, '.site-row[data-id="market"]', '.site-open');
    assert.deepEqual(await enter(page), { tab: `${BOX}/sites/market/`, here: '#sites' });
  },

  'row: Enter on Open Studio opens the Studio, not the row': async (page) => {
    await open(page, '#fleet', '.fleet-row[data-id]');
    await tabTo(page, '.fleet-row[data-id="box"]', '.fleet-open-studio');
    assert.deepEqual(await enter(page), { tab: `${BOX}/studio`, here: '#fleet' });
  },

  'row: Enter on the row itself opens the row': async (page) => {
    await open(page, '#sites', '.site-row[data-id]');
    await page.locator('.site-row[data-id="market"]').focus();
    assert.deepEqual(await enter(page), { tab: null, here: '#site/market' });
  },

  // Opened on one site and closed before the repositories came, then opened on
  // the next site. The first answer comes last.
  'dialog: a repository is saved on the site the dialog was opened for': async (page, api) => {
    const dialogOf = async (id) => {
      await page.locator(`.site-row[data-id="${id}"] .site-name`).click();
      await page.locator('#site-body .site-title').filter({ hasText: `${id}.example.test` }).waitFor();
      const before = api.repoReads.length;
      await page.locator('#site-github').click();
      await soon('the question for repositories', () => api.repoReads.length === before + 1);
    };
    await open(page, '#sites', '.site-row[data-id]');
    await dialogOf('harbour');
    await page.keyboard.press('Escape');
    await page.locator('#modal-root').waitFor({ state: 'hidden' });
    await page.goBack();
    await dialogOf('market');

    const [first, second] = api.repoReads;
    second();
    await page.locator('#github-repo').waitFor();
    first();
    await readAll(page);

    const branch = await page.locator('#github-branch').inputValue();
    await page.locator('#github-repo').selectOption('example/market');
    await page.locator('#github-connect-go').click();
    await page.locator('#modal-root').waitFor({ state: 'hidden' });
    assert.deepEqual({ branch, saved: api.saved },
      { branch: 'release', saved: [{ site: 'market', repo: 'example/market', branch: 'release' }] });
    await page.locator('#site-body').getByText('example/market@release').first().waitFor();
  }
};

const wanted = Object.entries(TESTS).filter(([name]) => name.includes(process.argv[2] ?? ''));
assert.ok(wanted.length > 0, `no test has "${process.argv[2]}" in its name`);
const browser = await startChrome();
let failed = 0;
for (const [name, run] of wanted) {
  const context = await browser.newContext({ viewport: { width: 1500, height: 1200 }, locale: 'en-GB' });
  context.setDefaultTimeout(15_000);
  const api = standIn();
  const broken = [];
  try {
    await serve(context, api);
    const page = await context.newPage();
    page.on('pageerror', (e) => broken.push(e.message));
    await run(page, api);
    console.log(`ok - ${name}`);
  } catch (e) {
    failed += 1;
    console.log(`not ok - ${name}\n${e.message}\nerrors on the page: ${JSON.stringify(broken)}`);
  }
  // An answer still on its way must not end the run when its page is gone.
  await context.unrouteAll({ behavior: 'ignoreErrors' });
  await context.close();
}
await browser.close();
console.log(`${wanted.length - failed} of ${wanted.length} passed`);
process.exit(failed ? 1 : 0);
