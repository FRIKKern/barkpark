// The words the reader shows for a prose block, taken by the reader's own fallbacks,
// so source mode can tell when a Markdown line would show other words than the page.
//
//   readerInline(block)        -> the inline runs the reader shows, or null for a
//                                 block that is not prose
//   readerInlineKey(block)     -> the key those runs come from ("content" or "text"),
//                                 or null
//   readerInlineDiffers(block) -> true when the reader takes those words from another
//                                 key than the one the block's Markdown line carries
//
// The reader's fallbacks, each mirrored here:
//   paragraph, blockquote  compose.ex paragraph_inline/1: `content` when a non-empty
//                          list, else `text` when a non-empty string, else nothing
//                          (compose.ex's compose_block "blockquote" reads through it)
//   heading                compose.ex compose_block "heading": `content` when a
//                          non-empty list, else `text`
//   callout                slots.ex callout_head_inline/1: its first line, `content`
//                          when a non-empty list, else `text`; its body slot follows
//                          as blocks (markdown/callout-words.js) and is not read here
// The Markdown line carries `text` for a heading and `content` for the rest
// (serialize.js), so a paragraph, quote or callout showing `text`, and a heading
// showing `content`, differ.

const LINE_KEY = { paragraph: "content", blockquote: "content", callout: "content", heading: "text" };

function filled(value) {
  return Array.isArray(value) && value.length > 0;
}

function textRuns(text) {
  return typeof text === "string" && text !== "" ? [{ type: "text", value: text }] : null;
}

// THE RULE for an ingress, pullquote, blockquote and callout (and a paragraph): the
// words are `content` when it is a list with something in it, else `text`. The editor
// shows them by it (roleBlockToNode, calloutBlockToNode), so what a reader sees is what
// Studio shows.
export function contentElseText(block) {
  if (filled(block?.content)) return ["content", block.content];
  const runs = textRuns(block?.text);
  return runs ? ["text", runs] : [null, []];
}

// What the editor shows. Where the reader finds no words, a `content` that is plain text
// is still shown, so it is there to be seen and saved.
export function shownInline(block) {
  const [key, runs] = contentElseText(block);
  return key === null ? block?.content || [] : runs;
}

const wordsOf = (runs) => (Array.isArray(runs) ? runs.map((run) => (typeof run === "string" ? run
  : Array.isArray(run?.children) ? wordsOf(run.children) : typeof run?.value === "string" ? run.value : "")).join("") : "");

// The words a block stores and nobody sees: an older `text` beside the `content` that is shown, or a plain-text
// `content` beside the `text` that is shown. Null when there are none, or they are the same words.
export function unseenWords(block) {
  const [key, runs] = contentElseText(block);
  const other = key === "content" ? block.text : key === "text" ? block.content : null;
  return typeof other === "string" && other.trim() !== "" && other.trim() !== wordsOf(runs).trim() ? other : null;
}

// What the editor remembers of a block's `text` (the node's bpStoredText), through every save: null when the block
// stores none, the unseen words when it has them, else "" (its words are the ones shown, so they go with those).
export function rememberedText(block) {
  return unseenWords(block) ?? (typeof block?.text === "string" ? "" : null);
}

// How a block's words are stored: under `content`, with what is remembered under `text`. A `text` left out would stay
// as it was in the store, and be shown to readers again when the block is cleared. An emptied `content` beside unseen
// words keeps one empty run, or the reader would take them instead of the empty block the editor shows.
export function storedWords(content, remembered = null) {
  if (remembered == null) return { content };
  if (remembered === "" || remembered.trim() === wordsOf(content).trim()) return { content, text: "" };
  return { content: content.length ? content : [{ type: "text", value: "" }], text: remembered };
}

// The block as the editor's own copy holds it after a save. Two copies of one block are compared in this shape, so
// words stored under `text` and the same words under `content` are no change by somebody else.
export function asSaved(block) {
  const known = ["ingress", "pullquote", "blockquote", "callout"].includes(block?.type) && typeof block.text === "string";
  const [key, runs] = known ? contentElseText(block) : [null];
  return key ? { ...block, ...storedWords(runs, rememberedText(block)) } : block;
}

// A block turned into another kind (`fields`, without what `was` stored) keeps the unseen words where the new kind
// can hold them: beside the `content` of a paragraph, heading, ingress, pullquote or blockquote.
export function withUnseenWords(fields, type, was) {
  const unseen = unseenWords(was);
  const content = fields.content ?? (type === "heading" ? textRuns(fields.text) : null);
  return unseen && content ? { ...fields, ...storedWords(content, unseen) } : fields;
}

// [key, runs]: the key the reader takes the words from and the runs it shows.
function readerSource(block) {
  if (block.type === "heading") {
    if (filled(block.content)) return ["content", block.content];
    const text = block.text == null ? "" : typeof block.text === "object" ? "" : String(block.text);
    return ["text", [{ type: "text", value: text }]];
  }
  return contentElseText(block);
}

export function readerInline(block) {
  if (!block || !LINE_KEY[block.type]) return null;
  return readerSource(block)[1];
}

export function readerInlineKey(block) {
  if (!block || !LINE_KEY[block.type]) return null;
  return readerSource(block)[0];
}

export function readerInlineDiffers(block) {
  if (!block || !LINE_KEY[block.type]) return false;
  const [key] = readerSource(block);
  return key !== null && key !== LINE_KEY[block.type];
}
