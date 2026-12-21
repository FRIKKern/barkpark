// The no-browser guard for Vitest browser mode (owner rule 2026-12-11).
// Runs first in @barkpark/nextjs's `test`, next to its node and browser projects. No test here starts
// a browser: the provider below is a stand-in whose factory only counts calls.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { setTimeout as delay } from 'node:timers/promises'
import { fileURLToPath } from 'node:url'
import { playwright } from '@vitest/browser-playwright'
import { createVitest } from 'vitest/node'
import { NO_BROWSER_MARKERS, assertBrowserAllowed } from './no-browser.mjs'
import { guardBrowserProvider } from './vitest-browser.mjs'

const JS = fileURLToPath(new URL('../', import.meta.url))

function tempDir(t, prefix) {
  const dir = mkdtempSync(join(tmpdir(), prefix))
  t.after(() => removeTempDir(dir))
  return dir
}

async function removeTempDir(dir, remove = rmSync) {
  // Vitest can still write to node_modules/.vite while teardown removes it.
  for (let retries = 0; ; retries++) {
    try {
      return remove(dir, { recursive: true, force: true })
    } catch (error) {
      if (retries >= 10 || !['ENOTEMPTY', 'EBUSY', 'EPERM'].includes(error.code)) throw error
      await delay(100)
    }
  }
}

test('temp directory cleanup retries a transient ENOTEMPTY and removes the directory', async (t) => {
  const dir = tempDir(t, 'no-browser-vitest-')
  writeFileSync(join(dir, 'cache'), '')
  let attempts = 0
  await removeTempDir(dir, (path, options) => {
    attempts++
    if (attempts === 1) throw Object.assign(new Error('directory not empty'), { code: 'ENOTEMPTY' })
    rmSync(path, options)
  })
  assert.equal(attempts, 2)
  assert.equal(existsSync(dir), false)
})

test('temp directory cleanup surfaces unrelated errors immediately', async () => {
  const error = Object.assign(new Error('I/O error'), { code: 'EIO' })
  let attempts = 0
  const fail = () => {
    attempts++
    throw error
  }
  await assert.rejects(removeTempDir('unused', fail), error)
  assert.equal(attempts, 1)
})

function refusal(marker) {
  return (error) => {
    assert.equal(error.code, 'FLEET_NO_BROWSER')
    assert.equal(error.marker, marker)
    assert.match(error.message, /mac-run\.sh mac-mini/)
    return true
  }
}

test('the machine-wide marker is checked first, then the home marker', () => {
  assert.equal(NO_BROWSER_MARKERS[0], '/Users/Shared/fleet/no-browser')
  assert.match(NO_BROWSER_MARKERS[1], /\/\.config\/fleet\/no-browser$/)
})

test('the guard refuses on either marker and returns when neither exists', (t) => {
  const dir = tempDir(t, 'no-browser-vitest-')
  const [machine, home] = [join(dir, 'shared'), join(dir, 'home')]
  assert.equal(assertBrowserAllowed([machine, home]), undefined)
  writeFileSync(home, '')
  assert.throws(() => assertBrowserAllowed([machine, home]), refusal(home))
  writeFileSync(machine, '')
  assert.throws(() => assertBrowserAllowed([machine, home]), (error) => {
    assert.ok(refusal(machine)(error))
    assert.ok(error.message.includes(machine))
    return true
  })
})

// A real `playwright()` provider whose factory counts instead of launching.
function standIn() {
  const calls = []
  const provider = {
    ...playwright(),
    providerFactory(project) {
      calls.push(project)
      throw new Error('stand-in: this test starts no browser')
    },
  }
  return { calls, provider }
}

test('guardBrowserProvider refuses before the inner factory and keeps the rest', (t) => {
  const marker = join(tempDir(t, 'no-browser-vitest-'), 'no-browser')
  const { calls, provider } = standIn()
  const guarded = guardBrowserProvider(provider, [marker])
  assert.equal(guarded.name, 'playwright')
  assert.equal(guarded.serverFactory, provider.serverFactory)
  assert.throws(() => guarded.providerFactory('project'), /stand-in/)
  assert.deepEqual(calls, ['project'])
  writeFileSync(marker, '')
  assert.throws(() => guarded.providerFactory('project'), refusal(marker))
  assert.equal(calls.length, 1, 'the inner factory must not run on a marked machine')
})

// One real Vitest run with a node project and a browser project side by side.
async function runPair(t, { marked }) {
  const root = tempDir(t, 'no-browser-vitest-run-')
  const marker = join(root, 'no-browser')
  if (marked) writeFileSync(marker, '')
  writeFileSync(join(root, 'plain.node.test.js'), "test('node', () => expect(1).toBe(1))\n")
  writeFileSync(join(root, 'page.browser.test.js'), "test('page', () => expect(1).toBe(1))\n")
  const { calls, provider } = standIn()
  const browser = {
    enabled: true,
    headless: true,
    provider: guardBrowserProvider(provider, [marker]),
    instances: [{ browser: 'chromium' }],
    api: { port: 0 },
  }
  const vitest = await createVitest('test', {
    root,
    config: false,
    watch: false,
    reporters: [{}],
    projects: [
      { test: { name: 'node', globals: true, include: ['*.node.test.js'] } },
      { test: { name: 'browser', globals: true, include: ['*.browser.test.js'], browser } },
    ],
  }, { logLevel: 'silent' })
  try {
    await vitest.start()
    const passed = vitest.state.getFiles().filter((file) => file.result?.state === 'pass')
    return {
      calls: calls.length,
      errors: vitest.state.getUnhandledErrors(),
      passed: passed.map((file) => file.name),
    }
  } finally {
    await vitest.close()
    process.exitCode = undefined // Vitest marks the process failed on the refusal this test expects.
  }
}

test('marked: the browser project refuses before its provider exists, the node project runs', async (t) => {
  const run = await runPair(t, { marked: true })
  assert.equal(run.calls, 0, 'the browser provider must not be created')
  assert.deepEqual(run.passed, ['plain.node.test.js'])
  assert.equal(run.errors.length, 1)
  assert.equal(run.errors[0].code, 'FLEET_NO_BROWSER')
  assert.match(run.errors[0].message, /mac-run\.sh/)
})

test('unmarked: Vitest reaches the browser provider as before', async (t) => {
  const run = await runPair(t, { marked: false })
  assert.equal(run.calls, 1, 'Vitest must ask the provider for a browser')
  assert.deepEqual(run.passed, ['plain.node.test.js'])
  assert.match(String(run.errors[0]?.message), /stand-in/)
})

// Every Vitest config that uses the Playwright provider goes through the guard,
// so a new browser project cannot start Chromium around it.
test('every Vitest browser config wraps its provider in guardBrowserProvider', () => {
  const files = execFileSync('git', ['ls-files', '--', '*vitest*.ts', '*vitest*.mts'], {
    cwd: JS,
    encoding: 'utf8',
  })
    .split('\n')
    .filter(Boolean)
  const browserConfigs = files.filter((file) =>
    /\bplaywright\(/.test(readFileSync(join(JS, file), 'utf8')),
  )
  assert.ok(browserConfigs.length >= 5, `found only ${browserConfigs.length} browser config(s)`)
  const unguarded = browserConfigs.filter((file) => {
    const text = readFileSync(join(JS, file), 'utf8')
    return text.match(/\bplaywright\(/g).length !== text.match(/guardBrowserProvider\(playwright\(/g)?.length
  })
  assert.deepEqual(unguarded, [])
})
