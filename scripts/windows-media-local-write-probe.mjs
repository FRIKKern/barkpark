// Only the hosted runner's disposable cluster, synthetic uploads and journals.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash, randomBytes, randomUUID } from 'node:crypto';
import fs from 'node:fs';
import { createServer } from 'node:net';
import path from 'node:path';

assert.equal(process.platform, 'win32');
assert.equal(process.arch, 'x64');
assert.equal(process.env.RUNNER_ENVIRONMENT, 'github-hosted');
const root = path.join(process.env.RUNNER_TEMP, 'c109').replace(/^[a-z]:/, drive => drive.toUpperCase());
const data = path.join(root, 'pgdata');
const media = path.join(root, 'media');
const journals = path.join(root, 'journals');
const api = path.resolve('source/api');

function run(command, args, options = {}) {
  const result = spawnSync(command, args, { timeout: 120_000, stdio: 'ignore', ...options });
  if (result.error) throw result.error;
  assert.equal(result.status, 0, `${command} failed (${result.status ?? result.signal})`);
}

function start() {
  run('pg_ctl', ['-D', data, '-l', path.join(root, 'pg.log'), '-w', 'start']);
}

function stop() {
  if (!fs.existsSync(path.join(data, 'PG_VERSION'))) return;
  if (fs.existsSync(path.join(data, 'postmaster.pid'))) {
    run('pg_ctl', ['-D', data, '-m', 'fast', '-w', 'stop']);
  }
  const status = spawnSync('pg_ctl', ['-D', data, 'status'], { stdio: 'ignore', timeout: 15_000 });
  assert.equal(status.status, 3, 'Owned PostgreSQL cluster did not stop');
  console.log('Owned PostgreSQL cluster stopped');
}

async function init() {
  fs.mkdirSync(root);
  fs.mkdirSync(media);
  fs.mkdirSync(journals);
  const socket = createServer();
  await new Promise((resolve, reject) => socket.once('error', reject).listen(0, '127.0.0.1', resolve));
  const { port } = socket.address();
  await new Promise(resolve => socket.close(resolve));

  const password = randomBytes(32).toString('hex');
  const pwfile = path.join(root, 'initdb-password');
  fs.writeFileSync(pwfile, password, { flag: 'wx', mode: 0o600 });
  try {
    run('initdb', ['-D', data, '-U', 'postgres', '-E', 'UTF8', '--locale=C',
      '--auth=scram-sha-256', '--pwfile=' + pwfile]);
  } finally {
    fs.unlinkSync(pwfile);
  }
  fs.appendFileSync(path.join(data, 'postgresql.conf'), `\nlisten_addresses = '127.0.0.1'\nport = ${port}\n`);
  start();
  return {
    ...process.env, MIX_ENV: 'prod', MIX_BUILD_PATH: path.join(api, '_build', 'c109'),
    DATABASE_URL: `ecto://postgres:${password}@127.0.0.1:${port}/postgres`, POOL_SIZE: '6',
    PHX_HOST: '127.0.0.1', SECRET_KEY_BASE: randomBytes(64).toString('base64'),
    BARKPARK_KEK: randomBytes(32).toString('base64'), BARKPARK_CLOAK_KEY: randomBytes(32).toString('base64'),
    PREVIEW_JWT_SECRET: randomBytes(32).toString('hex'),
    BARKPARK_RELEASE_CAPTURE_HMAC_SECRET: randomBytes(32).toString('hex'),
    BARKPARK_PLUGINS: 'bulldocs,media', BARKPARK_MEDIA_DIR: media,
    BARKPARK_INDX_STATE_DIR: path.join(root, 'indx'), BARKPARK_BUNDLE_SPILL_DIR: path.join(root, 'bundles'),
    C109_ROOT: root, C109_JOURNALS: journals,
  };
}

// Keep raw VM output, keys, journals and database logs out of the job log.
function vm(env, phase) {
  console.log(`Starting ${phase}`);
  const receipt = path.join(root, phase + '-result.json');
  run('cmd.exe', ['/d', '/c', 'mix run --no-start ../../probe/scripts/windows-media-local-write-probe.exs'], {
    cwd: api, timeout: phase === 'setup' ? 1_200_000 : 120_000,
    env: { ...env, C109_PHASE: phase, C109_RECEIPT: receipt },
  });
  return JSON.parse(fs.readFileSync(receipt, 'utf8'));
}

// BigInt preserves the NTFS file index. Reopen every original after each phase.
function observe(key, original) {
  const file = path.join(media, key);
  const dir = fs.statSync(media, { bigint: true });
  const stat = fs.lstatSync(file, { bigint: true });
  assert.ok(stat.isFile() && stat.ino > 0n && dir.ino > 0n && stat.dev === dir.dev);
  assert.equal(stat.nlink, 1n);
  assert.equal(stat.size, BigInt(original.length));
  const bytes = fs.readFileSync(file);
  assert.ok(bytes.equals(original), 'Original bytes changed');
  return {
    root: { path: media, device: String(dir.dev), inode: String(dir.ino) },
    file: { bytes: bytes.length, sha256: createHash('sha256').update(bytes).digest('hex'),
      device: String(stat.dev), inode: String(stat.ino), links: Number(stat.nlink) },
  };
}

async function probe() {
  const env = await init();
  const originals = new Map();
  for (const name of ['target', 'refused', 'protected']) {
    const bytes = randomBytes(1024);
    originals.set(name, bytes);
    fs.writeFileSync(path.join(root, name + '.bin'), bytes);
  }
  const rows = vm(env, 'setup');
  console.log('Migrated fresh database and created three synthetic media assets');
  assert.deepEqual(rows.map(row => row.name), [...originals.keys()]);
  const fixtures = rows.map(({ name, rawRow }) => {
    const expectedKey = rawRow.object_key ?? rawRow.path;
    const { root, file } = observe(expectedKey, originals.get(name));
    return { name, rawRow, request: { version: 1, mediaId: rawRow.id, operationId: randomUUID(),
      expectedKey, root, file: { ...file, observedAt: new Date().toISOString() } } };
  });

  const passed = [];
  for (const phase of ['writer', 'commit', 'fence', 'resume', 'fence-resume', 'effect-failure']) {
    if (phase === 'resume') {
      stop();
      start();
    }
    const input = path.join(root, phase + '.json');
    fs.writeFileSync(input, JSON.stringify({ phase, fixtures }), { flag: 'wx' });
    const result = vm({ ...env, C105_PROOF_INPUT: input }, phase);
    assert.deepEqual(result, { total: 1, failures: 0, skipped: 0, excluded: 0 });
    for (const { name, request } of fixtures) {
      const { observedAt, ...file } = request.file;
      assert.deepEqual(observe(request.expectedKey, originals.get(name)), { root: request.root, file });
    }
    passed.push(phase);
    console.log(`${phase} passed, all three originals intact`);
  }
  assert.equal(passed.length, 6);
  const journalFiles = fs.readdirSync(journals).filter(name => name.endsWith('.dets'));
  assert.equal(journalFiles.length, 5, 'Expected five distinct admission journals');
  fs.appendFileSync(process.env.GITHUB_STEP_SUMMARY,
    `Windows x64 · ${process.env.C109_COMMIT} · 6 live tests passed, 0 skipped · ${passed.join(', ')}\n\nFive admission journals. The pending operation and all three synthetic originals survived PostgreSQL restart unchanged.\n`);
}

if (process.argv[2] === '--stop') {
  stop();
} else {
  await probe();
}
