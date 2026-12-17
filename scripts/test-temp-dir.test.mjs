import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync } from 'node:fs';
import { test } from 'node:test';

const helper = new URL('./test-temp-dir.mjs', import.meta.url).href;

// Reproduce the retired Cloud wrapTmp fixture, including a write before failure.
for (const [mode, status] of [['success', 0], ['failure', 'nonzero'], ['SIGINT', null], ['SIGTERM', null]]) {
  test(`fixture cleanup on ${mode}`, () => {
    const child = spawnSync(process.execPath, ['--input-type=module', '-e', `
      import { testTempDir } from '${helper}';
      import { writeFileSync } from 'node:fs';
      import { join } from 'node:path';
      const dir = testTempDir('bp-wrapparity-');
      writeFileSync(join(dir, 'test.css'), 'body {}');
      console.log(dir);
      const mode = '${mode}';
      if (mode === 'failure') throw new Error('fixture failure');
      if (mode.startsWith('SIG')) {
        setInterval(() => {}, 1000);
        process.kill(process.pid, mode);
      }
    `], { encoding: 'utf8', timeout: 5000 });
    assert.ifError(child.error);
    const dir = child.stdout.split('\n')[0];
    assert.match(dir, /bp-wrapparity-/);
    if (status === 'nonzero') {
      assert.ok(child.status > 0);
      assert.match(child.stderr, /fixture failure/);
    } else {
      assert.equal(child.status, status, child.stderr);
    }
    if (status === null) assert.equal(child.signal, mode);
    assert.equal(existsSync(dir), false, dir);
  });
}
