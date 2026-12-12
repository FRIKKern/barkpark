import { execFileSync } from "node:child_process";
import { once } from "node:events";
import { homedir } from "node:os";
import { join } from "node:path";
import { openChromeProcess } from "../../../../tooling/chrome/process.mjs";
import { DevtoolsSocket } from "./devtools-socket.mjs";
import { assertBrowserAllowed } from "./no-browser.mjs";

export const CHROME_VERSION = "148.0.7778.167";

export function defaultChromePath({ platform = process.platform, arch = process.arch, home = homedir() } = {}) {
  const root = join(home, ".cache", "puppeteer", "chrome-headless-shell");
  if (platform === "darwin" && arch === "arm64") return join(root, `mac_arm-${CHROME_VERSION}`, "chrome-headless-shell-mac-arm64", "chrome-headless-shell");
  if (platform === "darwin" && arch === "x64") return join(root, `mac-${CHROME_VERSION}`, "chrome-headless-shell-mac-x64", "chrome-headless-shell");
  if (platform === "linux" && arch === "x64") return join(root, `linux-${CHROME_VERSION}`, "chrome-headless-shell-linux64", "chrome-headless-shell");
  throw new Error(`chrome-headless-shell ${CHROME_VERSION} has no configured path for ${platform}/${arch}`);
}

export function resolveChrome(env = process.env) {
  // Even `--version` starts the browser binary, so the guard comes first.
  assertBrowserAllowed();
  const path = env.CHROME_HEADLESS_SHELL || defaultChromePath();
  let words;
  try {
    words = execFileSync(path, ["--version"], { encoding: "utf8" }).trim();
  } catch (error) {
    throw new Error(`chrome-headless-shell ${CHROME_VERSION} is required at ${path}: ${error.message.split("\n")[0]}`);
  }
  if (!words.endsWith(` ${CHROME_VERSION}`)) throw new Error(`chrome-headless-shell must be ${CHROME_VERSION}, got ${JSON.stringify(words)} from ${path}`);
  return { path, version: CHROME_VERSION, words };
}

class Cdp {
  constructor(socket) {
    this.socket = socket;
    this.next = 1;
    this.pending = new Map();
    socket.addEventListener("message", ({ data }) => {
      const message = JSON.parse(String(data));
      if (!message.id) return;
      const pending = this.pending.get(message.id);
      if (!pending) return;
      this.pending.delete(message.id);
      clearTimeout(pending.timer);
      if (message.error) pending.reject(new Error(`${pending.method}: ${message.error.message}`));
      else pending.resolve(message.result);
    });
    const disconnected = () => {
      for (const { reject, method, timer } of this.pending.values()) {
        clearTimeout(timer);
        reject(new Error(`Chrome disconnected during ${method}`));
      }
      this.pending.clear();
    };
    socket.addEventListener("close", disconnected);
    socket.addEventListener("error", disconnected);
  }

  send(method, params = {}) {
    const id = this.next++;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(`Chrome did not answer ${method} within 30 seconds`));
      }, 30_000);
      this.pending.set(id, { method, resolve, reject, timer });
      try {
        this.socket.send(JSON.stringify({ id, method, params }));
      } catch (error) {
        clearTimeout(timer);
        this.pending.delete(id);
        reject(error);
      }
    });
  }

  close() {
    this.socket.close();
  }
}

async function devtoolsUrl({ child, exited }, signal) {
  let words = "";
  const url = new Promise((resolve, reject) => {
    signal.addEventListener("abort", () => reject(signal.reason), { once: true });
    child.stderr.on("data", (chunk) => {
      words += chunk;
      const match = words.match(/DevTools listening on (ws:\/\/[^\s]+)/);
      if (match) resolve(match[1]);
      words = words.slice(-4096);
    });
  });
  const stopped = exited.then(({ error, code, signal }) => {
    throw error ?? new Error(`chrome-headless-shell exited before startup (${signal ?? code})`);
  });
  return await Promise.race([url, stopped]);
}

export async function launchChrome({ chrome = resolveChrome() } = {}) {
  assertBrowserAllowed();
  const browser = openChromeProcess(chrome.path, [
    "--headless",
    "--remote-debugging-port=0",
    "--disable-background-networking",
    "--disable-component-update",
    "--disable-default-apps",
    "--disable-extensions",
    "--disable-sync",
    "--metrics-recording-only",
    "--no-first-run",
    "--no-default-browser-check",
    "about:blank",
  ], ["ignore", "ignore", "pipe"]);
  let socket;
  const close = async () => {
    try { socket?.close(); } finally { await browser.close(); }
  };
  // The launch limit (≤ 15 s): past it the error names the step and close() kills the group.
  const signal = AbortSignal.timeout(10_000);
  let step = "DevTools endpoint";
  try {
    const endpoint = new URL(await devtoolsUrl(browser, signal));
    step = "target creation";
    const created = await fetch(`http://${endpoint.host}/json/new?about:blank`, { method: "PUT", signal });
    if (!created.ok) throw new Error(`Chrome target creation failed: ${created.status}`);
    const target = await created.json();
    step = "target WebSocket";
    // Node 20 needs the local WebSocket client.
    socket = new DevtoolsSocket(target.webSocketDebuggerUrl);
    await Promise.race([
      once(socket, "open", { signal }),
      once(socket, "error", { signal }).then(() => { throw new Error("Chrome target WebSocket failed"); }),
    ]);
    const cdp = new Cdp(socket);
    await Promise.all([cdp.send("Page.enable"), cdp.send("Runtime.enable")]);
    return { chrome, cdp, close };
  } catch (failure) {
    const timedOut = signal.aborted && (failure === signal.reason || failure?.cause === signal.reason);
    const error = timedOut ? new Error(`chrome-headless-shell timed out at launch after 10 s (${step})`, { cause: failure }) : failure;
    try { await close(); } catch (cleanup) {
      throw new AggregateError([error, cleanup], error.message, { cause: error });
    }
    throw error;
  }
}

export async function evaluate(cdp, expression, { awaitPromise = true, returnByValue = true } = {}) {
  const { result, exceptionDetails } = await cdp.send("Runtime.evaluate", { expression, awaitPromise, returnByValue });
  if (exceptionDetails) throw new Error(exceptionDetails.exception?.description || exceptionDetails.text);
  return result.value;
}

export async function waitFor(cdp, expression, { timeout = 15_000, interval = 50 } = {}) {
  const start = Date.now();
  while (Date.now() - start < timeout) {
    if (await evaluate(cdp, expression)) return;
    await new Promise((resolve) => setTimeout(resolve, interval));
  }
  throw new Error(`browser condition timed out: ${expression}`);
}

export async function navigate(cdp, url) {
  const token = `nav-${Date.now()}-${Math.random()}`;
  await evaluate(cdp, `window.__hostsNavigationToken = ${JSON.stringify(token)}`);
  const { errorText } = await cdp.send("Page.navigate", { url });
  if (errorText) throw new Error(`navigation failed: ${errorText}`);
  await waitFor(cdp, `window.__hostsNavigationToken !== ${JSON.stringify(token)} && document.readyState === 'complete' && Boolean(window.testingGround?.state?.canvases?.[0]?._editor)`);
}
