// paste-shown.js — what the page shows of each block as words, in the order it shows them.
//
// A paste into a field that does not hold a block lands its words (paste-vocabulary.js), and this table says which:
// only what stands here lands. A key that is not here, and any part of a block that is not here, never does.
//
// The page decides, not this file. __paste_every_block.test.mjs holds every row to what the page's own renderer drew
// (api/test/support/fixtures/paste-shown.json, written by paste_shown_test.exs), so a key that starts to show there is
// red until it stands here.
//
// A block's row:
//   name        what a person knows the block as: its name in the block menu, when it has one
//   over        a title: not copied when the copy began in the text below it
//   in          what a copy can begin and end in
//   under       what stands below: not copied when the copy ended before it
//   when        shown only when this holds; otherwise the page shows nothing of the block
//   unsaid      it shows something that is no words (a picture, a drawing, a button), or that is not taken from it
//               here: the block is then named as left out
// A block without a row is always named.
//
// A part is a key, whose text or number is a line of its own, or one of the forms below.

import { shownCode } from "./code-forms.js";

const string = (value) => (typeof value === "string" ? value : typeof value === "number" ? String(value) : "");
const filled = (value) => value != null && value !== "" && !(Array.isArray(value) && !value.length);
// A lone text is read as a list of one.
const list = (value) => (Array.isArray(value) ? value : string(value) !== "" ? [value] : []);
const has = (...keys) => (holder) => keys.some((key) => (Array.isArray(holder[key]) ? holder[key].length > 0 : string(holder[key]).trim() !== ""));

// One line put together from the holder: a text or a number. Anything else the page does not show there.
const line = (make) => ({ words: (holder) => string(make(holder)) });
// The line of a paragraph, a heading or a quote, with its marks: `content`, and `text` when that holds nothing.
export const shownLine = ({ content, text }) => (Array.isArray(content) && content.length ? content : string(text));
const words = { words: shownLine };
// The blocks under a key.
const blocks = (find) => ({ blocks: find });
// A list of records, each with its own over, in and under.
const each = (key, row) => ({ each: (holder) => list(holder[key]).filter((one) => one && typeof one === "object"), ...row });

// `children` counts when it is there at all, even with nothing in it.
const children = blocks((holder) => holder.children ?? holder.blocks);
const slot = (name) => blocks((holder) => holder.slots?.[name]);
// A line kept in a slot, or in a key of its own.
const slotted = (name, key = name) => ({ words: ({ slots, ...holder }) => (slots?.[name]?.[0] && typeof slots[name][0] === "object" ? slots[name][0].content : string(holder[key])) });

const NOTE = {
  over: [slotted("label"), slotted("lead")],
  in: [{ words: (holder) => [slotted("body", "text").words(holder), Array.isArray(holder.content) ? holder.content.filter((n) => n?.type !== "paragraph") : ""].find(filled) }],
};
const STAGE = { in: [slotted("kind"), slotted("title"), slotted("detail"), "files", line(({ source }) => (typeof source === "string" ? source : ""))] };
const number = (holder) => (has("value")(holder) ? string(holder.value) + (has("denom")(holder) ? `/${string(holder.denom)}` : "") + (has("unit")(holder) ? ` ${string(holder.unit).trim()}` : "") : "");
const measure = ({ value, unit }) => number({ value, unit });
const STAT = { when: has("value"), in: [line(number), "label", "body"] };
const drawnStat = (stat) => stat.source != null || stat.dots != null || stat.max != null || list(stat.spark).length > 0;
const STATS = { in: [each("items", STAT)], unsaid: (block) => list(block.items).some((item) => item && has("value")(item) && (drawnStat(item) || block.sourceDefault != null)) };
const FORM = { name: "Form", in: [each("questions", { over: ["prompt"], in: ["rationale", "recommendation",
  { each: ({ type, options }) => (["single", "multi"].includes(type) ? list(options).map((option) => ({ option })) : []), in: ["option"] }] })],
  // The answers of these two are the page's own words.
  unsaid: ({ questions }) => list(questions).some((question) => ["yesno", "scale"].includes(question?.type)) };
const always = () => true;
// A field shows its name, and its value as `value` says.
const field = (name, value, more) => ({ name, over: ["label"], in: value ? [value] : [], ...more });
// A value that is the id of something else: the page shows the title it looked up, and the id when it found none. The
// id is nothing to paste.
const lookedUp = (name, key) => field(name, line((holder) => (has("value")(holder) ? holder[key] : "")), { unsaid: (holder) => has("value")(holder) && string(holder[key]) === "" });

export const SHOWN = {
  // Text
  paragraph: { name: "Paragraph", in: [words] },
  heading: { name: "Heading", in: [words] },
  eyebrow: { name: "Eyebrow", in: [words] },
  ingress: { name: "Ingress", in: [words] },
  byline: { name: "Byline", in: [line(({ items, text }) => (Array.isArray(items) ? items.map(string).join(" · ") : text))] },
  "pre-gate-badge": { name: "Note", in: ["label"] },
  blockquote: { name: "Quote", in: [words], under: [line((block) => block.cite ?? block.attribution)] },
  // The name on a pullquote is kept and shown nowhere, so it does not land. It is told of.
  pullquote: { name: "Pullquote", in: [words] },
  footnote: { name: "Footnotes", in: [each("notes", { in: ["text"] })] },
  toc: { name: "Contents", in: [{ each: entries, in: ["text"] }] },
  code: { name: "Code", in: [line(shownCode)] },
  "code-tabs": { name: "Code", in: [each("tabs", { over: ["label"], in: [line((tab) => tab.value ?? tab.code)] })] },
  filetree: { name: "File tree", in: ["text"], under: ["legend"] },

  // Blocks that hold blocks or records
  list: { name: "List" }, // paste-vocabulary.js takes its items
  table: { name: "Table" }, // paste-vocabulary.js takes its cells
  callout: { name: "Callout", over: ["title"], in: [words, slot("body")] },
  section: { name: "Section", over: ["title"], in: [blocks((block) => block.blocks)] },
  expandable: { name: "Toggle", over: ["summary"], in: [children] },
  steps: { name: "Steps", in: [each("steps", { over: ["title"], in: [children] })] },
  tabs: { name: "Tabs", in: [each("tabs", { over: ["label"], in: [blocks((tab) => tab.blocks)] })] },
  columns: { name: "Columns", in: [{ each: (block) => list(block.columns).map((column) => ({ column })), in: [blocks(({ column }) => (Array.isArray(column) ? column : [column]))] }] },
  terminal: { name: "Terminal", over: ["title"], in: [children], under: ["footer"] },
  figure: { name: "Image", in: [blocks((block) => [block.child])], under: ["caption"], unsaid: (block) => !block.child },
  card: { name: "Card", over: [blocks((block) => list(block.slots?.media).map((media) => (media?.type ? media : { ...media, type: "image" }))), slot("title")], in: [slot("body")], under: [slot("action")] },
  cards: { name: "Card", in: [each("items", { over: ["title"], in: ["text"] })] },
  note: { name: "Note", ...NOTE },
  notes: { name: "Note", in: [each("items", NOTE)] },
  stage: { name: "Stage", ...STAGE },
  pipeline: { name: "Stage", in: [each("nodes", STAGE)] },
  stat: { name: "Numbers", ...STAT, unsaid: drawnStat },
  stats: { name: "Numbers", ...STATS },
  "stat-grid": { name: "Numbers", ...STATS },
  lineage: { name: "Timeline", in: [each("nodes", { in: ["overline", "title", line(measure), "body"] })], unsaid: (block) => list(block.nodes).some((node) => node && has("value")(node) && (node.source != null || block.sourceDefault != null)) },
  form: FORM,
  questionnaire: FORM,
  action: { name: "Button", when: has("label", "href"), in: ["label"], unsaid: always },

  // Fields
  "field-string": field("Field", "value"),
  "field-slug": field("Field", "value"),
  "field-text": field("Field", "value"),
  "field-color": field("Field", "value"),
  "field-datetime": field("Field", line(({ value }) => string(value).replace("T", " "))),
  "field-number": field("Field", line((holder) => (Number.isFinite(Number(holder.value)) ? measure(holder) : ""))),
  // The name of the one that is chosen.
  "field-select": field("Field", line(({ value, options }) => {
    const chosen = list(options).find((option) => option && typeof option === "object" && option.value === value);
    return chosen ? chosen.label ?? chosen.value : value;
  })),
  "field-reference": lookedUp("Field", "_ref_title"),
  codelist: lookedUp("Field", "_code_label"),
  "field-boolean": field("Field", null, { unsaid: always }),
  "field-image": field("Image", null, { unsaid: (block) => block.value != null && block.value !== "" }),
  arrayOf: field("Field", { each: ({ value }) => list(value).map((one) => ({ one })), in: ["one"] }, { unsaid: ({ value }) => list(value).some((one) => string(one) === "") }),
  composite: field("Field", null, { unsaid: always }),
  localizedText: field("Field", null, { unsaid: always }),

  // Pictures and drawings: a line beside them lands, and they are named
  image: { name: "Image", when: has("src"), unsaid: always },
  video: { name: "Video", when: has("src"), unsaid: always },
  diagram: { name: "Diagram", under: ["caption"], unsaid: has("source") },
  chart: { name: "Chart", under: [line((block) => (list(block.series).length ? block.caption : ""))], unsaid: always },
  "bar-chart": { name: "Chart", unsaid: always },
  heatmap: { name: "Chart", unsaid: always },
  "gauge-list": { name: "Chart", over: [line((block) => (list(block.rows).length || list(block.snapshot).length || block.groupBy ? block.title : ""))], unsaid: always },
  duel: { name: "Chart", unsaid: always },
  route: { name: "Map", under: [line((block) => (has("polyline")(block) ? block.caption : ""))], unsaid: always },
  asciicast: { name: "Video", under: ["caption"], unsaid: has("src") },
  equation: { name: "Equation", when: has("tex"), unsaid: always },
  divider: { name: "Divider", unsaid: always },

  // Lists of tasks, sheets, papers and chat: a title lands, and they are named
  tasks: { name: "Task list", over: [line(taskTitle)], unsaid: always },
  "task-list": { name: "Task list", over: [line(taskTitle)], unsaid: always },
  "task-board": { name: "Task list", unsaid: always },
  "task-detail": { name: "Task", unsaid: always },
  roadmap: { name: "Task list", unsaid: always },
  "criteria-progress": { name: "Task list", unsaid: always },
  "status-legend": { name: "Task list", unsaid: always },
  sheet: { name: "Sheet", unsaid: always },
  "paper-links": { name: "Links to papers", over: [line((block) => (list(block.refs).length ? block.title : ""))], unsaid: always },
  embed: { name: "Embed", unsaid: always },
  "master-ref": { name: "Shared", unsaid: always },
  "api-endpoint": { name: "API call", when: has("method", "path"), unsaid: always },
  diff: { name: "Code change", unsaid: always },
  "chat-plan": { name: "Chat message", over: ["title"], unsaid: always },
  "chat-approval": { name: "Chat message", unsaid: always },
  "chat-question": { name: "Chat message", unsaid: always },
  "chat-thinking": { name: "Chat message", unsaid: always },
  "chat-todo": { name: "Chat message", unsaid: always },
  "chat-tool-diff": { name: "Chat message", unsaid: always },
};

// A list that is asked for (`query`) gets its tasks when the page is read, and shows its title then.
function taskTitle(block) {
  return !block.unavailable && (list(block.snapshot).length || block.query) ? block.title : "";
}

// The lines of a table of contents, down to its depth, counted from its highest heading.
function entries({ items, depth }) {
  const level = (item) => Math.max(1, Number.parseInt(item.level, 10) || 1);
  const held = list(items).filter((item) => item && string(item.text) !== "");
  const top = Math.min(...held.map(level));
  return held.filter((item) => level(item) - top < (Number.isInteger(depth) && depth > 0 ? Math.min(depth, 6) : 2));
}

// Older names of a block, which the page reads as the one it is now.
const ALIASES = {
  quote: { type: "blockquote" }, h1: { type: "heading", level: 1 }, h2: { type: "heading", level: 2 }, h3: { type: "heading", level: 3 },
  bulletList: { type: "list" }, bullet_list: { type: "list" }, "bulleted-list": { type: "list" }, bulleted_list: { type: "list" },
  numbered_list: { type: "list", ordered: true }, "ordered-list": { type: "list", ordered: true },
};
export const asNamedNow = (block) => (Object.hasOwn(ALIASES, block.type ?? "") ? { ...block, ...ALIASES[block.type] } : block);

export const rowOf = (type) => (Object.hasOwn(SHOWN, type ?? "") ? SHOWN[type] : null);
// What a person knows the block as. null for one that is in no table.
export const nameOf = (type) => rowOf(type)?.name ?? null;

// What an inline part with no text in it shows: `text`, or nothing. A link to a page with a name of its own shows that.
export const WRAPS = new Set(["strong", "em", "strikethrough", "strike", "s", "underline", "highlight", "sub", "sup", "link", "code"]);
export function inlineShown(part) {
  if (WRAPS.has(part.type)) return "";
  if (part.type === "wikilink") return string(part.alias) || string(part.target);
  if (part.type === "blockref") return string(part.anchor) && `^${string(part.anchor)}`;
  if (part.type === "tag") return string(part.name) && `#${string(part.name)}`;
  if (part.type === "chip") return [part.text, part.note].map(string).filter(Boolean).join(" ");
  if (part.type === "valueref") return string(part.fallback);
  return ["text", "title", "label", "name", "value"].map((key) => part[key]).find((value) => typeof value === "string" && value) ?? "";
}

// A table's rows of cells, its heading first, as the page reads the three ways to store one.
export function tableRows(block) {
  const cellsOf = (row) => (Array.isArray(row) ? row : Array.isArray(row?.cells) ? row.cells : [row]);
  const records = (one) => one && typeof one === "object" && !Array.isArray(one);
  const columns = Array.isArray(block.columns) ? block.columns : [];
  let rows = list(block.rows);
  let named = null;
  let keys = [];
  if (columns.length && columns.every((column) => typeof column?.text === "string")) named = columns.map((column) => column.text);
  else if (columns.length && !columns.some((column) => column && typeof column === "object")) named = columns.map((column) => string(column));
  else if (columns.length && columns.every((column) => records(column) && typeof column.key === "string" && column.key)) {
    keys = columns.map((column) => column.key);
    named = columns.map((column) => column.label ?? column.key);
  }
  let head = block.head == null || (Array.isArray(block.head) && !block.head.length) ? block.header : block.head;
  if (head === true && rows.length) [head, rows] = [cellsOf(rows[0]), rows.slice(1)];
  if (!Array.isArray(head) || !head.length) {
    const [first] = rows;
    head = named ?? [];
    if (records(first) && (first.header === true || (Array.isArray(first.cells) && first.cells.length && first.cells.every((cell) => cell?.header === true)))) [head, rows] = [cellsOf(first), rows.slice(1)];
  }
  return [head, ...rows.map((row) => (keys.length ? keys.map((key) => (records(row) ? row[key] : "")) : cellsOf(row)))];
}
