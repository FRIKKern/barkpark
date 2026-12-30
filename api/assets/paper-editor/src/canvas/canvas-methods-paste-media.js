import { t } from "../i18n.js";
import { ONE_LINE, cannotStore, isList, isListItem } from "../portable-text-boundary.js";
import { paragraphAfterSelectedBlock } from "./block-boundary.js";
import { NO_IMAGES, clipboardPastePolicy } from "./clipboard-paste-policy.js";
import { copyFromClipboard, exactSliceFromClipboard } from "./clipboard-slice.js";
import { isFigureSingletonCanvas } from "./figure-context.js";
import { typingRulesOff } from "./host-switches.js";
import { prepareHTMLTablePaste, preparePastedHTML } from "./html-table-paste.js";
import { dropLostUploads, outOfStep } from "./image-upload.js";
import { lockedIndexMap, transactionVetoesLock } from "./locks.js";
import { markdownForField, markdownForPaper } from "./paste-markdown.js";
import { QUOTE_NAME, blocksNeedFitting, droppedNotice, fitBlocksToVocabulary, holdsMore, spreadList } from "./paste-vocabulary.js";
import { docToBlocks } from "./run-convert.js";
import { countsFromOne, plainNodes } from "./plain-paste.js";
import { NOTHING_HELD, beforeDrop, beforePaste, copiedLetters, leftOut, ownCopy, plainPasteKeys, readAloud, readAsMarkdown } from "./paste-says.js";
import { allowedBlockTypes, markAllowed, parseVocabulary } from "./vocabulary.js";
import { markdownWikilinksAsBrackets, wikilinkInputKey } from "./wikilink-input.js";
import { Fragment, DOMParser as PMDOMParser, Slice } from "@tiptap/pm/model";
import { Selection, TextSelection } from "@tiptap/pm/state";
import { liftListItem } from "@tiptap/pm/schema-list";
import { ReplaceAroundStep } from "@tiptap/pm/transform";

// The key that makes a drag copy instead of move, as prosemirror-view reads it.
const DRAG_COPY_KEY = typeof navigator !== "undefined" && /Mac|iPhone|iPad|iPod/.test(navigator.platform) ? "altKey" : "ctrlKey";

// Unwrap the marks `keep` refuses, everywhere under `fragment`; text stays.
function stripMarks(fragment, keep) {
  const nodes = [];
  fragment.forEach((node) => {
    if (node.isText) nodes.push(node.mark(node.marks.filter((m) => keep(m.type.name))));
    else nodes.push(node.copy(stripMarks(node.content, keep)));
  });
  return Fragment.fromArray(nodes);
}

function figurePastePlan(slice) {
  const direct = [];
  slice.content.forEach((node) => direct.push(node));
  if (direct.length > 0 && direct.every((node) => node.isText)) {
    return { native: true };
  }
  if (slice.content.childCount !== 1) return { blocked: true };
  const paragraph = slice.content.firstChild;
  if (paragraph.type.name !== "paragraph") return { blocked: true };

  let compatible = true;
  paragraph.content.forEach((node) => {
    if (!node.isText) compatible = false;
  });
  if (!compatible) return { blocked: true };
  return { inline: new Slice(Fragment.from(paragraph.content), 0, 0) };
}

// Pasted cells go in as lines of their own. In an empty (or wholly selected) paragraph the first cell
// fills it; at the edge of one they go beside it, so no empty line is left; a list's items hold one
// paragraph each, so there they go after the list.
function insertLines(state, lines) {
  const { $from, $to, empty } = state.selection;
  const first = $from.parentOffset === 0;
  const last = $to.parentOffset === $to.parent.content.size;
  const tr = state.tr;
  if ($from.depth === 1 && first && last && $from.sameParent($to)) return tr.replaceSelection(Slice.maxOpen(lines));
  if ($from.depth === 0 || ($from.depth === 1 && (!empty || (!first && !last)))) return tr.replaceSelection(new Slice(lines, 0, 0));
  if (!empty) tr.deleteSelection();
  const at = $from.depth === 1 && first ? $from.before(1) : tr.selection.$from.after(1);
  return caretBefore(tr.insert(at, lines), at + lines.size);
}

const caretBefore = (tr, at) => tr.setSelection(Selection.near(tr.doc.resolve(at), -1));

const sayRefused = (canvas, slice) => queueMicrotask(() => canvas._showHTMLPasteNotice(SPREAD.has(slice) ? ONE_LINE : t(NOTHING_HELD)));
// Pastes whose list items were taken apart: refused, they are refused for what they were.
const SPREAD = new WeakSet();
// Pastes that are nothing but ordinary text, or one block that is not, made into the lines the field holds of it.
const PLAIN = new WeakSet();
const oneBlock = (content) => content.childCount === 1 && !isList(content.firstChild) && content.firstChild.type.name !== "bpTable";
// Our own copies, by the content they are pasted as: what they held, and how many levels inside of its first block each
// began, and of its last block it ended (copyFromClipboard).
const COPIES = new WeakMap();
// What a slice was fitted from: ProseMirror has it fitted before it says which paste it is.
const CAME = new WeakMap();

// Lines in a table cell take the table apart. A field without ordinary text has no place for them beside it either.
function splitsTable(canvas, { doc, selection: { $from } }, tr) {
  const vocab = parseVocabulary(canvas.getAttribute("data-vocabulary"));
  return vocab !== null && !allowedBlockTypes(vocab).has("paragraph") && $from.node(1)?.type.name === "bpTable" && tr.doc.childCount > doc.childCount;
}

const ordinary = (slice) => (PLAIN.add(slice), slice);

const ONE_ITEM = { listItem: "bulletList", taskItem: "taskList" };

// Rows that lost the block they are rows of, as HTML that is no stamped copy may leave them.
const ROWS_OF = { bpStep: "bpSteps", bpTab: "bpTabs", bpColumn: "bpColumns", bpTableRow: "bpTable" };
function inTheirBlocks(nodes) {
  const out = [];
  for (const node of nodes) {
    const type = Object.hasOwn(ROWS_OF, node.type) ? ROWS_OF[node.type] : null;
    const last = out[out.length - 1];
    if (!type) out.push(node);
    else if (last?.type === type && !nodes.includes(last)) last.content.push(node);
    else out.push({ type, content: [node] });
  }
  return out;
}

// An item that a copy began below has no line of its own: it starts with the list inside of it, which would be read as
// its line. It gets an empty one, at every depth and wherever the list stands. An item that begins with anything else,
// as a quote from a web page, has that for its line.
const LISTS = new Set(["bulletList", "orderedList", "taskList"]);
const withLines = (nodes) => nodes.map((node) => {
  if (!Array.isArray(node.content)) return node;
  const content = withLines(node.content);
  const lineless = Object.hasOwn(ONE_ITEM, node.type) && (!content.length || LISTS.has(content[0].type));
  return { ...node, content: lineless ? [{ type: "paragraph" }, ...content] : content };
});

const namedPullquotes = (nodes) => nodes.reduce((sum, node) => sum + namedPullquotes(node.content ?? []) + (node.type === "pullquote" && node.attrs?.cite ? 1 : 0), 0);

const itemsAround = ($pos) => Array.from({ length: $pos.depth }, (_, i) => i + 1).filter((depth) => isListItem($pos.node(depth)));

// A list item, and a line that takes no breaks, such as a quote.
const holdsLess = ($pos) => itemsAround($pos).length > 0 || ($pos.parent.isTextblock && !["paragraph", "heading"].includes($pos.parent.type.name));
const inNarrow = ({ selection: { $from, $to } }) => holdsLess($from) || holdsLess($to);

// As ProseMirror pastes it: one whole node takes the selection's place.
function asItIs(state, { content, openStart, openEnd }) {
  const single = !openStart && !openEnd && content.childCount === 1;
  return single ? state.tr.replaceSelectionWith(content.firstChild) : state.tr.replaceSelection(new Slice(content, openStart, openEnd));
}

// All that content holds, in order and without spaces: the words, and each picture, divider or other leaf.
const holds = (content) => {
  const parts = [];
  content.descendants((node) => {
    if (node.isText) parts.push(node.text);
    else if (node.isLeaf && node.type.name !== "hardBreak") parts.push(typeof node.attrs.value === "string" ? node.attrs.value : `[${node.type.name}]`);
  });
  return parts.join("").replace(/\s+/g, "");
};

// `tr` put all of `content` in at `at` in `doc`.
const lands = (tr, doc, at, content) => holds(tr.doc) === holds(doc.slice(0, at).content) + holds(content) + holds(doc.slice(at).content);

// Where a paste goes. A list item holds one line and then lists, and a quote no line breaks, so what a paste
// would put in one besides that lands after it.
// All of the paste lands, in its order, or `tr` is answered, which is refused in words. So is a paste that is more
// than ordinary text (plain-paste.js) and more than one block: it is refused, as it always was.
function pasted(canvas, state, slice, tr = state.tr.replaceSelection(slice)) {
  // Every rule here refuses an edit in silence, but the one on what a list item stores.
  if (!cannotStore(tr.doc) && (!state.filterTransaction(tr) || splitsTable(canvas, state, tr))) {
    sayRefused(canvas, slice);
    return state.tr;
  }
  if (!inNarrow(state) || !cannotStore(tr.doc) || !PLAIN.has(slice)) return tr;
  const { $from, $to } = state.selection;
  const { content } = slice;
  // Out of the list, the rest of the last line would stand before the paste, in the list.
  if ($to.pos > $from.end(Math.max(1, (itemsAround($from)[0] ?? 0) - 1))) return tr;
  const after = state.selection.empty ? state.tr : state.tr.deleteSelection();
  const { doc, selection: { $from: $at } } = after;
  const at = $at.after(Math.max(1, (itemsAround($at)[0] ?? 0) - 1));
  const steps = after.steps.length;
  after.replace(at, at, new Slice(content, 0, 0));
  // Every rule for edits here, as ProseMirror asks them: the field, locked blocks, their order.
  if (!state.filterTransaction(after) || !lands(after, doc, at, content)) return tr;
  return caretBefore(after, after.mapping.slice(steps).map(at));
}

// The text of one pasted line with no formatting of its own, or null.
const plainLine = (nodes) => {
  const [node] = nodes;
  const lone = nodes.length === 1 && node.type.name === "paragraph" && node.childCount === 1 ? node.firstChild : null;
  return lone?.isText && !lone.marks.length ? lone.text : null;
};

// Such a line is part of the text it lands in: it takes the marks that wait for the next letter, else
// those of the text the caret, or the selection's start, stands in. Where a link or italic begins it is
// still outside.
function insertLine({ tr, schema, selection: { $from }, storedMarks }, line) {
  const marks = storedMarks || ($from.parentOffset ? $from.marks() : []);
  return tr.replaceSelectionWith(schema.text(line, marks), false);
}

// `text` as blocks and lines, or null where that is not for us. `written`: character for character, with no rule run on
// it: nothing in it becomes a mark, a list or a link to an address, and a lone line is part of the text it lands in.
function plainTransaction(canvas, state, text, written) {
  if (state.selection.$from.parent.type.spec.code) return null;
  const { schema } = state;
  const breakType = schema.nodes.hardBreak;
  const paragraph = schema.nodes.paragraph;
  if (!breakType || !paragraph) return null;
  // A soft break needs a block that may hold one (portable-text-boundary.js:
  // paragraphs and headings). Pasted into a quote or another role block, every
  // line becomes its own block instead, as before.
  const breakable = ["paragraph", "heading"].includes(state.selection.$from.parent.type.name);
  const normalized = text.replace(/\r\n?/g, "\n");
  const blocks = breakable ? normalized.split(/\n[ \t]*\n+/) : normalized.split(/\n+/);
  const nodes = [];
  for (const block of blocks) {
    const lines = block.split("\n");
    const inline = [];
    lines.forEach((line, i) => {
      if (i > 0) inline.push(breakType.create());
      if (line) inline.push(schema.text(line));
    });
    while (inline.length && inline[inline.length - 1].type === breakType) inline.pop();
    if (inline.length) nodes.push(paragraph.create(null, inline));
  }
  if (!nodes.length) return null;
  const line = written ? plainLine(nodes) : null;
  const tr = line === null ? pasted(canvas, state, ordinary(Slice.maxOpen(Fragment.from(nodes)))) : insertLine(state, line);
  if (written) tr.setMeta("preventAutolink", true);
  // [[Title]] becomes a link to its page all the same, but where the typing rules are off.
  return typingRulesOff(canvas) ? tr.setMeta(wikilinkInputKey, { add: [] }) : tr;
}

// The page as Paste as plain text (Shift) would leave it, and the maps of its steps, or null where that is refused.
// Nothing is changed or said.
function asWritten(canvas, state, text) {
  if (isFigureSingletonCanvas(canvas)) return null;
  const quiet = { getAttribute: (name) => canvas.getAttribute(name), _showHTMLPasteNotice() {} };
  const opened = paragraphAfterSelectedBlock(state);
  const from = opened ? state.apply(opened) : state;
  const tr = plainTransaction(quiet, from, text, true);
  return tr && !cannotStore(tr.doc) && from.filterTransaction(tr) ? { doc: tr.doc, maps: tr.mapping.maps } : null;
}

const holdsImages = (host) => {
  const vocab = parseVocabulary(host.getAttribute("data-vocabulary"));
  return !vocab || allowedBlockTypes(vocab).has("image");
};

export function _onPaste(view, _event, slice) {
    let refitted = false;
    const policy = this._editable ? clipboardPastePolicy(view, _event, slice, holdsImages(this)) : null;
    if (this._editable) {
      beforePaste(this, view, _event?.clipboardData, slice, !!policy?.plain, (state, text) => asWritten(this, state, text));
      if (policy?.blocked) {
        const said = `Nothing was pasted. ${policy.blocked}`;
        this._showHTMLPasteNotice(said === NOTHING_HELD ? t(NOTHING_HELD) : said);
        return true;
      }
      // The canvas's own clipboard: rebuild exactly what was copied, fitted to
      // this canvas's vocabulary like any paste (clipboard-slice.js).
      const exact = !policy?.plain && !isFigureSingletonCanvas(this) && exactSliceFromClipboard(view.state.schema, _event, view.state.doc);
      // A paste over a selected non-text block lands in a new paragraph after it
      // and never replaces the block (block-boundary.js). A picture file that is put in needs no paragraph: it is a block itself.
      const pictures = !exact && !policy?.plain && !isFigureSingletonCanvas(this) && this.constructor._imageFiles(_event?.clipboardData?.files).length > 0;
      const opened = pictures ? null : paragraphAfterSelectedBlock(view.state);
      if (opened) view.dispatch(opened);
      // Paste as plain text keeps Sanity's line rule too (see _pastePlainText).
      if (policy?.plain && !isFigureSingletonCanvas(this)) return this._pastePlainText(view, _event, true);
      if (exact) {
        this._clearHTMLPasteNotice(); // of the copy as HTML, which may hold less
        const held = copyFromClipboard(view.state.schema, _event);
        COPIES.set(exact.content, held);
        ownCopy(this, exact);
        if (parseVocabulary(this.getAttribute("data-vocabulary"))) copiedLetters(this, held?.nodes);
        const fitted = this._fitPastedSlice(exact);
        const tr = pasted(this, view.state, fitted, asItIs(view.state, fitted));
        view.dispatch(tr.scrollIntoView().setMeta("paste", true).setMeta("uiEvent", "paste"));
        return true;
      }
      // Our own copy that cannot be rebuilt (a table in a section): it still says where it began and ended.
      const came = CAME.get(slice);
      const copy = came && !isFigureSingletonCanvas(this) ? copyFromClipboard(view.state.schema, _event) : null;
      if (copy) {
        this._clearHTMLPasteNotice();
        COPIES.set(came.slice.content, copy);
        [this._pasteImagesLeftOut, this._pasteNotPlain] = [came.imagesLeftOut, came.notPlain];
        slice = this._fitPastedSlice(came.slice);
        copiedLetters(this, copy.nodes);
        refitted = true;
      }
      // A paper takes that copy as the HTML says, which does not say who a pullquote was by.
      if (!came && !isFigureSingletonCanvas(this) && parseVocabulary(this.getAttribute("data-vocabulary")) === null) {
        const names = namedPullquotes(copyFromClipboard(view.state.schema, _event)?.nodes ?? []);
        const { doc } = view.state;
        if (names) queueMicrotask(() => {
          const now = this._editor?.state.doc;
          const lost = now && now !== doc ? names - Math.max(0, namedPullquotes([now.toJSON()]) - namedPullquotes([doc.toJSON()])) : 0;
          if (lost <= 0) return;
          leftOut(this, Array(lost).fill(QUOTE_NAME));
          this._showHTMLPasteNotice(droppedNotice(Array(lost).fill(QUOTE_NAME)));
        });
      }
    }
    if (this._editable && !isFigureSingletonCanvas(this) && this._pasteImageFiles(view, _event, policy?.imageAlt)) return true;
    if (this._editable && !isFigureSingletonCanvas(this) && this._pasteHTMLTables(view, _event)) return true;
    if (this._editable && !isFigureSingletonCanvas(this) && this._pasteMarkdown(view, _event)) return true;
    if (this._editable && !isFigureSingletonCanvas(this) && this._pastePlainText(view, _event)) return true;
    if (!this._editable) return false;
    if (!isFigureSingletonCanvas(this)) {
      // ProseMirror pastes the rest, unless it is refused, or a list item or a quote would have to hold more than it can.
      const native = asItIs(view.state, slice);
      const tr = pasted(this, view.state, slice, native);
      if (tr === native && !refitted) return false;
      view.dispatch(tr.scrollIntoView().setMeta("paste", true).setMeta("uiEvent", "paste"));
      return true;
    }
    const plan = figurePastePlan(slice);
    if (plan.native) return false;
    if (plan.blocked) {
      this._showFigureConstraint(
        "A Figure keeps one content block. Paste one paragraph at a time; lists and blocks stay on the clipboard.",
      );
      return true;
    }
    view.dispatch(view.state.tr.replaceSelection(plan.inline).scrollIntoView());
    return true;
  }

// Lift the caret's item one level, by its own kind. An item in an item of the other kind
// (a checklist in a bulleted list) has no list command that keeps the outer item whole.
function liftItem(editor) {
  const { $from } = editor.state.selection;
  const item = $from.node(-1);
  if (!isListItem(item)) return editor.commands.liftListItem("listItem");
  const outer = $from.depth > 4 ? $from.node(-3) : null;
  if (!outer || !isListItem(outer)) return editor.commands.liftListItem(item.type.name);
  return (outer.type === item.type && editor.commands.liftListItem(item.type.name)) || splitOuterItem(editor);
}

// The caret's item becomes the outer item's next sibling and takes what stood below it along:
//   A [b, □, c]  ─►  A [b] · □ [c]        A keeps its words and its tick
function splitOuterItem(editor) {
  const { state, view } = editor;
  const { $from } = state.selection;
  const list = $from.node(-2);
  const outer = $from.node(-3);
  const start = $from.before(-1);
  const end = $from.after(-1);
  const first = $from.index(-2) === 0;
  const last = $from.index(-2) === list.childCount - 1;
  const rest = Fragment.from(list.copy());
  const slice = new Slice(Fragment.from([
    outer.copy(first ? Fragment.empty : rest),
    outer.type.create(null, last ? Fragment.empty : rest),
  ]), first ? 1 : 2, last ? 1 : 2);
  const tr = state.tr;
  const step = new ReplaceAroundStep(start - (first ? 1 : 0), end + (last ? 1 : 0), start + 1, end - 1, slice, first ? 2 : 3);
  if (tr.maybeStep(step).failed) return false;
  view.dispatch(tr);
  return true;
}

// Lift the caret's item out of every list it stands in. Only where that brings it to the top level.
function liftOutOfLists(editor) {
  for (let depth = editor.state.selection.$from.depth; depth > 1;) {
    if (!liftItem(editor)) break;
    const next = editor.state.selection.$from.depth;
    if (next >= depth) break;
    depth = next;
  }
}

// `nodes` below the list item $pos stands in, in a single change:
//   (A, B|, C)  ─►  (A, B|) · nodes · (C)
// One transaction, so one undo; null where $pos is in no list of the page's own.
function belowListItem(state, $pos, nodes) {
  // Between two items: below the upper one.
  if ($pos.nodeBefore && isListItem($pos.nodeBefore)) $pos = state.doc.resolve($pos.pos - 1);
  let depth = $pos.depth;
  while (depth > 1 && !isListItem($pos.node(depth))) depth -= 1;
  if (depth < 2) return null;
  const all = state.tr;
  // The lifts run on a copy without the page's plugins: a lock judges the whole, not the way there.
  const copy = {
    state: state.reconfigure({ plugins: [] }),
    view: { dispatch(tr) { tr.steps.forEach((step) => all.step(step)); copy.state = copy.state.apply(tr); } },
    commands: { liftListItem: (name) => liftListItem(state.schema.nodes[name])(copy.state, copy.view.dispatch) },
  };
  const line = copy.state.tr.insert($pos.after(depth), $pos.node(depth).type.createAndFill());
  copy.view.dispatch(line.setSelection(TextSelection.create(line.doc, $pos.after(depth) + 2)));
  liftOutOfLists(copy);
  const { $from } = copy.state.selection;
  return $from.depth === 1 ? all.replaceWith($from.before(), $from.after(), nodes) : null;
}

const PICTURE_BELOW = "A cell holds only text, so the picture is below the table.";
const PICTURES_BELOW = "A cell holds only text, so the pictures are below the table.";

// Says where a picture meant for a table's cell went: below the table, which may be off the screen. Gives what is to be
// called when one of them is through: the notice may cover the picture that says it failed, so it says that too.
function sayBelowTable(canvas, several) {
  const where = t(several ? PICTURES_BELOW : PICTURE_BELOW);
  const show = (message) => {
    canvas._showHTMLPasteNotice(message);
    return canvas.querySelector("[data-bp-paste-notice]");
  };
  let notice = show(where);
  if (canvas._paste) canvas._paste.where = where;
  return (key) => {
    const reason = canvas._findUploadNode(key)?.node.attrs.uploadError;
    if (reason && notice.isConnected) notice = show(`${where} ${t("Upload failed: %{reason}", { reason })}`);
  };
}

const LOCKED_BELOW = "The picture was not added. A block below is part of the document template and cannot move.";
const LOCKED_BELOW_MORE = "The pictures were not added. A block below is part of the document template and cannot move.";
const NOT_HERE = "The picture was not added. It cannot be placed here.";
const NOT_HERE_MORE = "The pictures were not added. They cannot be placed here.";

// Says why the page refused `count` pictures (`tr` would have put them in), and what else came with them: no words land
// beside a picture file, and of what was left out only these pictures are told of already.
// The list-item rule and the Figure's speak for themselves when they refuse: with older notices gone, the page is asked
// again to hear whether one of them did, and theirs is then the one.
export function sayNotAdded(canvas, state, tr, count) {
  canvas._clearFigureConstraint();
  canvas.querySelector("[data-bp-text-boundary]")?.remove();
  state.filterTransaction(tr);
  if (canvas.querySelector("[data-bp-text-boundary], [data-bp-figure-constraint]")) return;
  // A template block that `tr` would take the place of is not one below it.
  const after = lockedIndexMap(tr.doc);
  const locked = transactionVetoesLock(tr, state, canvas.getAttribute("data-locked-tail") === "true")
    && [...lockedIndexMap(state.doc).keys()].every((id) => after.has(id));
  const why = !holdsImages(canvas) ? t(NO_IMAGES.blocked)
    : locked ? t(count > 1 ? LOCKED_BELOW_MORE : LOCKED_BELOW) : t(count > 1 ? NOT_HERE_MORE : NOT_HERE);
  const { came = "", names = [] } = canvas._paste ?? {};
  const others = names.filter((name) => name !== "an image" || count-- <= 0);
  canvas._showHTMLPasteNotice([why, came.trim() && t("Some of the text was left out."), droppedNotice(others, false)].filter(Boolean).join(" "));
}

export function _insertImageFiles(view, files, atPos, imageAlt = null) {
    const { state } = view;
    const imageType = state.schema.nodes.bpImage;
    if (!imageType) return;
    // A selected block stays: the picture goes after it.
    const { $from, $to, node: selected } = state.selection;
    const $pos = atPos != null ? state.doc.resolve(atPos) : selected ? $to : $from;
    const inTable = Array.from({ length: $pos.depth }, (_, at) => $pos.node(at + 1).type.name).includes("bpTable");
    // Insert after the block the position sits in (top-level), never inside it.
    const insertAt = $pos.depth >= 1 ? $pos.after(1) : $pos.pos;
    // In a list: below the item, not below the whole list. A list that may not be split stays whole.
    // Words marked over several items: below the last one, so that the picture is not marked with them.
    const $item = atPos == null && $to.node(1) === $pos.node(1) ? $to : $pos;
    const place = (images) => {
      const inList = isList($pos.node(1) ?? state.doc) ? belowListItem(state, $item, images) : null;
      return inList && state.filterTransaction(inList) ? inList : state.tr.insert(insertAt, images);
    };
    const nodes = files.map((file) => {
      const key = "up-" + (++this._uploadSeq) + "-" + Date.now().toString(36);
      const alt = imageAlt ?? String(file.name || "image").replace(/\.[a-z0-9]+$/i, "");
      let previewUrl = null;
      try { previewUrl = URL.createObjectURL(file); } catch (_) {}
      return { key, file, node: imageType.create({ bpId: null, bpType: "image", src: null, alt, uploadFileAlt: imageAlt == null ? alt : null, uploading: true, previewUrl, uploadKey: key }) };
    });
    const tr = place(nodes.map((n) => n.node));
    // Dropped in a cell, the page stays at that cell: the cursor may be far from it.
    view.dispatch(inTable && atPos != null ? tr : tr.scrollIntoView());
    if (view.state.doc === state.doc) { // refused: nothing is sent, and no preview is left behind
      for (const { node: { attrs: { previewUrl } } } of nodes) if (previewUrl) URL.revokeObjectURL(previewUrl);
      return sayNotAdded(this, state, tr, files.length);
    }
    const through = inTable ? sayBelowTable(this, nodes.length > 1) : null;
    for (const n of nodes) {
      const sent = this._uploadImage(n.key, n.file, n.node.attrs.previewUrl);
      if (through) void sent.then(() => through(n.key));
    }
  }

export function _findUploadNode(key) {
    if (!this._editor || this._editor.isDestroyed) return null;
    let found = null;
    this._editor.state.doc.descendants((node, pos) => {
      if (found) return false;
      if (node.type.name === "bpImage" && node.attrs.uploadKey === key) { found = { node, pos }; return false; }
      return true;
    });
    return found;
  }

export function _patchUploadNode(key, receipt) {
    const editor = this._editor;
    if (!editor || editor.isDestroyed || receipt.editor !== editor) return;
    if (!outOfStep(editor.state.doc, key, receipt).length) return;
    // Flush the image island before its async repaint can replace draft inputs.
    this._pendingInput.project();
    // A person may edit the URL or alt while the request is in flight.
    // Completion owns the pending upload, not those subsequent edits.
    const tr = editor.state.tr;
    for (const { node, pos, patch } of outOfStep(tr.doc, key, receipt)) {
      // One attribute at a time: a new node here would take with it the undo of an alt text
      // written before.
      for (const [name, value] of Object.entries(patch)) if (node.attrs[name] !== value) tr.setNodeAttribute(pos, name, value);
    }
    if (tr.docChanged) editor.view.dispatch(tr.setMeta("addToHistory", false));
  }

export function _restoreUploadResults() {
    const editor = this._editor;
    if (!editor || editor.isDestroyed || !this._uploadResults.size) return;
    const keys = new Set();
    editor.state.doc.descendants(node => {
      if (node.type.name === "bpImage" && this._uploadResults.has(node.attrs.uploadKey)) keys.add(node.attrs.uploadKey);
    });
    for (const key of keys) this._patchUploadNode(key, this._uploadResults.get(key));
    dropLostUploads(this);
  }

export function setMediaUploader(fn) {
    this._mediaUploader = fn;
  }

  // The host's image picker. Set: an Image insert opens it for the new block, and each
  // image offers Select (CSS shows it on [data-media-picker]). Unset: today's image block.
  export function setMediaPicker(fn) {
    this._mediaPicker = typeof fn === "function" ? fn : null;
    this.toggleAttribute("data-media-picker", !!this._mediaPicker);
  }

export function getMediaPicker() {
    return this._mediaPicker;
  }

export function pickSelectedImage(canvas) {
  const editor = canvas._editor;
  if (!canvas._mediaPicker || !editor) return;
  const { from, node } = editor.state.selection;
  if (node?.type.name === "bpImage" && !node.attrs.src && !node.attrs.uploadKey) void canvas._pickImageAt(from);
}

  // After an Image insert: open the picker for the empty image the insert left at the caret.
  export function _pickInsertedImage() {
    const editor = this._editor;
    if (!this._mediaPicker || !editor) return;
    const { from } = editor.state.selection;
    let best = null;
    editor.state.doc.descendants((n, p) => {
      if (n.type.name === "bpImage" && !n.attrs.src && !n.attrs.uploadKey && (best == null || Math.abs(p - from) < Math.abs(best - from))) best = p;
      return true;
    });
    if (best != null) void this._pickImageAt(best);
  }

export function getMediaUploader() {
    return this._mediaUploader;
  }

export function _pasteHTMLTables(view, event) {
    // Shift-paste deliberately chooses the native plain-text path.
    if ((view.input?.shiftKey && view.input.lastKeyCode !== 45) || view.state.selection.$from.parent.type.spec.code) return false;
    const raw = event?.clipboardData?.getData("text/html");
    const { html, count: imagesLeftOut, asText } = preparePastedHTML(raw, parseVocabulary(this.getAttribute("data-vocabulary")), view.state.schema);
    const plan = asText ? { dom: new DOMParser().parseFromString(html, "text/html").body } : prepareHTMLTablePaste(html);
    if (!plan) return false;
    const insideTable = [...Array(view.state.selection.$from.depth).keys()]
      .some((depth) => view.state.selection.$from.node(depth + 1).type.name === "bpTable");
    if (plan.blocked || insideTable) {
      this._showHTMLPasteNotice(`${plan.blocked || "A table cannot be nested inside another table."} Nothing was pasted. Paste as plain text with ${plainPasteKeys()}, or copy the cell text instead.`);
      return true;
    }
    const parsed = PMDOMParser.fromSchema(view.state.schema).parse(plan.dom);
    COPIES.set(parsed.content, copyFromClipboard(view.state.schema, event));
    this._pasteNotPlain = true; // a table
    const fitted = this._fitPastedNodes(parsed.content, imagesLeftOut);
    this._pasteNotPlain = false;
    const slice = fitted ? fitted.slice : new Slice(parsed.content, 0, 0);
    const tr = asText ? pasted(this, view.state, slice, insertLines(view.state, slice.content)) : pasted(this, view.state, slice);
    view.dispatch(tr.scrollIntoView());
    if (fitted) this._noticeLeftOut({ names: fitted.dropped, content: fitted.slice.content, doc: tr.before });
    return true;
  }

export function _pasteMarkdown(view, event) {
    const data = event && event.clipboardData;
    if (!data) return false;
    const html = data.getData("text/html");
    const text = data.getData("text/plain");
    // With the typing rules off, plain text goes in as it is written (_pastePlainText).
    if (html || !text || typingRulesOff(this)) return false;
    const lines = text.split(/\r?\n/);
    const blockish = /^(#{1,6}\s|[-*+]\s|\d+[.)]\s|>\s|```|---\s*$)/;
    // A GFM pipe table announces itself by a delimiter row (dashes with a pipe) under a header line.
    const tableDelimiter = /^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$/;
    const pipeTable = lines.some((line, k) => k + 1 < lines.length && line.includes("|") && lines[k + 1].includes("|") && tableDelimiter.test(lines[k + 1]));
    // An inline markdown link ([text](url)) is markdown too, even on one line: it
    // becomes a link over its text, not literal brackets (task-68314b1d334213e8).
    const inlineLink = /\[[^\]\n]+\]\((?:https?:\/\/|mailto:|\/|#)[^)\s]*\)/.test(text);
    if (!lines.some((line) => blockish.test(line)) && !pipeTable && !inlineLink) return false;
    let nodes;
    let plain = false;
    let dropped = [];
    try {
      const vocab = parseVocabulary(this.getAttribute("data-vocabulary"));
      let blocks = vocab ? markdownForField(text, vocab) : markdownForPaper(text);
      if (!blocks.length) return false;
      if (typeof this._wikilinkSource === "function") blocks = markdownWikilinksAsBrackets(blocks);
      // A field admits only its vocabulary: a `> quote` becomes the field's quote
      // block (or a paragraph) instead of vetoing the whole paste.
      const asNodes = () => this._rt(blocks).content.map((json) => view.state.schema.nodeFromJSON(json));
      readAsMarkdown(this, text, vocab);
      plain = countsFromOne(text) && plainNodes(Fragment.from(asNodes()), vocab);
      if (vocab) ({ blocks, dropped } = fitBlocksToVocabulary(blocks, vocab, plain));
      nodes = asNodes();
    } catch (_e) {
      return false;
    }
    if (!nodes.length) return false;
    // One paragraph flows into the line the caret is on, like typed text; blocks
    // land as blocks.
    const single = nodes.length === 1 && nodes[0].type.name === "paragraph";
    const slice = single ? Slice.maxOpen(Fragment.from(nodes)) : new Slice(Fragment.from(nodes), 0, 0);
    if (plain) PLAIN.add(slice);
    const line = parseVocabulary(this.getAttribute("data-vocabulary")) ? plainLine(nodes) : null;
    const tr = line === null ? pasted(this, view.state, slice) : insertLine(view.state, line);
    view.dispatch(tr.scrollIntoView());
    this._noticeLeftOut({ names: dropped, content: slice.content, doc: tr.before });
    return true;
  }

  // Plain text, Sanity's rule (task-68314b1d334213e8): a blank line starts a new
  // block, a single newline is a soft break inside the block. ProseMirror's own
  // plain-text paste made every line its own paragraph. `force` is Paste as plain
  // text (Shift), which takes this path even when the clipboard also holds HTML.
  // With `force`, or the typing rules off, every plain text takes it: its characters as they came,
  // and nothing in it made a mark or a link afterwards, but [[Title]] a link to its page (not with the rules off).
  export function _pastePlainText(view, event, force = false) {
    const data = event && event.clipboardData;
    if (!data) return false;
    const text = data.getData("text/plain");
    const written = force || typingRulesOff(this);
    if (!text || (!force && data.getData("text/html")) || (!written && !/\r?\n/.test(text))) return false;
    const tr = plainTransaction(this, view.state, text, written);
    if (!tr) return false;
    view.dispatch(tr.scrollIntoView());
    return true;
  }

  // ── paste ⇄ field vocabulary (task-76c5440175affe20) ─────────────────────────
  //
  // The vocabulary veto drops a whole transaction that introduces anything the
  // field cannot hold, so a paste carrying ONE such node (a table, a quote, a
  // <pre>) used to vanish without a word. Every paste path fits its content first:
  // each block becomes the nearest shape the field admits (paste-vocabulary.js),
  // marks the field lacks are unwrapped, and whatever had nothing to keep (an
  // image) is named in a notice that stays until the person moves on.
  // Whether this drop moves blocks within this canvas, decided the way
  // ProseMirror's own drop does (the copy modifier), so a moved block keeps its id
  // and a copy-drop's copy reads as new. ProseMirror reads the slice right after
  // this handler, in the same event.
  export function _noteDropMoves(view, event) {
    this._dropMoves = !!view.dragging && !event[DRAG_COPY_KEY];
    queueMicrotask(() => { this._dropMoves = false; });
    beforeDrop(this, view, event);
    return false;
  }

export function _fitPastedSlice(slice) {
    const imagesLeftOut = this._pasteImagesLeftOut || 0;
    this._pasteImagesLeftOut = 0;
    // Blocks dragged to another place in this canvas are no paste: they stay as they are.
    if (!this._editable || this._dropMoves) return slice;
    const vocab = parseVocabulary(this.getAttribute("data-vocabulary"));
    const plain = !this._pasteNotPlain && plainNodes(slice.content, vocab);
    let out = slice;
    let dropped = Array(imagesLeftOut).fill("an image");
    let fitted = null;
    if (vocab && slice.content.childCount) {
      if (slice.content.firstChild.isBlock) {
        fitted = this._fitPastedNodes(slice.content, 0);
        if (fitted) ({ slice: out } = fitted), (dropped = dropped.concat(fitted.dropped));
      } else {
        out = new Slice(stripMarks(slice.content, (name) => markAllowed(name, vocab)), slice.openStart, slice.openEnd);
      }
    }
    if (fitted) CAME.set(out, { slice, imagesLeftOut, notPlain: this._pasteNotPlain });
    this._pasteNotPlain = false;
    if (plain || (fitted && oneBlock(slice.content))) PLAIN.add(out);
    this._noticeLeftOut({ names: dropped, content: out.content, doc: this._editor.state.doc });
    return out;
  }

  // Fit a fragment of top-level pasted nodes to the field's vocabulary. Answers
  // null when nothing needed fitting (so the native slice keeps its open ends),
  // else the fitted slice and what was left out.
  export function _fitPastedNodes(fragment, imagesLeftOut = 0) {
    const vocab = parseVocabulary(this.getAttribute("data-vocabulary"));
    const leftOut = Array(imagesLeftOut).fill("an image");
    if (!vocab) return leftOut.length ? { slice: new Slice(fragment, 0, 0), dropped: leftOut } : null;
    const plain = !this._pasteNotPlain && plainNodes(fragment, vocab);
    // A copy from inside one list item starts with the item itself: it is a list of one.
    const came = (fragment.toJSON() || []).map((node) => (plain && ONE_ITEM[node.type] ? { type: ONE_ITEM[node.type], content: [node] } : node));
    const apart = plain && came.some(holdsMore);
    const copy = COPIES.get(fragment);
    const read = (content) => docToBlocks({ type: "doc", content });
    let blocks = null;
    // What the stamp says is not checked against the schema: if no blocks can be read from it, the HTML is.
    if (!plain && copy?.nodes?.length) try { blocks = read(withLines(copy.nodes)); } catch (_e) { /* see above */ }
    blocks ??= read(plain ? came.flatMap(spreadList) : withLines(inTheirBlocks(came)));
    if (!apart && !blocksNeedFitting(blocks, vocab, plain)) return leftOut.length ? { slice: new Slice(fragment, 0, 0), dropped: leftOut } : null;
    const fit = fitBlocksToVocabulary(blocks, vocab, plain, ...(copy?.sides ?? []));
    const schema = this._editor.schema;
    // A block of the type that was cut keeps its id, as in a paste that needs no fitting, unless the doc
    // still holds it (clipboard-slice.js). Any other block is new.
    const ids = new Set(plain ? came.map((node) => node.attrs?.bpId).filter(Boolean) : []);
    const types = new Map(blocks.map((block) => [block.id, block.type]));
    const kept = new Set(fit.blocks.filter((block) => ids.has(block.id) && types.get(block.id) === block.type).map((block) => block.id));
    const nodes = this._rt(fit.blocks).content.map((json) =>
      schema.nodeFromJSON({ ...json, attrs: { ...(json.attrs || {}), bpId: kept.has(json.attrs?.bpId) ? json.attrs.bpId : null } }));
    // A table's cells stay lines of their own; anything else, and one line of a table, flows into the text it lands in.
    const cells = blocks.some((block) => block.type === "table") && !allowedBlockTypes(vocab).has("table");
    const lines = Fragment.from(nodes);
    const slice = cells && lines.childCount > 1 ? new Slice(lines, 0, 0) : Slice.maxOpen(lines);
    if (apart) SPREAD.add(slice);
    return { slice, dropped: leftOut.concat(fit.dropped) };
  }

// `doc` is the document before the paste. If it still stands when the paste is through, nothing was pasted: the
// notice says only what was left out, or gives way to the boundary's, which says why.
export function _noticeLeftOut(dropped) {
    const { names, content, doc } = dropped;
    leftOut(this, names);
    const some = holds(content) !== "";
    const message = droppedNotice(names, some);
    if (!message) return;
    this._showHTMLPasteNotice(message);
    const notice = this.querySelector("[data-bp-paste-notice]");
    queueMicrotask(() => {
      if (!some || !notice.isConnected || this._editor?.state.doc !== doc) return;
      if (this.querySelector("[data-bp-text-boundary]")) this._clearHTMLPasteNotice();
      else this._showHTMLPasteNotice(droppedNotice(names, false));
    });
  }

export function _showHTMLPasteNotice(message) {
    this._clearHTMLPasteNotice();
    const notice = this.ownerDocument.createElement("div");
    notice.dataset.bpPasteNotice = "";
    notice.textContent = message;
    this.appendChild(notice);
    // Read aloud from an area that was there, empty, before it had anything to say.
    readAloud(this, message);
    const viewport = this.ownerDocument.defaultView;
    const bounds = this.getBoundingClientRect();
    const availableWidth = Math.max(1, Math.min(bounds.right, viewport.innerWidth) - Math.max(0, bounds.left) - 16);
    const width = Math.min(420, availableWidth, Math.max(1, viewport.innerWidth - 16));
    notice.style.width = `${width}px`;
    notice.style.maxHeight = `${Math.max(1, viewport.innerHeight - 16)}px`;
    notice.style.left = `${Math.max(8, Math.min(bounds.left + 8, viewport.innerWidth - width - 8))}px`;
    notice.tabIndex = 0;
    const place = () => {
      const caret = this._caretRect();
      const height = notice.getBoundingClientRect().height;
      const below = caret.bottom + 8;
      const preferred = below + height <= viewport.innerHeight - 8 ? below : caret.top - height - 8;
      notice.style.top = `${Math.max(8, Math.min(preferred, viewport.innerHeight - height - 8))}px`;
    };
    place();
    // The paste itself scrolls to the caret, and the page hears of that a frame later: that scroll is not the person's.
    let landing = true;
    const next = (run) => (viewport.requestAnimationFrame ? viewport.requestAnimationFrame(run) : viewport.setTimeout(run, 16));
    next(() => next(() => {
      landing = false;
      if (notice.isConnected) place();
    }));
    // A fixed notice does not push the document. Dismiss when its anchor moves
    // or the person resumes work; no timeout can hide the recovery guidance.
    this._pasteNoticeDismiss = (event) => {
      if (["pointerdown", "scroll"].includes(event.type) && notice.contains(event.target)) return;
      if (event.type === "scroll" && landing) return;
      if (event.type === "keydown" && event.key !== "Escape") return;
      const restoreFocus = event.type === "keydown" && event.key === "Escape" && notice.contains(this.ownerDocument.activeElement);
      this._clearHTMLPasteNotice();
      if (restoreFocus) this._editor?.commands.focus();
    };
    for (const name of ["pointerdown", "scroll", "keydown"]) this.ownerDocument.addEventListener(name, this._pasteNoticeDismiss, true);
    viewport.addEventListener("resize", this._pasteNoticeDismiss);
  }

export function _clearHTMLPasteNotice() {
    this.querySelector("[data-bp-paste-notice]")?.remove();
    readAloud(this, "");
    if (!this._pasteNoticeDismiss) return;
    for (const name of ["pointerdown", "scroll", "keydown"]) this.ownerDocument.removeEventListener(name, this._pasteNoticeDismiss, true);
    this.ownerDocument.defaultView?.removeEventListener("resize", this._pasteNoticeDismiss);
    this._pasteNoticeDismiss = null;
  }

export function _showFigureConstraint(message = "A Figure keeps one content block. Enter cannot split or remove it.") {
    let notice = this.querySelector("[data-bp-figure-constraint]");
    if (!notice) {
      notice = document.createElement("div");
      notice.dataset.bpFigureConstraint = "";
      notice.className = "bp-canvas-constraint-notice";
      notice.setAttribute("role", "status");
      this.appendChild(notice);
    }
    notice.textContent = message;
  }

export function _clearFigureConstraint(transaction = null) {
    // A programmatic write (an id write-back after a save, a server echo) is not
    // the person resuming work: it leaves a paste notice up, so "Left out: an
    // image" outlasts the save it rode in on (task-76c5440175affe20).
    // The paste's own transaction does not clear the notice that paste raised, and neither
    // does the one that makes a link of a [[Title]] when its page is found.
    if (!transaction || (transaction.getMeta("addToHistory") !== false && transaction.getMeta("uiEvent") !== "paste"
      && transaction.getMeta(wikilinkInputKey)?.done == null)) {
      this._clearHTMLPasteNotice();
    }
    this.querySelector("[data-bp-figure-constraint]")?.remove();
  }
