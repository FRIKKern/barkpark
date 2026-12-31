// Resolve the hook's dependencies in the starter's install-free Node suite.
export function resolve(name, context, next) {
  if (["react", "phoenix", "@/lib/find", "@/lib/find-shape", "@/lib/config", "@/lib/search-limits"].includes(name))
    return { url: import.meta.url, shortCircuit: true };
  return next(name, context);
}

export const DOC_TYPES = [], DATASET = "trees", WS_SCOPE = "demo", MAX_HITS = 100;
export const shapeFindResponse = (reply) => reply;
export const useState = (value) => [value, () => {}];
export const useRef = (current) => ({ current });
export const useCallback = (fn) => fn;
export let unmount;
export function useEffect(mount) { unmount = mount(); }

// Each push records Phoenix's callbacks so tests can deliver replies in any order.
export const pushes = [];
export class Socket {
  connect() {}
  disconnect() {}
  channel() { return this; }
  leave() {}
  join() { return this; }
  receive(event, fn) {
    if (event === "ok") fn();
    return this;
  }
  push() {
    const reply = { receive(event, fn) { this[event] = fn; return this; } };
    pushes.push(reply);
    return reply;
  }
}
