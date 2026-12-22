// paste-markdown.js — Markdown pasted as plain text into a field, read as far as the field goes.
//
// A block or mark the field's vocabulary does not hold is not read: its characters stay as they were
// pasted, one paragraph for each line. (A heading level or list kind the field lacks beside one it has
// is still read, and paste-vocabulary.js gives it the nearest.)
import { markdownToBlockSpans } from "../markdown.js";
import { mintId, SENTINEL_OPEN } from "../markdown/shared.js";
import { allowedBlockTypes, allowedInlineTypes, quoteTypeFor } from "./vocabulary.js";

export function markdownForField(text, vocab) {
  const source = text.replace(/\r\n?/g, "\n");
  const lines = source.split("\n");
  const inline = allowedInlineTypes(vocab);
  const held = allowedBlockTypes(vocab).add("paragraph");
  const { blocks, spans } = markdownToBlockSpans(source, (type) => inline.has(type));
  return blocks.flatMap((block, index) => {
    const [from, to] = spans[index];
    const type = block.type === "blockquote" ? quoteTypeFor(vocab) : block.type;
    // A whole block written as a comment (toMarkdown) is nobody's typing: paste-vocabulary.js fits it.
    if (held.has(type) || lines[from].trim().startsWith(SENTINEL_OPEN)) return [block];
    return lines.slice(from, to).filter((line) => line.trim())
      .map((line) => ({ id: mintId(), type: "paragraph", content: [{ type: "text", value: line }] }));
  });
}
