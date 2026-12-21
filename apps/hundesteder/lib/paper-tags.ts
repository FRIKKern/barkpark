/**
 * Reads the `tags` array of a document. Ported from `web/lib/paper-tags.ts`:
 * this app is its own pnpm workspace and cannot import from `web/`.
 *
 * Tags come as flat strings, as weighted objects `{ tag, strength, rationale }`,
 * or as a mix of both in one array. Filtering on `typeof t === "string"` would
 * silently drop every weighted tag, so read tags through this function.
 */

/**
 * A single entry as it may appear on `content.tags`:
 *   - a flat legacy string (`"search"`), or
 *   - a weighted object (`{ tag: "search", strength: 90, rationale: "…" }`).
 * This app reads only the `tag` name.
 */
export type PaperTag =
  | string
  | { tag?: string; strength?: number; rationale?: string };

/**
 * Normalise a `tags` array (flat strings, weighted objects, or a mix) into a
 * clean list of unique, non-empty tag NAMES, preserving first-seen order.
 *
 *   - flat string        → the string itself
 *   - weighted object    → its `tag` name
 *   - anything else       → dropped (null, numbers, `{}` with no `tag`, blanks)
 *
 * Whitespace is trimmed; empty/duplicate names are dropped. Returns `[]` for
 * `undefined`, `null`, or any non-array input, so callers never guard the shape.
 */
export function paperTags(
  tags: readonly PaperTag[] | undefined | null,
): string[] {
  if (!Array.isArray(tags)) return [];

  const seen = new Set<string>();
  const names: string[] = [];

  for (const entry of tags) {
    let name: unknown;
    if (typeof entry === "string") {
      name = entry;
    } else if (entry && typeof entry === "object") {
      name = (entry as { tag?: unknown }).tag;
    }
    if (typeof name !== "string") continue;

    const trimmed = name.trim();
    if (trimmed.length === 0 || seen.has(trimmed)) continue;

    seen.add(trimmed);
    names.push(trimmed);
  }

  return names;
}
