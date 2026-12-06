// Live values, by control id: what each live control holds now, so it survives being scrolled out
// of view (a tui part not drawn in a frame starts over) and a switch of skin or part.
export const store: Record<string, unknown> = {}
export function get<T>(id: string, initial: T): T {
  if (!(id in store)) store[id] = initial
  return store[id] as T
}
export function set(id: string, value: unknown) {
  store[id] = value
}
export function resetStore() {
  for (const k of Object.keys(store)) delete store[k]
}
