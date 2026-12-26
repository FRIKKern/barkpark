<!-- doc-tier: agent | canonical-for: portable-doc-paragraph-authoring | budget: 700tok -->
# Paragraph authoring carriers

The inline editor matches the Paper reader: nonempty `content` arrays take
precedence; otherwise a nonempty string `text` is shown. Unsupported scalar
content and non-string text values do not become invented visible prose.

No-op projection retains the original presence and values of `content`/`text`.
Plain edits to text-backed paragraphs retain `text`; rich edits use `content`.
Content-backed paragraphs retain their inline representation. Clearing primary
content also clears a stale string fallback so erased prose cannot reappear.
Unchanged inline source fields are retained exactly; unrelated block metadata
and IDs remain outside the emitted field patch.
The projection reads every inline spelling the reader paints — `strike`/`s`
wrappers, a text leaf's flat `marks` array, a legacy `text` key — and compares
links on `href` alone, so an untouched sibling in an edited run is never
re-serialized.

A paragraph may carry `align: "center" | "right"`; left is the absence of the
key, never stored. The canvas maps it to Tiptap's `textAlign` and back: setting
an alignment patches `align`, returning to left patches `align: null` (the
shallow merge drops the key). The reader renders it as an inline `text-align`
on every surface, and BPML spells it as `<p align="center">`.

The writer's own line break is a text leaf `"\n"` with the mark `{"type": "br"}`,
after any other mark (`definitions.marks.br` in the block spec). Paragraphs and
list items draw it as a break on every surface; BPML spells it `<br/>`. A `"\n"`
without the mark is not a break. The editor does not write the mark yet.

`bpParagraphSource` is editor-only history state, never rendered into HTML or
imported from pasted HTML. Native splits may retain the text carrier while the
canvas assigns the new block its own identity. This introduces no document
migration or new dependency. Inline breaks serialize as LF text; DOM normalization
and Undo retain original carriers. `src/canvas/__inline_breaks.test.mjs` covers
paragraphs, headings and list bodies in canvas and per-block editors.

Tests: `src/__paragraph_carriers.test.mjs` and
`src/canvas/__paragraph_carriers.test.mjs` under `api/assets/paper-editor`, run
by `npm test`; browser checks verify public/Studio typing, save/reload and
desktop/mobile View/Edit geometry.

Code: `api/assets/paper-editor/src/convert.js`, `paragraph-source.js`,
`index.js` and `canvas/index.js`. Related: [heading authoring](portable-doc-heading-authoring.md).
