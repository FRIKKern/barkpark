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

// The patch for words written in a block. They are stored under `content`, and a patch
// only lays its keys over what is stored: an old `text` left there would be shown to
// readers again when the words are cleared, so it is emptied when `content` is written.
export function wordsPatch(content, stored) {
  return textRuns(stored?.text) ? { content, text: "" } : { content };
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
