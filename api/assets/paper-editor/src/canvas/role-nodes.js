// role-nodes.js — Phase-4: the ARTICLE-CHROME role-prose canvas nodes.
//
// eyebrow / byline / ingress / pullquote — the four typographic ROLE blocks the
// per-block editor renders as FORMS (paper_editor.ex paper_block_fields) — now
// mount INSIDE the continuous canvas as styled ProseMirror PROSE nodes that MATCH
// THE READER, not a form. The reader (walk.ex apply_text_role, compose.ex) emits
// each as ONE styled element carrying a `bp-role-*` CLASS with ZERO chrome (no
// icon, no fold, no frame — UNLIKE the callout, which needs a NodeView to paint
// its tone frame around a contentDOM). So each of these is a PLAIN TipTap
// `Node.create` whose `renderHTML` returns `["p", {…class…}, 0]` — PM derives the
// contentDOM from the `0` content hole. NO `addNodeView`.
//
// That keeps this module DOM-free (no `document`, no NodeView factory), so
// run-convert.js — which references only the node TYPES, never a view — stays
// importable in the pure-Node smoke harness, matching the divider-node / marks
// precedent (callout-node.js needs addNodeView ONLY because it paints chrome).
//
// ── CONTENT MODEL (verified against blocks.ex + compose.ex) ──────────────────
//
//   eyebrow  build_block_patch → %{"text" => …}      (a PLAIN string; compose.ex
//            reads Map.get(b,"text")). marks:"" — a bare string persist has no
//            place for marks, so we forbid them (inline* would silently DROP any
//            typed mark on save = data loss).
//   byline   build_block_patch → %{"items" => [...]} (split on "·", trimmed).
//            compose.ex re-joins items with " · ". Also a PLAIN string surface,
//            marks:"".
//   ingress  build_block_patch → %{"content" => [inline…]} — an inline array, the
//            SAME shared inline serializer paragraph/callout use → content:"inline*"
//            (marks work).
//   pullquote build_block_patch → %{"content" => [inline…]} — inline array,
//            content:"inline*". The reader (compose.ex) additionally stamps
//            `"italic" => true`, so walk.ex adds `font-style:italic` INLINE on the
//            element (NOT in the class). So this node's renderHTML emits
//            `style="font-style:italic"` to match the reader byte-for-byte; the
//            class stays italic-free on BOTH surfaces (parity clean).
//
// bpId / bpType ride each node as attrs on data-bp-id / data-bp-type — the SAME id
// contract as BpAttrs + callout-node.js. We self-declare them here (BpAttrs targets
// only paragraph/heading/list, not these role nodes), so getJSON() preserves the id
// run-convert.js keys the diff by. The `p[data-bp-type='<role>']` parse rule is
// SPECIFIC so paragraph keeps owning a bare `<p>` on paste/setContent.

import { Node, mergeAttributes } from "@tiptap/core";

// Text without marks, and the line breaks (../line-break.js), so that joining, pasting or turning text into one of these
// never glues two words. Both are saved as the "\n" of the plain string.
const PLAIN_TEXT = "(text | bpNewline | hardBreak)*";

// Shared attr skeleton: bpId + bpType on data-* (verbatim the callout-node.js
// pattern). bpType default is the node name so a freshly-minted node still carries
// its type; renderHTML omits an absent id so an id-less node round-trips clean.
function roleAttributes(name) {
  return {
    bpId: {
      default: null,
      parseHTML: (el) => el.getAttribute("data-bp-id"),
      renderHTML: (attrs) => (attrs.bpId ? { "data-bp-id": attrs.bpId } : {}),
    },
    bpType: {
      default: name,
      parseHTML: (el) => el.getAttribute("data-bp-type"),
      renderHTML: (attrs) =>
        attrs.bpType ? { "data-bp-type": attrs.bpType } : {},
    },
  };
}

// Enter in the middle of a named quote: the name was said once, so one half has it, the first, which keeps the block's id.
// (A split copies every attribute to both.)
function splitNamedQuote(editor, type) {
  const { parent } = editor.state.selection.$from;
  if (parent.type.name !== type || !parent.attrs.cite) return false;
  return editor.chain().splitBlock().command(({ tr }) => {
    const { $from } = tr.selection;
    const before = tr.doc.resolve($from.before()).nodeBefore;
    if ($from.parent.type.name === type && before?.type.name === type) tr.setNodeAttribute($from.before(), "cite", null);
    return true;
  }).run();
}

// The eyebrow: an uppercase, letter-spaced, accent kicker. Reader class
// bp-role-eyebrow. PLAIN_TEXT + marks:"" — a plain string surface (its persist
// is a bare `text` string with no place for marks).
export const Eyebrow = Node.create({
  name: "eyebrow",
  group: "block",
  content: PLAIN_TEXT,
  marks: "",
  defining: true,
  selectable: true,
  addAttributes() {
    return roleAttributes("eyebrow");
  },
  parseHTML() {
    return [{ tag: "p[data-bp-type='eyebrow']" }];
  },
  renderHTML({ HTMLAttributes }) {
    return [
      "p",
      mergeAttributes(HTMLAttributes, {
        "data-bp-type": "eyebrow",
        class: "bp-role-eyebrow",
      }),
      0,
    ];
  },
});

// The byline: a muted line with a bottom rule. Its persist is an `items` LIST
// joined/split on " · " — a plain string surface in the canvas (run-convert.js maps
// the joined display text ⇄ items). PLAIN_TEXT + marks:"".
export const Byline = Node.create({
  name: "byline",
  group: "block",
  content: PLAIN_TEXT,
  marks: "",
  defining: true,
  selectable: true,
  addAttributes() {
    return roleAttributes("byline");
  },
  parseHTML() {
    return [{ tag: "p[data-bp-type='byline']" }];
  },
  renderHTML({ HTMLAttributes }) {
    return [
      "p",
      mergeAttributes(HTMLAttributes, {
        "data-bp-type": "byline",
        class: "bp-role-byline",
      }),
      0,
    ];
  },
});

// The ingress: the lead paragraph (heavier weight, larger size). Its persist is an
// inline `content` array (the shared serializer), so content:"inline*" — marks work
// exactly like a paragraph.
export const Ingress = Node.create({
  name: "ingress",
  group: "block",
  content: "inline*",
  defining: true,
  selectable: true,
  addAttributes() {
    return roleAttributes("ingress");
  },
  parseHTML() {
    return [{ tag: "p[data-bp-type='ingress']" }];
  },
  renderHTML({ HTMLAttributes }) {
    return [
      "p",
      mergeAttributes(HTMLAttributes, {
        "data-bp-type": "ingress",
        class: "bp-role-ingress",
      }),
      0,
    ];
  },
});

// The pullquote: italic serif, larger, muted, with a left rule. Its persist is an
// inline `content` array → content:"inline*". The reader stamps `italic:true`, which
// walk.ex renders as `font-style:italic` INLINE on the element (NOT in the class), so
// this renderHTML emits that inline style to match — the class stays italic-free on
// both surfaces so class-parity is clean.
export const Pullquote = Node.create({
  name: "pullquote",
  group: "block",
  content: "inline*",
  defining: true,
  selectable: true,
  addAttributes() {
    return {
      ...roleAttributes("pullquote"),
      // Who said it. The reader does not show it on this block, so neither does the canvas: it is carried, so that a
      // copy, a cut or a replace keeps what was stored.
      cite: { default: null, rendered: false },
    };
  },
  addKeyboardShortcuts() {
    return { Enter: () => splitNamedQuote(this.editor, this.name) };
  },
  parseHTML() {
    return [{ tag: "p[data-bp-type='pullquote']" }];
  },
  renderHTML({ HTMLAttributes }) {
    return [
      "p",
      mergeAttributes(HTMLAttributes, {
        "data-bp-type": "pullquote",
        class: "bp-role-pullquote",
        style: "font-style:italic",
      }),
      0,
    ];
  },
});

// The plain quote: the `blockquote` element the BPML parser, the Studio block editor
// and agents write, and what an author means by `> ` in a note (the pullquote is
// article chrome — italic, large, a magazine pull; a quote is a quoted passage).
// Persist is an inline `content` array (paragraph_inline/1 in compose.ex) plus an
// optional `cite` string the reader renders as <cite class="bp-blockquote__cite">.
// The reader (walk.ex, article style) emits
//   <blockquote class="bp-blockquote"><p>…</p><cite class="bp-blockquote__cite">…</cite></blockquote>
// so this node renders the same element and class with the content hole in the <p>;
// `cite` rides as an attr the ops never patch (roleNodeToPatch sends content only)
// and is carried through a same-id replace (roleNodeToBlock includes it).
export const Blockquote = Node.create({
  name: "blockquote",
  group: "block",
  content: "inline*",
  defining: true,
  selectable: true,
  addAttributes() {
    return {
      ...roleAttributes("blockquote"),
      cite: {
        default: null,
        parseHTML: (el) => el.getAttribute("data-bp-cite") || el.querySelector(":scope > cite")?.textContent || null,
        renderHTML: () => ({}),
      },
    };
  },
  addKeyboardShortcuts() {
    return { Enter: () => splitNamedQuote(this.editor, this.name) };
  },
  parseHTML() {
    return [{ tag: "blockquote[data-bp-type='blockquote']", contentElement: "p" }];
  },
  renderHTML({ node, HTMLAttributes }) {
    const spec = [
      "blockquote",
      mergeAttributes(HTMLAttributes, { "data-bp-type": "blockquote", class: "bp-blockquote" }),
      ["p", 0],
    ];
    if (node.attrs.cite) spec.push(["cite", { class: "bp-blockquote__cite" }, node.attrs.cite]);
    return spec;
  },
});
