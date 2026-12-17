// Test files run in isolated Node processes. A signal can bypass node:test's
// after hooks, so keep the outstanding paths available to synchronous teardown.
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { after, afterEach } from 'node:test';

const pending = new Set();

function cleanup() {
  for (const dir of pending) {
    rmSync(dir, { recursive: true, force: true, maxRetries: 3 });
    pending.delete(dir);
  }
}

// Synchronous subprocesses can otherwise starve pending signal callbacks.
afterEach(() => new Promise(resolve => setImmediate(resolve)));
after(cleanup);
process.once('exit', cleanup);
process.once('uncaughtExceptionMonitor', cleanup);
for (const signal of ['SIGINT', 'SIGTERM']) {
  process.once(signal, () => {
    cleanup();
    process.kill(process.pid, signal);
  });
}

export function testTempDir(prefix) {
  const dir = mkdtempSync(join(tmpdir(), prefix));
  pending.add(dir);
  return dir;
}
