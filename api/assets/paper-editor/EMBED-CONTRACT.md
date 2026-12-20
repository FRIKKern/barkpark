# `<bp-paper-editor>` and `<bp-paper-canvas>` — Embed Contract (v1.23.0)

The normative spec of the editor's host seam. `<bp-paper-editor>` and
`<bp-paper-canvas>` are framework-neutral custom elements: any host (the LiveView
hook, a React `useEffect`, plain JS) drives them through exactly the surfaces
below. This documents what `src/index.js` and `src/canvas/index.js` implement;
`src/contract.js` pins the version.

`BpPaperEditor.CONTRACT_VERSION === "1.23.0"` (also exported as `CONTRACT_VERSION`).
Build identity, the Surface index of every name below, a dated census of what each
host uses, and the reach-ins hosts still make are at the end.

1.1.0 adds the `<bp-paper-canvas>` surface. The `<bp-paper-editor>` surface is
unchanged from 1.0.0. 1.2.0 adds the canvas's toolbar commands, `state()` and
`bp-selection-change`. 1.3.0 adds the canvas's `format-bubble` attribute and
`bp-canvas-link-request`. 1.4.0 adds the `mediaPicker` host callback. 1.5.0 adds the `editBlockObject` host callback. 1.6.0 adds the `insertInline` toolbar command. 1.7.0 adds the `wikilink` toolbar mark (a declared `internalLink`) and `state().wikilink`. 1.8.0 adds comment ranges. 1.9.0 adds `subtitle` and `badge` to `linkPreviewSource` and Remove on the link card. 1.10.0 adds the `undo`/`redo` toolbar commands and `bp-canvas-history`. 1.11.0 adds the `block-cards` attribute. 1.12.0 extends it to declared object blocks and adds `selectBlock(id)`. 1.13.0 adds the `data-field-caps` attribute. 1.14.0 makes `block-cards` draw the link card as Sanity's annotation pill. 1.15.0 adds the `liveRemote` property, `bp-canvas-remote-held` and `bp-canvas-wikilink-click`; for every host, a bare Escape is no longer default-prevented, and the flush, pending and apply methods read typing the DOM holds but ProseMirror has not read yet. 1.16.0 adds the `mention-trigger` attribute, closes an unmatched picker on Enter, and themes the picker with `--paper-picker-*`. 1.17.0 adds the `wikilinkResolve` callback and `refreshWikilinks()` (a document link's live title), lets `linkPreviewSource` answer `{ missing: true }` (marked by `data-missing`), links a typed `[[Title]]` that `wikilinkSource` knows, leaves Mod+Enter to the host, and keeps the picker's footer on one line. 1.18.0 links a pasted `[[Title]]` too. 1.19.0 links `[[Title|words]]` as an alias pick, typed, pasted or picked from the `[[` menu. 1.20.0 adds the `flushKeepsSource` property (a source-mode flush commits the Markdown and keeps source mode open; a server apply reaches a source textarea with no unsaved text) and the `sourceMode` getter; for every host, a block whose kind changes into one it cannot be turned into is sent as a remove and an insert. 1.21.0 adds the `CONTRACT_VERSION`, `EDITOR_VERSION` and `BUILD_SHA` statics on both elements (Build identity), and declares what hosts already used: the editor's modes and members, the canvas's host attributes, rebase and resume-focus methods, paint holes, the DOM a host reads, and the pieces a host supplies. 1.22.0 adds `focusSelection()` on both elements, so hosts stop focusing `[contenteditable]` or `.ProseMirror` inside them, and each host's use is checked against its profile (Host profiles). 1.23.0 adds the canvas's `toMarkdown()` (Markdown export).

## The element

One custom element, `bp-paper-editor`, registered by the bundle. It edits **one**
portable-doc block (paragraph / heading / list, or with `data-editor-mode` a card's
body or a table's cells) in its own TipTap instance. The
host mounts one element per block.

```html
<script src="/assets/bp-paper-editor.bundle.js" defer></script>
<link rel="stylesheet" href="/assets/bp-paper-editor.css" />  <!-- or rely on self-inject -->
<bp-paper-editor data-block='{"id":"b1","type":"paragraph","content":[...]}'></bp-paper-editor>
```

## Inbound (host → editor)

Provide the block one of two equivalent ways:

| Channel | Shape |
|---|---|
| `data-block` attribute | a JSON string of the portable-doc block |
| `block` property | the block object (`el.block = {...}`) — also re-contents a mounted editor |

A malformed `data-block` JSON does **not** block the editor — it falls back to an
empty paragraph and emits `bp-error` (below).

| Attribute | Effect |
|---|---|
| `editable` | only the literal `"false"` mounts read-only. Observed: a later change toggles it |
| `data-editor-mode` | read at connect. Absent or `"block"`: one paragraph, heading or list, sending `patch-block`. `"card-body"`: a card's body paragraph, sending `patch-card-body`. `"table"`: a table's cells, `block` being the server's table projection, sending `patch-table-cells` and `patch-table-structure` |

| Member | Effect | Returns |
|---|---|---|
| `wikilinkSource` / `tagSource` | the `[[` and `#` menus' sources, as on the canvas (Host callbacks) | — |
| `flushPendingChanges()` | send the debounced op now | `true` when it sent one |
| `hasPendingChanges()` | a debounced op, or a table structure change not yet settled | boolean |
| `focusSelection()` | focus the editing surface where its selection already is (1.22.0) | `true` when it has focus; `false` unmounted |
| `resolveConflictWithServerBlock(block)` | the user's "use latest": drop the debounce and any draft and take `block` | `false` in table mode for another block's id, else `true` |
| `applyTableProjection(value, { requestId, rev }?)` | table mode: the server's projection; while a structure change is in flight, only the echo of its request | `true` when taken |
| `trackTableMutation(op, requestId)` | table mode: bind the host's request id to the `patch-table-structure` op in flight | `true` when bound |
| `tableMutationResult(op, saved, result)` | table mode: that request's save result (`result.request_id` names it) | `true` when it matched |
| `waitForTableSettlement()` | table mode: a Promise that settles `true` when a structure change lands, `false` when it is dropped | the Promise, or `null` with none pending |

## Outbound (editor → host)

All events are `bubbles: true, composed: true` (cross Shadow DOM). Detail shapes:

| Event | When | `detail` |
|---|---|---|
| `bp-ready` | once, at end of mount | `{ blockId, blockType, contractVersion }` |
| `bp-op` | on debounced edit (300ms) | `{ op: "patch-block", id, patch }`, or an intent op by `data-editor-mode` (below) |
| `bp-slash-insert` | slash-menu pick | `{ type, afterId, fieldName? }` |
| `bp-slash-insert` | `> [!type]` callout shorthand | `{ type: "callout", afterId, tone, collapsible: true, collapsed }` |
| `bp-error` | bad `data-block` JSON; in card-body and table modes, a server shape the editor cannot edit (the draft stays, editing stops) | `{ error, raw }`, or `{ code, error }` with `code` `card_body_source_unsupported`, `table_source_unsupported` or `table_draft_incompatible` |
| `bp-local-change` | card-body and table modes: each local edit, before the debounce | `{ token: null }`; a listener may set `token` |
| `bp-noop` | card-body and table modes: the edit settled to no op | `{ token }`, what the host set on `bp-local-change` |

`fieldName` is present only when the slash-menu item is field-bound; callout inserts carry `tone` (normalised tone string), `collapsible` (always `true`), and `collapsed` (boolean, `true` when the modifier is `-`).

`bp-op` `patch` by block type (the frozen patch-block shape — `convert.js`):
- paragraph → `{ content: [inline...] }`
- heading → `{ text, level }`, `level` 1 to 6; a stored level outside them is shown at the nearest and kept
- list → `{ ordered, items: [[inline...], ...] }`

The three intent ops, by `data-editor-mode`:
- `card-body` → `{ op: "patch-card-body", id, content: [inline...] }`, the body paragraph only, so a concurrent change to the card's title, media or action survives
- `table` → `{ op: "patch-table-cells", id, shape, cells: [{ area: "head"|"body", row, column, content }] }` for typed cells
- `table` → `{ op: "patch-table-structure", id, shape, action }` for the table's own row and column buttons; `action` is `add-row`, `add-column`, `add-header`, `remove-header`, `remove-row:i`, `up-row:i`, `down-row:i`, `remove-column:i`, `left-column:i` or `right-column:i`. The editor is read-only until its echo arrives

## Styling

The bundle **self-injects** `bp-paper-editor.css` once (`<link id="bp-paper-editor-styles"
href="/assets/bp-paper-editor.css">`, a root-relative path), so a bare embedder on
the origin that serves `/assets/` needs only the script tag. Hosts that already ship the rules (Studio
inlines `.bp-paper-surface` CSS) set `window.BP_PAPER_EDITOR_NO_INJECT = true`
before the bundle to opt out and avoid doubled rules. The stylesheet ships a
`:root, :host` fallback for all `--paper-*` tokens (light default; dark via
`[data-theme="dark"]`), so it renders styled with no host theme.

The `[[`, `@` and `#` picker is appended to `<body>`, outside any theme scope, so it
carries its own colours. It is 280 px wide, never wider than the viewport less 12 px,
and its key-hint footer stays on one line: a host's longer words for it end in an
ellipsis (1.17.0). A host themes it by setting `--paper-picker-*` on `:root`
(1.16.0); each one unset keeps the default (light, or dark under `[data-theme="dark"]`):

| Property | Paints | Light / dark default |
|---|---|---|
| `--paper-picker-chrome-bg` | the menu | `#fefdf9` / `#221e1a` |
| `--paper-picker-chrome-border` | its border | `rgba(31, 26, 20, 0.12)` / `rgba(236, 230, 220, 0.14)` |
| `--paper-picker-shadow` | its shadow | `0 4px 16px rgba(0, 0, 0, 0.08)` |
| `--paper-picker-ink` | a row's title | `#1f1a14` / `#ece6dc` |
| `--paper-picker-ink-soft` | the type badge on the active row, key chips | `#5b524a` / `#b8ad9e` |
| `--paper-picker-ink-faint` | label, type badge, empty row, footer | `#787067` / `#908679` |
| `--paper-picker-accent-soft` | the active row | `rgba(162, 57, 37, 0.10)` / `rgba(217, 122, 95, 0.14)` |
| `--paper-picker-bg` | key chips | `#fbfaf6` / `#1b1815` |
| `--paper-picker-rule` / `--paper-picker-rule-soft` | key chip border / footer rule | `rgba(31, 26, 20, 0.08)` / `rgba(31, 26, 20, 0.04)`; dark `rgba(236, 230, 220, 0.10)` / `rgba(236, 230, 220, 0.05)` |
| `--paper-picker-accent` | nothing yet; the picker's `--paper-accent` | `#a23925` / `#d97a5f` |

A host themes the stylesheet with CSS custom properties on an ancestor or `:root`.
These are the contract's tokens; each unset keeps the stylesheet's own value. Every
`--paper-*` and `--bp-*` token a host set on 2026-10-31 is here:

| Family | Tokens |
|---|---|
| colour | `--paper-accent`, `--paper-accent-soft`, `--paper-bg`, `--paper-bg-deep`, `--paper-chrome-bg`, `--paper-chrome-border`, `--paper-danger`, `--paper-edit-hover`, `--paper-ink`, `--paper-ink-soft`, `--paper-ink-faint`, `--paper-ink-faint-line`, `--paper-reading-accent`, `--paper-rule`, `--paper-rule-soft`, `--bp-shadow-hsl` |
| type | `--paper-font-serif`, `--paper-font-sans`, `--paper-font-mono`, `--paper-font-ui`, `--bp-body-size`, `--bp-body-lh`, `--bp-body-tracking`, `--bp-h1-size`, `--bp-h2-size`, `--bp-h2-lh`, `--bp-h2-tracking`, `--bp-h2-weight`, `--bp-h3-size`, `--bp-h3-lh`, `--bp-heading-weight` |
| rhythm | `--bp-para-margin-top`, `--bp-li-gap`, `--bp-list-indent`, `--bp-section-beat`, `--bp-section-gap`, `--bp-section-rule`, `--bp-rule-hairline`, `--bp-air-callout`, `--bp-air-code`, `--bp-air-table`, `--bp-cols` |
| code and images | `--bp-code-pad`, `--bp-code-radius`, `--bp-code-size`, `--bp-codeblock-lh`, `--bp-codeblock-margin`, `--bp-codeblock-pad`, `--bp-codeblock-radius`, `--bp-codeblock-size`, `--bp-pre-radius`, `--bp-img-radius` |
| layout | `--bp-evidence-width`, `--bp-evidence-pull`, `--bp-evidence-band`, `--bp-evidence-band-max`, `--bp-evidence-fill`, `--bp-evidence-gutter`, `--bp-table-centre` |
| tones | `--bp-tone-info-bg`, `--bp-tone-info-fg`, `--bp-tone-neutral-bg`, `--bp-tone-neutral-fg`, `--bp-tone-success-bg`, `--bp-tone-success-fg`, `--bp-tone-warning-bg`, `--bp-tone-warning-fg`, `--bp-tone-danger-bg`, `--bp-tone-danger-fg` |

A host whose column is the text, with no wider evidence band (it sets
`--bp-evidence-width: 100%; --bp-evidence-pull: 0px`), sets `--bp-table-centre: 0`
to start tables at the text's left edge instead of centred (default `1`: papers'
layout).

The stylesheet also falls back to upstream tokens that hosts set for their own
pages. They are not contract: a host may stop setting them, and the stylesheet may
stop reading them, in any version. Hosts set these on 2026-10-31:

| Upstream token | Set by |
|---|---|
| `--tok-reading-font` | the reader, Barkdown, Barkever, barkpark-studio |
| `--tok-air-*`, `--tok-reading-*` (sizes, line heights, tracking, weights), `--tok-section-*` | Barkdown |
| `--dur-1`, `--font-mono` | Studio, the reader, web |
| `--danger`, `--danger-hsl`, `--info-hsl`, `--muted-surface`, `--ok`, `--ok-hsl`, `--st-danger`, `--st-info`, `--st-ok`, `--st-warn`, `--warn-hsl` | Studio |

## `<bp-paper-canvas>`

One custom element, `bp-paper-canvas`, registered by the same bundle. It edits a
**run** of portable-doc blocks (a whole paper, or a slice of one) in one TipTap
instance. Barkdown and Studio mount it.

```html
<bp-paper-canvas editable="true"></bp-paper-canvas>
<script>
  const canvas = document.querySelector("bp-paper-canvas");
  canvas.acknowledgedSaves = true;
  canvas.blocks = paper.blocks;
</script>
```

### Inbound (host → canvas)

| Channel | Shape |
|---|---|
| `editable` attribute | default editable; only the literal string `"false"` mounts read-only. Observed: a later change calls `setEditable`. A run that failed to mount stays read-only whatever it says |
| `format-bubble` attribute | `"off"` hides the floating format bubble, for a host that draws its own toolbar (Toolbar commands). Observed: setting or clearing it after mount drops or brings back the bubble. With it off, Mod+K and the link card's Edit fire `bp-canvas-link-request` instead |
| `block-cards` attribute | present: an image block is a card, as Sanity's block object: its file name and a … menu (Edit opens its alt, URL and width; Remove takes the block out, one undo step) over the picture. Absent: the picture alone. CSS only, so setting it after mount works at once (1.11.0). A declared object block (a field vocabulary's `of`, e.g. a callout) is a card too: a 33 px tile with its icon, its preview title, and a … with Edit (its own dialog) and Remove (1.12.0)  From 1.14.0 the link card is Sanity's annotation pill there: it follows the caret (not the pointer), shows above the link, names the annotation by its schema title (`blocks.annotations[].title`; else "Link", or "Internal Link" for a document link), and offers Edit and Remove, plus Open for a document link only |
| `mention-trigger` attribute | the literal `"off"` (any other value, or none, keeps `@`): `@` stays plain text and only `[[` opens the `wikilinkSource` menu. Absent: `@` opens it too, at the block start or after a space or `(`/`[`, and the query runs to the caret across spaces (multi-word titles). Per element, and read on every keystroke, so setting it after mount works at once (1.16.0) |
| `data-strings` attribute | on the canvas or an ancestor (`<bp-paper-editor>` reads it too): a JSON map from the canvas's English words to the host's (`{"Link to page": "Link to note", "No matching pages": "No matching notes"}`); a word it leaves out stays English, and a map that is not JSON is ignored. Read when the canvas connects; one map serves the page. The picker's words are `Link to page` (its label, also the `#` menu's), `Searching…` and `No matching pages`, and its footer's `insert link`, `navigate` and `dismiss` |
| `data-field-caps` attribute | the type's Expectation as JSON, `{fieldName: max | null}`: a bound field block (one carrying `fieldName`) shows its n/max badge (the blocks bound to that name / the max; `n` alone when null) and an unbind × that emits one `patch-block {fieldName: null}`, as LiveView Beta's Properties row. Absent: field blocks unchanged (1.13.0) |
| `data-vocabulary` attribute | a field's block declaration (its `blocks`) as JSON: the slash menu and toolbar offer only what it declares, and an edit that brings in anything else (a node, heading level, list kind or mark) is a no-op. Read on every edit. Absent: nothing refused |
| `data-constraints` attribute | a paper's constraint declarations as JSON (`[{ kind, role, presence, count, position, locked }]`): a remove or move that takes a kind below its count or out of its place is a no-op. Read on every edit |
| `data-locked-tail` attribute | `"true"`: the block after this run is locked, so an edit that grows the run at its end is a no-op. Read on every edit |
| `data-dataset`, `data-token`, `data-scope-prefix`, `data-picker-browse` attributes | the scope the canvas hands the picker elements it mounts (Host-supplied pieces): the dataset they search, the token the media picker uploads with, the API prefix they fetch under, and `"false"` to keep the value without a browser |
| `data-media-strings`, `data-reference-strings` attributes | the `data-strings` the canvas gives each media and reference picker |
| `blocks` property | the run, an array of blocks (a non-array is read as `[]`). Before mount it is stashed; after mount it re-seeds the editor outside undo history, drops any in-flight batch and resets the diff baseline. Read, it is that baseline (the run last seeded, acknowledged or applied), not the live document: `recoverySnapshot()` reads the live one |
| `acknowledgedSaves` property | `true` (strictly) opts into the acknowledged save protocol below. Default `false` |
| `liveRemote` property | `true` (strictly) applies server blocks while the author edits, block by block (Live remote blocks, 1.15.0). Default `false`: deferred until the author releases the editor |
| `flushKeepsSource` property | `true` (strictly): `flushPendingChanges()` in Markdown source mode commits the text and keeps source mode open, and `applyServerBlocks` reaches a source textarea with no unsaved text (1.20.0). Default `false`: the flush leaves source mode and a server apply waits for the exit, as before 1.20.0 |

All ten properties (`blocks`, `acknowledgedSaves`, `liveRemote` and the seven callbacks) may be
set before the element upgrades; `connectedCallback` reclaims them through the setters.

The canvas also reads these on an ancestor, or on a carrier element in its page:

| Attribute | Where | Effect |
|---|---|---|
| `data-server-insert` | the canvas or an ancestor | present: terminal, stage, image and equation picks emit `bp-server-insert` (Outbound) |
| `data-paper-container-kind` | nearest ancestor | `"figure"`: the run is a Figure's one content block (Enter cannot split or remove it, source mode is refused); `"document"`: the run is the paper's top level |
| `data-paper-doc-key` | the nearest `.bp-paper-editor` ancestor | the document key `captureResumeFocus()` remembers and `restoreResumeFocus()` checks; with no such root, resume focus never arms |
| `data-paper-masters` | an element inside the nearest `.bp-paper-editor` ancestor; ignored on a canvas with `data-vocabulary` | the paper's masters, `[{ id, title, tier, block_type }]`: each is a "Masters" row in the slash menu, picked as `bp-master-insert` |
| `data-expected-fields` | first element carrying it in the document | the expected fields, `[{ name, type?, label?, max? }]`: an "EXPECTED" slash group whose picks insert a bound field block; a field drops out at its `max`, counted on `.bp-paper-edit-field[data-field-name]` |
| `data-field-name` | on each `.bp-paper-edit-field` in the document | the field's name; the slash menu counts the field blocks on screen by it |
| `data-theme` | the canvas or an ancestor (`<html>` in most hosts) | `"dark"` or `"light"`: the stylesheet's theme (Styling) |
| `data-bp-theme` | an ancestor | `"iris"`, `"fjord"`, `"evergreen"`, `"ember"`, `"charple"` or `"neutral"`: the accent family the stylesheet paints with |
| `data-paper-palette` | an ancestor | `"legacy"`: the public reader keeps its legacy palette, so embeds and the stylesheet paint no `.bp-paper-surface` island; `"article"` or absent: they do |

Three host classes carry these: `.bp-paper-editor`, the root a host renders around the
canvas (resume focus, masters, `data-paper-doc-key`); `.bp-paper-edit-field`, a
bound field's wrapper (`data-field-name`); and `.bp-paper-surface`, the canonical
reader-style ancestor whose palette server-painted Canvas rows inherit without
starting a nested fallback-token island.

### Host callbacks

Optional properties. Each may return its value or a Promise of it; unset (or
`null`) means the feature stays off.

| Property | Signature | Unset |
|---|---|---|
| `wikilinkSource` | `(query) => [{ title, id, type }]` | the `[[` menu never opens |
| `tagSource` | `(query) => [name, ...]` (strings) | the `#` menu never opens |
| `linkPreviewSource` | `({ kind, href, target, docId, alias }) => { title?, excerpt?, href?, subtitle?, badge?, missing? } \| null` | the hover card shows the address only |
| `wikilinkResolve` | `(docId) => { title?, missing? } \| null` (1.17.0) | a document link shows its stored words |
| `mediaUploader` | `(file) => url \| { src?, url?, alt? }` | a pasted or dropped image shows `no media uploader is connected` |
| `mediaPicker` | `({ kind: "insert" \| "replace", current: { src, alt } \| null }) => { src, alt?, width? } \| null` | an Image insert is the empty image block, and images offer no Select |
| `editBlockObject` | `({ type, title, inline, fields, value, error }) => value \| null` | declared objects are edited in the canvas's own popover |

The menus drop a result that arrives after a newer query or after close. In the
`[[`/`@` and `#` menus, Enter picks the highlighted row; once the result for the
current query has come back empty, a bare Enter closes the menu and breaks the line
as usual (Shift, Mod or Alt+Enter still stay with the menu), and a line break ends
the query (1.16.0). While that result is still coming, Enter waits with the menu, even if an
older query's empty result is on screen. A `wikilinkSource` or `tagSource` that
throws or rejects reads as no match (1.16.0). A
`linkPreviewSource` that throws or rejects is ignored. For a `link`, `kind`/`href`
are set; for a `wikilink`, `kind`/`target`/`docId`/`alias` are. A returned `href`
becomes the address `bp-canvas-open-link` reports. For a `wikilink`, a returned
`subtitle` replaces the card's `[[target]]` line (an empty one hides it) and `badge`
shows beside the title (the document's type). A wikilink's `missing: true` (1.17.0) says
its target is gone: the card and the pill hide Open, and every link to that target
(the same `docId`, or the same `target` when it has none) carries `data-missing` on its
`span[data-wikilink]` until an answer object without it says the target is back; `null`, a
throw or a rejection changes nothing. Select it with `span[data-wikilink][data-missing]`; a
link split by other marks is several such spans, each marked. In edit mode the card's Remove drops
the whole link (or document link) from its run, keeping the words. `mediaUploader` gets one
`File` per image (`image/*` only); a result with no `src`/`url` (or a throw) marks
the image with the error message instead. `mediaPicker` is the host's own image
dialog (upload or library): an Image insert (slash menu, palette, `insertBlock`)
opens it for the new block, and each image's Select opens it for that image
(the canvas carries `data-media-picker` while one is set, which shows Select). Its
answer becomes the image's `src`, and `alt` / `width` when given; an insert and its
pick are one undo step. The `src` goes through the reader's URL allowlist (`safeUrl`:
http(s), mailto, tel, relative, `#`); one it refuses (`javascript:`, `data:`,
protocol-relative), a blank `src`, `null` or a throw leaves the image as it was.

`wikilinkResolve` (1.17.0) answers `{ title?, missing? }` for a document link's target. It
is asked once per `docId` in the run (and for each link added later), and the canvas keeps
each answer until `refreshWikilinks()` asks every link again. A link whose words are its
stored `target` and that has no `alias` (as a `[[` pick writes it) shows the answered `title`
in place of its words; an aliased link, or one over the author's own words, keeps them. The
canvas paints the title and never writes it: the body, every op and every save keep the
stored words byte-identical, and painting emits nothing. After a rename or a delete the host
calls `refreshWikilinks()` (setting the property again does the same); what is painted stays
until each answer lands. A painted link reads as one unit in edit mode: an arrow (or
Shift+arrow) steps over it, Backspace at its end or Delete at its start removes it whole with
any modifier (one undo step; a word or line delete never eats the text beside it), and a caret
that lands inside shows the stored words, which is what an edit there changes. Read mode never
shows them. The title keeps the link's other marks (bold, italic), and a copy or cut carries
the stored words.
`{ missing: true }` marks the link as `linkPreviewSource`'s does. A bare string, `null`, an
empty title, any other value, a throw or a rejection shows the stored words; an answer from
before the last refresh is dropped; `null` as the property clears every painted title and
mark. Find and `state()` read the stored words.

A typed `[[Title]]` (1.17.0) or a pasted one (1.18.0) becomes a document link only when `wikilinkSource(Title)`
returns a row whose `title` equals `Title`, ignoring case, and that has an `id`. It is
written as a `[[` pick writes it: the row's `title` as the words and `target`, its `id` as
`docId`. `[[Title|words]]` (1.19.0) asks for `Title` alone and, on a match, is written the
same way with `words` as its `alias` and its words; `[[|words]]` and `[[Title|]]` stay text and
ask nothing. In either element's `[[` menu, `[[Title|words` searches `Title` alone and a pick
writes `words` as the link's words and `alias` (empty `words` writes the title, no alias);
`[[|words` searches nothing, and `@` keeps its whole query. Typing asks when the closing `]]` is typed. A paste asks once per distinct title in
the pasted text (ignoring case), for at most 20 titles; later titles stay text. Only the paste
event's own changes are read, so a server apply in the same task is not. A Markdown paste (a
heading, list, quote, table, fence, rule or inline Markdown link) sends each `[[Title]]` and
`[[Title|words]]` through the same rule, as text. With no `wikilinkSource`, a Markdown paste
writes them as links with no `docId`. Anything else leaves the text as it was: no matching row, a throw or a
rejection, an edit to the brackets before the answer lands, text inside inline code or a
link (typed or pasted), and no `wikilinkSource`. Text that arrives any other way (`blocks`,
`applyServerBlocks`, undo) is never asked about. The links of one typing or one paste land
together, as one undo step after the text's own, so Mod+Z brings back the brackets.

`editBlockObject` is the host's own editor for an object the field declares (a
block under `blocks.of`, an inline object under `blocks.inline`): set, every insert
and edit of one asks it instead of opening the popover — the slash and palette
pick, Enter or a double-click on a block or chip, and a server refusal of a save.
It gets the kind (`type`, `title`, `inline`, its declared `fields` as declared) and
the current `value` (`{ type }` for a new one; a block's `id` and undeclared keys
included), plus `error` (`{ field, message }`, or `null`) when asked again. Only the
declared fields are taken from the answer (`null`, `undefined` or `""` removes
one); `type`, `id` and undeclared keys stay as stored. A required field left
empty asks again with `{ field, message: "Required" }`, its `value` what the host
answered. `null` or a throw inserts
or changes nothing. The canvas still owns where the object lands and the undo step.

### Outbound (canvas → host)

All events are `bubbles: true, composed: true`. Detail shapes:

| Event | When | `detail` |
|---|---|---|
| `bp-ready` | once, after a successful mount (not on mount failure). A note's paint hole that mounts later sends its own from inside the canvas (Paint holes) | `{ blockCount }`; `null` from a paint hole |
| `bp-canvas-ops` | on debounced edit (300ms), at an IME compositionend, or a flush/resend (`pagehide` flushes); while an IME composes, only the composing run is held back | `{ ops, seq?, conflictBlocks? }` |
| `bp-noop` | an emit whose edits diff to zero ops | none |
| `bp-canvas-open-link` | the hover card's Open, **cancelable** | `{ kind: "link"\|"wikilink", href, target, docId, alias }` (each `string \| null`) |
| `bp-canvas-mount-failed` | the run could not be painted | `{ stage: "create"\|"seed", message, blockIds }` |
| `bp-canvas-node-failed` | a picker field (`field-image`, `field-reference`) could not be built | `{ blockId \| null, type, message }` |
| `bp-save-master` | block menu "Save as master" (Studio masters carrier only) | `{ block_id }` |
| `bp-master-insert` | a Masters pick from the slash menu | `{ master_id, after_id, mode?: "linked" }` |
| `bp-server-insert` | a `terminal`, `stage`, `image` or `equation` pick, only when the editor or an ancestor carries `data-server-insert` (the host inserts it); without it they insert in the canvas | `{ type, after_id }` |
| `bp-canvas-selection` | the local selection changed, at most once per animation frame | `{ anchor: Point, head: Point }`, or `null` when blurred or none (see Shared carets) |
| `bp-selection-change` | the toolbar state changed, at most once per animation frame | `state()` (see Toolbar commands) |
| `bp-canvas-history` | the undo history changed depth (1.10.0), at once | `{ kind, count, undo, redo }` (see Toolbar commands) |
| `bp-canvas-link-request` | with `format-bubble="off"`: Mod+K on a selection, or Edit on the link card. Cancelable; the host opens its own link input and sets the link with `toggleMark("link", { href })` | `{ href }`, the selection's current link or `null` |
| `bp-canvas-comment-ranges` | an edit moved or dropped a comment range, at most once per animation frame | `commentRanges()` (see Comment ranges) |
| `bp-canvas-comment-click` | a click inside a comment range | `{ id }`, the innermost range there |
| `bp-canvas-wikilink-click` | a primary click on a document link, in edit and read mode (1.15.0). **Cancelable**: `preventDefault()` also prevents the click's default | `{ docId, target, alias, metaKey, ctrlKey, shiftKey, altKey }` (`docId`, `target`, `alias` each `string \| null`) |
| `bp-canvas-remote-held` | with `liveRemote`: `applyServerBlocks` did not apply a block over the author's unsaved typing or removal (1.15.0). Once per block and remote version | `{ blockId, remote }`, the server's block, or `null` when the server removed it |

`ops` is a non-empty array of: `patch-block { id, patch }`, `replace-block { id,
block }`, `insert-after { afterId, block }`, `append-block { block }`,
`remove-block { id }`, `move-block { id, after }` (`after` is `null` for the
head). `seq` is present only with `acknowledgedSaves`. `conflictBlocks` is present
when the batch overlaps a server snapshot the canvas deferred (see
`applyServerBlocks`). `after_id` is the nearest block the server already holds,
or `null`.

`bp-canvas-open-link`: if no listener calls `preventDefault()` and `kind` is
`link`, the canvas opens `href` in a new window (`noopener,noreferrer`). A
wikilink has no default.

Escape: with no canvas menu open (slash, `[[`, `#`, `:`, the palette), a bare
Escape keydown bubbles out of the canvas with `defaultPrevented` false, so the
host can act on it (leave the editor, close a pane). With a menu open the canvas
closes it and prevents the default (1.15.0; before it, ProseMirror prevented every
Escape).

Mod+Enter (Cmd or Ctrl, 1.17.0): the canvas edits nothing. The keydown bubbles out with
`defaultPrevented` false, so the host can act on it (follow the link under the caret); if the
host leaves it alone, the browser's own newline is held back too. Before 1.17.0 it inserted a
line break, saved as a `"\n"` in the text.

`bp-canvas-mount-failed`: the editor is hidden, the run is painted read-only in a
`.bp-canvas-mount-failed` fallback, the element gets `data-mount-failed="true"`,
and it stays read-only. `blockIds` are the ids of the run it could not open.

`bp-canvas-node-failed` is dispatched from inside the canvas and reaches it by
bubbling; that one field is painted read-only and the rest of the run edits.

### Acknowledged saves

With `acknowledgedSaves = true`, one batch is in flight at a time. Each
`bp-canvas-ops` carries `seq` (a per-element counter starting at 1). Edits made
while a batch is in flight stay in the editor and go out after it settles. The
three methods taking `seq` return `false` and do nothing when `seq` is not the
in-flight batch.

| Method | Effect | Returns |
|---|---|---|
| `acknowledgeOps(seq, saved)` | `saved === true`: advance the baseline to the batch's snapshot and emit any queued edits. Anything else: keep the batch in flight for a byte-identical retry | `true` only when `saved === true` was applied |
| `discardInflightOps(seq, refusal?)` | drop the batch without advancing the baseline; the next diff carries the refused change. Queued edits emit now. `refusal` `{ reason }`: when the batch carried an inline object the field dialog just saved, the dialog opens again on it with `reason` on the field it names | `true` when dropped |
| `resendPendingOps()` | nothing in flight: re-diff the live document against the saved baseline and emit. Never resends discarded ops verbatim | `true` when a batch was emitted |
| `rebaseSafe(seq, serverBlocks)` | whether the in-flight batch `seq` can be resent unchanged on `serverBlocks`, a newer version another session saved: its ops address blocks by id and touch nothing that writer changed | boolean |
| `localEditsRebaseSafe(serverBlocks)` | the same test over everything the canvas holds: the batch in flight and the edits not yet sent. `true` means no conflict to show yet | boolean |
| `identifyOpsRequest(seq, requestId, previousRequestId = null)` | bind the host's request id to the in-flight batch, for matching its echo. Rebinding to a different id requires `previousRequestId` to name the current one | `true` when bound |

Without `acknowledgedSaves` the canvas emits fire-and-forget batches and relies
on `applyServerBlocks` echoes to advance its baseline.

### Sync methods

| Method | Effect | Returns |
|---|---|---|
| `applyServerBlocks(blocks, echoMeta?)` | apply confirmed server blocks. Deferred while the author is focused or composing (with `liveRemote`, applied block by block instead: Live remote blocks); with `flushKeepsSource`, in source mode deferred only while the textarea holds unsaved text, otherwise the textarea shows the change: only the blocks it touched are rewritten (the writer's own Markdown stays as typed elsewhere), each end of the selection moves with its block by id (through a change to that block: before it stays, after it moves with the text, inside it goes to the change's end; in a deleted block, to the end of the nearest block a typed letter only lengthens, looking back first; in blank lines above the first block it stays; in blank lines after a block, it stays in them as they travel with that block; never between the halves of a surrogate pair). The writer's blank lines above the first block always stay; those after the last block always travel with it, plus one blank line when a block now follows; those after any other block travel with it when they hold a blank line, when the next block is kept and still its neighbour, or when it ends the text, a selection is kept only while it holds the same text and otherwise collapses where its end went, and the textarea's native undo history is reset (1.20.0); recognised as the canvas's own echo when it matches the in-flight or acknowledged snapshot. Reads unread DOM typing first. `echoMeta`: `{ mode?: "own"\|"own-stale", requestId? }` | nothing |
| `applyServerBlocksIfIdle(blocks)` | apply now only if nothing is focused, composing, in source mode or pending. Throws `TypeError` on a non-array when it would apply | `true` when applied |
| `resolveConflictWithServerBlocks(blocks)` | the user's "use latest": drop pending and in-flight state and take `blocks` | nothing |
| `flushPendingChanges()` | commit node-view inputs, unread DOM typing and any debounced edit, or the text committed around an open IME composition, now. In source mode it parses the Markdown, sends the change and leaves source mode; with `flushKeepsSource` source mode stays open with the textarea, its caret, selection and native undo untouched, and a block keeps its id across flushes, including a block first typed in source mode (1.20.0). A block whose kind changes into one it cannot be turned into (a paragraph an open fence makes code) is removed and inserted, not patched | `true` when it emitted a batch |
| `hasPendingChanges()` | reads unread DOM typing first; then debounced, in-flight, queued, an open IME composition, unsaved source text or a pending note | boolean |
| `recoverySnapshot()` | the live document for a reconnect halt | `{ mode: "rich"\|"markdown", blocks?, raw_source?, raw_editor_document?, serialization_error? }` |
| `focusBlock(id)` | place the caret in the top-level block `id`; an id not yet in the run is retried on the next external apply within 5s | `true` when placed |
| `selectBlock(id)` | select the top-level image or object block `id` as a click on its card does (1.12.0); text typed onto a selected card on a `block-cards` canvas is dropped, Backspace/Delete still remove it | `true` when selected |
| `refreshWikilinks()` | ask `wikilinkResolve` again for every document link, after a rename or a delete (1.17.0) | nothing |
| `focusFirstBodyBlock()` | caret into the first unlocked block (editable only) | `true` when placed |
| `focusSelection()` | focus the editing surface where its selection already is, as focusing `.ProseMirror` did (1.22.0) | `true` when it has focus; `false` unmounted |
| `captureResumeFocus()` | before the host makes the page inert or moves the canvas (a reconnect, a halt): remember that the author is typing here. Arms only in rich, editable mode with focus inside and a `.bp-paper-editor[data-paper-doc-key]` root; focus moving elsewhere cancels it | `true` when armed |
| `restoreResumeFocus()` | after: put the caret back, only if armed, the same editor, root and document key, nothing inert, and focus on `<body>` | `true` when restored |
| `toMarkdown({ blocks, baseUrl, placeholder }?)` | Markdown for export (1.23.0, below). Reads only: no op, no flush, in read-only mode too | a string |
| `toggleSourceMode()` | switch between rich text and Markdown source (editable only; refused inside a Figure) | nothing |
| `sourceMode` (getter) | whether the Markdown source textarea owns input (1.20.0) | boolean |

Unread DOM typing: when a keystroke and a focus change fall in one task,
ProseMirror's blur leaves the DOM change unread for 20 ms. `flushPendingChanges`,
`hasPendingChanges` and `applyServerBlocks` read it first (1.15.0), so a flush
saves it and a server apply cannot overwrite it. Hosts no longer reach into
`view.domObserver`.

### Markdown export (1.23.0)

`toMarkdown()` returns the run as Markdown a person reads: the document on screen,
unsaved typing included (in source mode, the textarea's text as blocks), or the
saved `blocks` before mount. It is one way. Source mode's Markdown parses back to
the same blocks and carries what Markdown cannot say as an HTML comment; this one
does not parse back and writes no comment.

| Option | Effect |
|---|---|
| `blocks` | convert these blocks instead of the run. Needs no mount, so a host can convert the blocks it keeps outside any canvas on an element it only created |
| `baseUrl` | relative image and link addresses become absolute against it. Default `document.baseURI` |
| `placeholder` | the placeholder line's words, `%{block}` being the block's name (its type as words, in English). Default `%{block}: not included in Markdown export` |

```
heading, paragraph, list, checklist, quote, code, table,
divider, image, link, diagram (mermaid fence), equation ($$)   ─► Markdown's own form (GFM)
callout, note                                                  ─► a quote with a bold label
steps                                                          ─► a numbered list, each step's blocks under it
tabs, columns, section, expandable, figure, card, terminal     ─► a bold label, then their blocks in order
sheet                                                          ─► its snapshot as a table
field blocks                                                   ─► **Label:** value
any other block                                                ─► > [Chart: not included in Markdown export]
                                                                  then one quoted line per text it holds
```

Blocks are separated by one blank line. A mark Markdown lacks (underline, highlight,
sub, sup) keeps its text; a document link keeps its words; an empty paragraph is
left out. No block is dropped without a line.

### Save echoes

With `acknowledgedSaves`, an acknowledged batch waits for its echo: the host's
`applyServerBlocks` call with the saved blocks. Until it arrives, every other
snapshot is queued behind it (without `liveRemote`, nothing new appears). A host
that saves somewhere other than Barkpark (a local replica) still echoes: after it
stores the batch, it hands the stored blocks back with
`{ mode: "own", requestId }`, the id it bound with `identifyOpsRequest`. The
stored blocks may hold more than the batch (another writer's merged blocks); the
canvas takes them as the newest authority. A host that never echoes leaves the
batch waiting, and the canvas applies no later snapshot (with `liveRemote`, only
that batch's blocks wait).

### Live remote blocks (1.15.0)

With `liveRemote = true`, `applyServerBlocks` takes the server's blocks into the
live document while the author edits, in one transaction outside undo history:

```
remote block the author does not hold     ─► applied now; selection and caret map
the caret's block, nothing unsaved in it  ─► applied now; the caret stays in it
a block with unsaved typing, remote differs ─► the author's text stays;
       bp-canvas-remote-held { blockId, remote }; retried at release
```

The author holds a block when they changed it since the last saved baseline
(typed, split, inserted or removed it), when its batch is acknowledged but not
yet echoed, or when the caret is in it and the snapshot removes it. Text a
remote writer puts at the caret lands after the caret. The next batch carries the
author's held blocks against the baseline they typed from, and `conflictBlocks`
names the snapshot, so a host merging three ways sees both versions.

A held snapshot stays pending. The canvas retries it when the author releases the
editor, a batch is acknowledged, or a debounce ends with nothing to send: blocks
no longer held apply then. The next own echo or snapshot replaces it, as without
`liveRemote`. The whole snapshot waits, as without `liveRemote`, while a batch is
in flight, an IME composes, source mode is open, a field outside ProseMirror (a
note, the link row, a node-view input) has focus, or the snapshot reorders blocks
the author holds.

### Find and replace

The host draws the bar; the canvas finds and highlights. `state` is `{ query,
count, index, caseSensitive }` (`index` is `-1` with no active match). Before
mount `findSet`/`findState` return `{ query: "", count: 0, index: -1 }` and
`findNext`/`findPrev` return `{ count: 0, index: -1 }`.

| Method | Returns |
|---|---|
| `findSet(query, { caseSensitive = false }?)` | `state`; the match nearest the caret becomes active and is selected |
| `findNext()` / `findPrev()` | `state`, active match moved by one (wraps) |
| `findState()` | `state` |
| `findClear()` | nothing |
| `replaceCurrent(text)` | `state` after replacing the active match (read-only: unchanged `state`) |
| `replaceAll(text)` | `{ replaced, ...state }`, one transaction (read-only: `replaced: 0`) |

### Toolbar commands

For a host that draws its own toolbar (a field's chrome). Each command acts on
the current selection (the one on screen: `run`, `can` and `state` first read a DOM
selection change the browser has not yet reported, so a press right after
Shift+Arrow covers the whole selection) and returns `true` when it applied; unmounted or read-only
it returns `false` and does nothing. Each runs the transaction the canvas's own
surfaces run (the format bubble, the block menu's Turn into, the palette's
Insert), so a press is one undo step and the same ops on the wire. Commands
less than 500 ms apart group into one undo step, as typing does. Such a host usually sets
`format-bubble="off"` (Inbound) and answers `bp-canvas-link-request` with its own link input.

| Method | Effect |
|---|---|
| `toggleMark(mark, { href }?)` | `mark`: `strong`, `em`, `code`, `underline`, `strike`, `highlight`, `link`, `wikilink`. `wikilink` takes `{ docId, target? }`: a link to that document over the selection (`docId` must be a document id — letters, digits, `.`, `_`, `-`, `:` — or the command is `false`; the server refuses anything else in a field's write path) (`target` defaults to the id; the canvas's own picks put the document's title there), and without a `docId` it clears the document link in place. A field admits it when it declares `link`'s sibling `internalLink` (Sanity's link to a document), which portable-doc stores as this `wikilink`. Resolution reads only the rendering document's dataset and workspace, so a `docId` from elsewhere renders as an unresolved link. `link` with an `href` sets the link over the selection's link range; without one it clears the link there. Only the reader's allowlist links (`http`, `https`, `mailto`, `tel`, a relative or in-document address, `#`): anything else (`javascript:`, `data:`, a protocol-relative `//`) returns `false`, `can()` is `false`, and the format bubble's link row refuses it the same way |
| `setBlockStyle(style)` | `normal`, `h1`–`h6`, `blockquote`. A quote keeps the block's id and text; in a field canvas it is the quote kind the field admits (its pullquote when `blockquote` maps there), as `> ` makes |
| `toggleList(kind)` | `bullet` or `number`. Off a list: makes one. In a list of the other kind: converts it, keeping the list's id. In a list of that kind: lifts the item out |
| `insertBlock(type, { level }?)` | any type the canvas's slash menu offers here (narrowed to the field's vocabulary). Inserts after the caret's block, an empty paragraph is replaced; a declared object block opens its fields first, a type the host builds on the server emits `bp-server-insert` |
| `undo()` / `redo()` | one step of the canvas's own history, as Mod+Z / Shift+Mod+Z in it (1.10.0). For a host that keeps one undo across its form and this canvas, with `bp-canvas-history` |
| `insertInline(type)` | a declared inline object (the field's `blocks.inline`), at the caret, as the slash pick does: its field editor opens first (the popover, or the host's `editBlockObject`) and its answer puts the object in; a cancel inserts nothing. `true` when the editor opened. Only inside text the field writes in (not a code block) |
| `run(command, args?)` | the same, by name: `toggleMark` `{ mark, href? }`, `setBlockStyle` `{ style }`, `toggleList` `{ kind }`, `insertBlock` `{ type, attrs? }`, `insertInline` `{ type }`, `undo`, `redo`. An unknown command is `false` |
| `can(command, args?)` | whether `run(command, args)` would apply now, without applying it. `false` for what the field's vocabulary forbids (its veto would drop the edit) |
| `state()` | the active state, below |

`state()` is `{ marks, blockStyle, list, link, wikilink, selection }`:

- `marks`: the active marks, by the names above.
- `blockStyle`: the caret's textblock (`normal`, `h1`–`h6`, `blockquote`), or `null` in another block.
- `list`: `bullet` or `number` when the caret is in such a list, else `null`.
- `link`: `{ href }` when the selection is in a link, else `null`.
- `wikilink`: `{ target, docId }` when the selection is in a document link, else `null`.
- `selection`: `{ empty, inBlockType }`; `inBlockType` is the portable-doc type of the top-level block, or `null`.

Before mount it is `{ marks: [], blockStyle: null, list: null, link: null,
wikilink: null, selection: { empty: true, inBlockType: null } }`.

`bp-selection-change` (bubbles, composed) fires when that state changes (a
selection move, a stored mark, a block turned into a heading), at most once per
animation frame. Its `detail` equals `state()`.

`bp-canvas-history` (bubbles, composed; 1.10.0) fires at once, inside the transaction,
whenever the canvas's undo history changes depth. Its `detail` is `{ kind, count, undo,
redo }`: `kind` is `"step"` (a new undo step, which also ends what could be redone;
typing within 500 ms of the last is the same step), `"undo"` or `"redo"` (one taken
here, by Mod+Z / Shift+Mod+Z or `undo()` / `redo()`), or `"clear"` (the history gone,
as on a remount); `count` is how many steps moved; `undo` and `redo` are the depths
after. Depths alone can't tell a redo from a step typed right after an undo; `kind`
does. `can("undo")` / `can("redo")` say whether a step is there. Remote edits and the
canvas's own bookkeeping never add a step.

### Shared carets

`Point` is `{ blockId, path?, offset }`. `blockId` is the innermost block with a
server id (the id ops use). `path` is present only below it, one `name[i]` per
level: `items[i]` (list item), `rows[i]` then `cells[i]` (table, head row
included), `steps[i]` / `tabs[i]`, `children[i]` otherwise; a list item's own
text adds no segment. `offset` counts UTF-16 units of that node's text, an
inline atom or hard break counting as one.

| Method | Effect | Returns |
|---|---|---|
| `setRemoteSelections(list)` | replace the remote set: `[{ id, name, color, anchor: Point, head: Point }]`. Each draws a caret bar with a `name` label in `color`, plus a translucent range when `anchor` ≠ `head`. `[]` clears; set before mount, it waits for the editor. It never moves the local selection, even a Shift+Arrow the browser has not yet reported | nothing |

Remote selections are decorations: no ops, no history entry, and the local
caret never moves. They map through local typing and `applyServerBlocks`; an
end whose block was replaced is found again by its Point, and an entry with an
end whose block or path is gone is dropped silently. `color` is plain CSS color
syntax (anything else is grey); `name` is text. Classes: `.bp-remote-caret`,
`.bp-remote-caret__label`, `.bp-remote-selection`, colored by
`--bp-remote-color`, which the canvas sets on each from `color`.

A host relays both halves through editor presence: post the event's `detail`
as `selection` on `POST …/presence/:dataset/focus`, and hand the other
sessions' entries to `setRemoteSelections` (`docs/api/presence.md`).

### Comment ranges

A comment on a span of text (Sanity's inline comments). The host owns the
comments; the canvas paints their spans and keeps them on their text. Ends are
`Point`s, as in Shared carets.

| Method | Effect | Returns |
|---|---|---|
| `setCommentRanges(list)` | replace the set: `[{ id, anchor: Point, head: Point, active? }]`. Each paints `.bp-comment-range` over its span, carrying `data-comment-id`, plus `.bp-comment-range--active` when `active`. A span that resolves empty is skipped. `[]` clears; set before mount, it waits for the editor | nothing |
| `commentRanges()` | the live set as mapped through edits, in document order | `[{ id, anchor, head, text }]`, `anchor` the start and `head` the end; `text` is the span's plain text |
| `commentsInSelection()` | the ranges the selection overlaps (a caret strictly inside one counts) | `string[]` of ids |

Comment ranges are decorations: no ops, no history entry, the local caret never
moves. Each maps inward through local typing and `applyServerBlocks`: text typed
at either edge stays outside the range, text typed inside it grows it. An end
whose block was replaced is found again by its `Point`. A range whose text is all
deleted, or whose block or path is gone, is dropped, and `commentRanges()` no
longer lists it. When an edit moves or drops a range the canvas fires
`bp-canvas-comment-ranges` so the host can save the new `Point`s.

### Recipe: an HTTP host

A host outside Phoenix (barkpark-studio, any SPA) saves the canvas over HTTP with
the events and methods above. It adds no surface, so the contract version is
unchanged. The canvas emits ops in the server's DocPatchOp shape (`{ op:
"patch-block", id, patch }` …), and two routes take them as they are:

| Route | Body | Success |
|---|---|---|
| `POST <scope>/v1/data/doc/:ds/:type/:id/ops` | `{ ops, ifRev }` | `{ result: { results, rev } }` |
| `POST <scope>/v1/data/doc/:ds/:type/:id/fields/:field/ops` | `{ ops, ifRev }` | `{ result: { field, blocks, rev } }` |

Both need a write token and `ifRev` (the document's `_rev`). Both apply the batch
whole or not at all. A stale `ifRev` answers `412 precondition_failed` with
`error.details.actual`, the current rev. The server compares `ifRev` under a
per-document lock held until the batch commits, so of two batches fenced on the
same rev only one can advance it. An ordinary batch with no net change
returns `no_op: true` and keeps the revision. On either batch route, the
author's explicit recovery can send `"fence": true`. If the content is
identical, the server records a `fence` revision and returns `fenced: true`
with the new rev. A content change still makes just one ordinary write.
The boolean flag always requires the exact `ifRev`.

Read the starting `blocks` and `_rev` with
`GET <scope>/v1/data/doc/:ds/:type/:id?perspective=raw`. A document's blocks
are `result.blocks`, a field's are `result[field]`. Seed `canvas.blocks` from
that read and nothing else: a non-paper document's blocks are projected from its
fields (ids such as `synth-body-p-3`), and an op naming any other id answers
`422 invalid_op`.

The host turns on `acknowledgedSaves`, so one batch is in flight at a time and
edits made meanwhile wait. The echo's `_rev` becomes the next `ifRev`. A queued
edit can overlap a remote change in the previous save's echo even when
`ifRev` is current. Before each batch's first POST, check for
`event.detail.conflictBlocks`. If present, only send the batch if
`canvas.rebaseSafe(seq, conflictBlocks)` returns `true`.

On each 412, read the document again and call
`canvas.rebaseSafe(seq, readBlocks(doc))` while the batch is in flight. Only
retry if it returns `true`, up to three times. Send the same ops with the
`_rev` from that read. Another writer may have saved again since the 412,
so `details.actual` alone cannot tell you whether the edits overlap.

If either check fails, the host calls `onError` with `code: "conflict"` and
keeps the batch pending. The example displays an alert. A custom `onError` must
tell the author visibly that saving has paused and their draft is unsaved.
Their draft stays on screen and further typing waits behind it.
To use the server version, ask the author
before calling `canvas.resolveConflictWithServerBlocks(error.serverBlocks)`.
To keep their edits, let them review and merge the draft with the latest blocks
before saving.

After a successful POST, read the document while the batch is still in flight.
Pass its blocks to the canvas as the save's own echo, correlated by request id,
then acknowledge the batch. The echo lets the canvas detect overlaps with edits
the author made while waiting.

If that read fails, the server has already saved the batch. Keep it in flight
without acknowledging or resending it. Show the author that later edits are
waiting. The example offers to retry the read. A custom `onError` should offer a
Retry button that calls `error.retryRead()` for `code: "echo_unavailable"`.
Each failed attempt provides a new retry. Only a successful read releases the
queue, and the host checks the next batch against the recovered blocks before
sending it, even if the canvas supplied no `conflictBlocks`.

Keep every unconfirmed batch in flight, including on blur. A refused or
interrupted POST, a missing save receipt, a failed read after a 412 or an
exhausted retry limit pauses saving. Dropping the batch would let a deferred
server snapshot replace the draft. The example shows a Retry save button.
For `code: "save_unconfirmed"`, a custom host should offer `error.retrySave()`.
After a definite refusal, Retry save drops the refused batch and immediately
diffs the current canvas against the saved baseline, including any corrections.

A timeout, lost response or server error can leave a write in progress. On
Retry save, keep the batch pending and read the document. If the revision
still matches the POST's `ifRev`, the write could still commit. Tell the
author the save is unconfirmed. Retry save only checks again. Also offer
**Save current version** (`error.saveCurrent()`) so an author whose request
never arrived can save without waiting for somebody else to edit.

Only that explicit choice can start a replacement write. Read again first.
If the revision is still unchanged, flush local input and build fresh patches
from the live canvas. Include even reverted fields so the batch is nonempty
after a full undo. Check for overlapping remote edits and send `fence: true`
with the revision just read. The server's lock lets only one of the two writes
advance that revision. If the original wins, reconcile it as below, including
after a 412. If the replacement wins, a late original gets a 412.

Keep the old batch protected until a fresh echo shows an advanced revision
and the replacement values. Only install that echo if the live draft still
matches the version the author chose. If they edited again in the meantime,
show a conflict and keep their newer draft. This example handles changes to
fields on existing blocks. Structural changes and fields it cannot represent
as patches require review.

If the revision advanced before replacement, check that every field of
every original block patch is present with its requested value. When they
all match and the canvas confirms the rebase is safe, use the read as the
echo and acknowledge the batch so the canvas diffs later edits against
what was saved. A complete undo is then a new edit.
If the read fails, retry only the read. If the result is ambiguous, including
structural operations, show a conflict and keep the draft for review.

<!-- http-host:begin -->
```js
function connectCanvasOverHttp(canvas, {
  opsUrl, readUrl, readBlocks, rev, headers = {}, onError,
}) {
  const buttons = [];
  const clearButtons = () => buttons.splice(0).forEach((button) => button.remove());
  const report = onError ?? ((error) => {
    if (error.retryRead && window.confirm(error.message + " Retry the read?")) return error.retryRead();
    if (!error.retryRead) window.alert(error.message);
    const retry = error.retrySave ?? error.retryRead;
    if (!retry) return;
    const action = (label, run) => {
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = label;
      button.onclick = () => { clearButtons(); run(); };
      buttons.push(button);
    };
    action(error.retrySave ? "Retry save" : "Retry read", retry);
    if (error.saveCurrent) action("Save current version", error.saveCurrent);
    canvas.after(...buttons);
  });
  let connected = true;
  let ifRev = rev;
  let recoveredBlocks = null;
  let requests = 0;
  canvas.acknowledgedSaves = true;
  const send = (url, init = {}) =>
    fetch(url, { credentials: "same-origin", ...init, headers: { "content-type": "application/json", ...headers } });
  const post = (ops, revision, { fence } = {}) =>
    send(opsUrl, { method: "POST", body: JSON.stringify({ ops, ifRev: revision, fence }) });
  const read = async () => {
    try {
      const res = await send(readUrl, { cache: "no-store" });
      if (!res.ok) return null;
      const doc = (await res.json()).result;
      if (typeof doc?._rev !== "string" || !doc._rev) return null;
      const blocks = readBlocks(doc);
      return Array.isArray(blocks) ? { blocks, rev: doc._rev } : null;
    } catch {
      return null;
    }
  };

  const conflict = (serverBlocks, rev) =>
    Object.assign(new Error("Conflicting edits. Saving paused. Your draft is unsaved."), {
      code: "conflict", serverBlocks, rev,
    });
  const requireSafeRebase = (seq, serverBlocks, revision) => {
    if (canvas.rebaseSafe(seq, serverBlocks) !== true) throw conflict(serverBlocks, revision);
  };

  const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
  const landed = (ops, blocks) => ops.every(({ op, id, patch }) => {
    const block = blocks.find((b) => b.id === id);
    return op === "patch-block" && block && Object.entries(patch).every(([key, value]) =>
      same(block[key], value));
  });
  const currentPatches = (ops, blocks, server) => {
    const base = canvas.blocks;
    if (blocks?.length !== base.length || server.length !== base.length) return null;
    // Include reverted keys even when the live diff against the old baseline is empty.
    const touched = new Map();
    for (const { op, id, patch } of ops) {
      if (op !== "patch-block") return null;
      if (!touched.has(id)) touched.set(id, new Set());
      for (const key of Object.keys(patch)) touched.get(id).add(key);
    }
    const patches = [];
    for (const [i, before] of base.entries()) {
      const draft = blocks[i], remote = server[i];
      if (draft.id !== before.id || draft.type !== before.type || remote?.id !== before.id ||
          remote.type !== before.type) return null;
      const keys = touched.get(before.id) ?? new Set();
      for (const key of Object.keys({ ...before, ...draft })) {
        if (!same(before[key], draft[key])) keys.add(key);
      }
      if (!keys.size) continue;
      const patch = {};
      for (const key of keys) {
        if (draft[key] === undefined ||
            (!same(remote[key], before[key]) && !same(remote[key], draft[key]))) return null;
        patch[key] = draft[key];
      }
      patches.push({ op: "patch-block", id: before.id, patch });
    }
    return patches.length ? patches : null;
  };

  const onOps = (event) => {
    const { ops, seq, conflictBlocks } = event.detail;
    const requestId = `http-${++requests}`;
    const current = () => connected && canvas.identifyOpsRequest(seq, requestId);
    const retryDraft = () => {
      if (current() && canvas.discardInflightOps(seq)) canvas.resendPendingOps();
    };
    const save = async () => {
      if (!current()) return;
      let uncertainRev;
      try {
        const snapshot = conflictBlocks ?? recoveredBlocks;
        if (snapshot) requireSafeRebase(seq, snapshot, ifRev);
        let revision = ifRev;
        for (let attempt = 0; ; attempt++) {
          // Read again after every 412.
          if (attempt > 0) {
            const doc = await read();
            if (!current()) return;
            if (!doc) throw new Error("Could not read the latest revision");
            requireSafeRebase(seq, doc.blocks, doc.rev);
            revision = doc.rev;
          }
          if (attempt > 3) throw new Error("Too many revision changes");
          uncertainRev = revision;
          const res = await post(ops, revision);
          if (res.status === 412 || res.status === 422) uncertainRev = null;
          if (res.status === 412) continue;
          if (res.status !== 200) throw new Error(`ops unconfirmed: ${res.status}`);
          const receipt = (await res.json())?.result;
          if (typeof receipt?.rev !== "string" || !receipt.rev) throw new Error("Missing save revision");
          break;
        }
      } catch (error) {
        if (!current()) return;
        if (error?.code === "conflict") return report(error);
        let retry;
        return report(Object.assign(new Error("Save unconfirmed. Your draft is still here.", { cause: error }), {
          code: "save_unconfirmed",
          retrySave: uncertainRev ? () => (retry ??= reconcile({ uncertainRev })) : retryDraft,
        }));
      }
      return reconcile({ retrying: false });
    };
    const saveCurrent = async (doc, previous) => {
      const { blocks } = canvas.recoverySnapshot();
      const patches = currentPatches(previous?.patches ?? ops, blocks, doc.blocks);
      if (!patches || !canvas.rebaseSafe(seq, doc.blocks)) return report(conflict(doc.blocks, doc.rev));
      // Even a lost replacement response needs a read. A 412 means another
      // write won between the check and the POST, so check the prior attempt.
      const res = await post(patches, doc.rev, { fence: true }).catch(() => null);
      if (res?.status === 412) return reconcile({ uncertainRev: doc.rev, replacement: previous });
      return reconcile({ uncertainRev: doc.rev, replacement: { blocks, patches } });
    };
    const reconcile = async ({ retrying = true, uncertainRev, replacement, replace = false }) => {
      if (!current()) return;
      const doc = await read();
      if (!current()) return;
      if (!doc) {
        let retry;
        const message = uncertainRev ? "Could not verify the save. Your draft is pending."
          : "Saved, but refresh failed. Later edits are waiting.";
        return report(Object.assign(new Error(message), {
          code: "echo_unavailable", retryRead: () => (retry ??= reconcile({ uncertainRev, replacement })),
        }));
      }
      if (uncertainRev) {
        if (replace || replacement) canvas.flushPendingChanges();
        if (doc.rev === uncertainRev) {
          if (replace) return saveCurrent(doc, replacement);
          // Checking again and replacing are mutually exclusive author choices.
          let retry;
          return report(Object.assign(new Error("Save still unconfirmed. Your draft is pending."), {
            code: "save_unconfirmed",
            retrySave: () => (retry ??= reconcile({ uncertainRev, replacement })),
            saveCurrent: () => (retry ??= reconcile({ uncertainRev, replacement, replace: true })),
          }));
        }
        if (replacement) {
          if (!landed(replacement.patches, doc.blocks) ||
              !same(canvas.recoverySnapshot().blocks, replacement.blocks)) {
            return report(conflict(doc.blocks, doc.rev));
          }
          // Acknowledging seq would install the old batch's snapshot instead.
          ifRev = doc.rev;
          recoveredBlocks = null;
          canvas.resolveConflictWithServerBlocks(doc.blocks);
          return;
        }
        if (!landed(ops, doc.blocks) || !canvas.rebaseSafe(seq, doc.blocks)) {
          return report(conflict(doc.blocks, doc.rev));
        }
      }
      ifRev = doc.rev;
      recoveredBlocks = retrying ? doc.blocks : null;
      canvas.applyServerBlocks(doc.blocks, { mode: "own", requestId });
      canvas.acknowledgeOps(seq, true);
    };
    return save();
  };
  canvas.addEventListener("bp-canvas-ops", onOps);
  return () => {
    connected = false;
    clearButtons();
    canvas.removeEventListener("bp-canvas-ops", onOps);
  };
}
```
<!-- http-host:end -->

`src/__canvas_http_host.test.mjs` runs this block against the real canvas.

### DOM a host may read

The canvas writes these for a host to read or select; every other class and
attribute inside it is internal.

| Attribute | On | Holds |
|---|---|---|
| `data-bp-id` | each top-level block's DOM | the block's id (`[data-bp-id="p-1"]`) |
| `data-bp-role` | a locked block's DOM | its template role (`[data-bp-role="title"]`) |
| `data-wikilink` | a document link's `span` | present; the span also carries `target` (the stored words), `docid` and `alias` |
| `data-missing` | a document link's `span` | present while its target is gone (Host callbacks) |
| `data-media-picker` | the canvas | present while `mediaPicker` is set |
| `data-mount-failed` | the canvas | `"true"` after `bp-canvas-mount-failed` |
| `data-comment-id` | a `.bp-comment-range` span | the range's `id` |
| `data-bp-fleet-id` | a server-painted block's node | the block's id (Paint holes) |
| `data-bp-fleet-body` | the paint hole inside it | present |

Public classes: `.bp-remote-caret`, `.bp-remote-caret__label`, `.bp-remote-selection`
(Shared carets), `.bp-comment-range`, `.bp-comment-range--active` (Comment ranges)
and `.bp-canvas-mount-failed` (Outbound).

### Paint holes

Server-painted blocks (fleet blocks, notes, technical blocks, task lists, embeds and
figures) render a hole the host fills with the reader's HTML:

```
<div data-bp-fleet-id="b7">            ← the block's node, keyed by id
  <div data-bp-fleet-body> … </div>    ← the hole
</div>
```

The host finds `[data-bp-fleet-id="<id>"] [data-bp-fleet-body]` and dispatches a
cancelable `bp-fleet-paint` on the hole with `detail: { html, sourceBlock }`. A node
that paints itself cancels it and paints `html` itself: a fleet block whose text edits
in place, and a note (only when `sourceBlock` is the note it holds). If nobody
cancels, the host sets the hole's `innerHTML`. Painting is display only: no op, no history, and the baseline never
sees it. A note's hole that mounts after the host painted sends a detail-less
`bp-ready` up through the canvas, so the host can paint again.

## Host-supplied pieces

What the bundle expects the page to provide. Without each, the named feature
degrades and the rest works.

| Piece | The canvas uses | Without it |
|---|---|---|
| `<bp-media-picker>` element | created for `field-image` blocks and card media, with attributes `value`, `dataset`, `scope-prefix`, `data-token`, `data-strings`, `chrome="ghost"`; reads and sets `value`, calls `openBrowser()` (true when the browser opened) then `openFileDialog()`, listens for a bubbling `bp-change` `{ value }` | an undefined element shows nothing to pick with |
| `<bp-reference-picker>` element | created for `field-reference` blocks and embeds, with attributes `value`, `dataset`, `scope-prefix`, `ref-type`, `data-strings`; reads and sets `value`, listens for `bp-change` `{ value }` | the same |
| `window.BarkparkPaperMermaid` | `runMermaid.call({ el })` on a diagram's figure, to draw its preview | the diagram shows its source only |
| `data-strings` | the canvas's English words to the host's (Inbound) | English |
| `/assets/bp-paper-editor.css` | the self-inject path (Styling) | set `BP_PAPER_EDITOR_NO_INJECT` and load the stylesheet yourself |

The canvas also reaches into the pickers' own DOM: `.bp-mp-empty` and `.bp-mp-browse`
(media) and `.bp-ref-search-input` (reference). A picker that renames them loses the
canvas's focus handling.

## Build identity

Both element classes carry three statics:

| Static | Value |
|---|---|
| `CONTRACT_VERSION` | this document's version, `"1.23.0"`. `<bp-paper-editor>` had it before 1.21.0 |
| `EDITOR_VERSION` | since 1.21.0: the npm package version, `package.json`'s `version` (today `"0.1.0-alpha.2"`). It is not bumped per contract release |
| `BUILD_SHA` | since 1.21.0: 12 hex of the sha-256 over esbuild's version and every input file of the bundle. The same source builds the same bytes and sha; a change to a test leaves it alone. Build options are not hashed: `npm run build` and `npm run build:dev` give the same sha and different bytes. `null` where `src/contract.js` runs unbuilt (plain Node, `dist/contract.js`) |

```js
const { CONTRACT_VERSION, EDITOR_VERSION, BUILD_SHA } = customElements.get("bp-paper-canvas");
```

`src/contract.js` exports the same three.

## Host profiles

```
host-profile/surface.json   what this build offers (declared) and keeps to itself (internal); npm run sync:barkpark:write writes it
host-profile/check.mjs      node check.mjs <profile.json> [surface.json]; no dependencies
host-profile/<host>.json    one per host: Barkpark's studio, reader and web live here, each app keeps its own
```

A profile names its host (`host`) and lists the files it embeds the editor from
(`sources`, relative to `root`, which is relative to the profile's folder), the contract
names they use (`uses`, keyed like the Surface index), contract names they use for
something of their own (`notEditor`, such as `history.state`), the internal names
they still touch, each with a reason (`internals`), whether the host paints fleet
blocks (`fleet`) and the lowest contract it needs (`minContract`). `check.mjs` fails
on an undeclared use, an undeclared reach-in, a listed name no source uses, or a
missing key or source. An
app copies `check.mjs` and `surface.json` from one Barkpark commit (`surface.json`'s
`build` names the bundle) and runs the check in its own test. The checker moves
home with the editor at R5.

## Surface index

Every name a host may use, by kind, and the names a host supplies for the canvas to
use (`picker`, `mermaid`: Host-supplied pieces). CSS tokens are in Styling.
`src/__contract_truth.test.mjs` fails when:

- this table and `index.d.ts` disagree, either way (tokens: every backticked
  `--paper-*`/`--bp-*` name in this file against `BpPaperThemeToken`);
- either element has a public prototype member, static, or own property on a newly
  created or a connected (mounted) element (no leading `_`) that is not declared,
  or lacks a declared member;
- a declared event is never dispatched (inbound: never listened for), a declared
  DOM attribute is never written, a declared attribute, class, token or global
  never appears in the source with comments stripped, matched on name boundaries,
  or a name the host supplies is never used;
- the source dispatches an event, listens by a literal name for an event that is
  not a DOM event, or reads a `data-*` attribute or `bp-*` class off an ancestor or
  the document (`closest(…)`, `document.querySelector(…)`, a CSS selector that
  starts with an attribute), that is neither declared nor on the test's short list
  of editor-internal names nor a reach-in listed by kind (Known reach-ins);
- the source reads an attribute off its own element, a parent or the document
  root (`getAttribute`, `hasAttribute`, `getAttributeNode`, `getAttributeNS`,
  `hasAttributeNS`, `attributes[…]`, `dataset.x`, `dataset["x"]`, `"x" in
  dataset`, a destructured `dataset`, `matches`, `closest`; receivers `this`,
  `parentElement`, `parentNode`, `offsetParent`, `getRootNode()`, and
  `.documentElement`, `.body`, `.getElementById(…)`, `.querySelector(…)`,
  `.querySelectorAll(…)` on `document` or `ownerDocument`; `?.` counts as `.`
  anywhere in the chain, and a chain wrapped over lines is joined), or a
  stylesheet selector names one (anywhere in it, also inside `@supports
  selector(…)` and `@scope (…)`), that is not declared, written by the build or
  the reader, a global HTML attribute, editor-internal or a reach-in;
- an upstream token in Styling is no longer read by the stylesheet.

What the scan does not see, so a review has to: a stored reference or an alias of
`this` (`const host = this.parentElement; host.getAttribute(…)`), a computed
attribute or event name (`getAttribute(name)`, `` addEventListener(`${x}`) ``,
`this[prop]`), a loop over `attributes`, `getAttributeNames()` or the dataset's
keys (`Object.keys(this.dataset)`), an `on*` handler property, and a public
property first set after mount. It does not read the hosts; a host checks
its own sources against `host-profile/surface.json`, whose groups are `declared`
and `host` (index.d.ts), `reachIns` (the table below), `reader` (PortableDoc's page
vocabulary: the classes and `data-*` the reader writes, which a host may style)
and `internal` (the rest of what the build writes; members only those of the two
element classes).

| Kind | On | Names |
|---|---|---|
| static | both | `BUILD_SHA`, `CONTRACT_VERSION`, `EDITOR_VERSION` |
| member | canvas | `acknowledgedSaves`, `acknowledgeOps`, `applyServerBlocks`, `applyServerBlocksIfIdle`, `blocks`, `can`, `captureResumeFocus`, `commentRanges`, `commentsInSelection`, `discardInflightOps`, `editBlockObject`, `findClear`, `findNext`, `findPrev`, `findSet`, `findState`, `flushKeepsSource`, `flushPendingChanges`, `focusBlock`, `focusFirstBodyBlock`, `focusSelection`, `hasPendingChanges`, `identifyOpsRequest`, `insertBlock`, `insertInline`, `linkPreviewSource`, `liveRemote`, `localEditsRebaseSafe`, `mediaPicker`, `mediaUploader`, `rebaseSafe`, `recoverySnapshot`, `redo`, `refreshWikilinks`, `replaceAll`, `replaceCurrent`, `resendPendingOps`, `resolveConflictWithServerBlocks`, `restoreResumeFocus`, `run`, `selectBlock`, `setBlockStyle`, `setCommentRanges`, `setRemoteSelections`, `sourceMode`, `state`, `tagSource`, `toMarkdown`, `toggleList`, `toggleMark`, `toggleSourceMode`, `undo`, `wikilinkResolve`, `wikilinkSource` |
| tag | canvas | `bp-paper-canvas` |
| tag | editor | `bp-paper-editor` |
| tag | picker | `bp-media-picker`, `bp-reference-picker` |
| member | picker | `openBrowser`, `openFileDialog`, `value` |
| attribute | picker | `chrome`, `data-strings`, `data-token`, `dataset`, `ref-type`, `scope-prefix`, `value` |
| member | mermaid | `runMermaid` |
| member | editor | `applyTableProjection`, `block`, `flushPendingChanges`, `focusSelection`, `hasPendingChanges`, `resolveConflictWithServerBlock`, `tableMutationResult`, `tagSource`, `trackTableMutation`, `waitForTableSettlement`, `wikilinkSource` |
| attribute | canvas | `block-cards`, `data-constraints`, `data-dataset`, `data-field-caps`, `data-locked-tail`, `data-media-strings`, `data-picker-browse`, `data-reference-strings`, `data-scope-prefix`, `data-token`, `data-vocabulary`, `editable`, `format-bubble`, `mention-trigger` |
| attribute | editor | `data-block`, `data-editor-mode`, `editable` |
| ancestor attribute | canvas | `data-bp-theme`, `data-expected-fields`, `data-field-name`, `data-paper-container-kind`, `data-paper-doc-key`, `data-paper-masters`, `data-paper-palette`, `data-server-insert`, `data-strings`, `data-theme` |
| DOM attribute | canvas | `alias`, `data-bp-fleet-body`, `data-bp-fleet-id`, `data-bp-id`, `data-bp-role`, `data-comment-id`, `data-media-picker`, `data-missing`, `data-mount-failed`, `data-wikilink`, `docid`, `target` |
| event | canvas | `bp-canvas-comment-click`, `bp-canvas-comment-ranges`, `bp-canvas-history`, `bp-canvas-link-request`, `bp-canvas-mount-failed`, `bp-canvas-node-failed`, `bp-canvas-open-link`, `bp-canvas-ops`, `bp-canvas-remote-held`, `bp-canvas-selection`, `bp-canvas-wikilink-click`, `bp-master-insert`, `bp-noop`, `bp-ready`, `bp-save-master`, `bp-selection-change`, `bp-server-insert` |
| event | editor | `bp-error`, `bp-local-change`, `bp-noop`, `bp-op`, `bp-ready`, `bp-slash-insert` |
| inbound event | canvas | `bp-change`, `bp-fleet-paint` |
| global | window | `BarkparkPaperMermaid`, `BP_PAPER_EDITOR_NO_INJECT` |
| class | canvas | `bp-canvas-mount-failed`, `bp-comment-range`, `bp-comment-range--active`, `bp-remote-caret`, `bp-remote-caret__label`, `bp-remote-selection` |
| host class | canvas | `bp-paper-edit-field`, `bp-paper-editor`, `bp-paper-surface` |

## Host census (2026-10-31)

What each host used on its main branch that day (barkpark `3885f4d7`, barkdown
`91fbcd64`, barkever `6ae43f5`, barkpark-studio `98c387db`), found by grepping each
app for the editor's members, attributes, events, classes, tokens and globals. No
test reads the hosts; each app's own check is later work. Reach-ins are in the next
section.

| Host | Members and statics | Attributes | Events | Other |
|---|---|---|---|---|
| Studio (`bp-paper-editor-hooks.js`, `paper_editor.ex`, `field_inputs.ex`, `root.html.heex`) | canvas: `blocks`, `acknowledgedSaves`, `mediaUploader`, `wikilinkSource`, `tagSource`, `acknowledgeOps`, `identifyOpsRequest`, `discardInflightOps(seq, {reason})`, `resolveConflictWithServerBlocks`, `hasPendingChanges`, `rebaseSafe`, `localEditsRebaseSafe`, `captureResumeFocus`, `restoreResumeFocus`, `applyServerBlocks`, `focusBlock`, `setRemoteSelections`, `recoverySnapshot`, `flushPendingChanges`; editor: `block`, `flushPendingChanges`, `hasPendingChanges`, `resolveConflictWithServerBlock`, `applyTableProjection`, `trackTableMutation`, `tableMutationResult`, `waitForTableSettlement`, `wikilinkSource`, `tagSource` | canvas: `data-dataset`, `data-token`, `data-scope-prefix`, `data-picker-browse`, `data-media-strings`, `data-reference-strings`, `data-locked-tail`, `data-constraints`, `data-vocabulary`; ancestors: `data-server-insert`, `data-strings`, `data-paper-container-kind`, `data-paper-doc-key`, `data-expected-fields`, `data-paper-masters`, `data-field-name`, `data-theme`, `data-bp-theme`; editor: `data-block`, `data-editor-mode` | listens: `bp-op`, `bp-local-change`, `bp-noop`, `bp-canvas-ops`, `bp-slash-insert`, `bp-save-master`, `bp-master-insert`, `bp-server-insert`, `bp-canvas-selection`, `bp-canvas-open-link`, `bp-ready`, `bp-error`; dispatches `bp-fleet-paint` | `.bp-paper-editor`, `.bp-paper-edit-field`; `BP_PAPER_EDITOR_NO_INJECT`, `BarkparkPaperMermaid`; upstream tokens |
| Reader edit mode (`bulldocs.html.heex`, `bulldocs_live.ex`) | as Studio (same hooks) | as Studio, plus `data-paper-palette` on `<main>` | as Studio | its own `BarkparkPaperMermaid`; `--tok-reading-font`, `--dur-1` |
| web/ | editor: `block` | editor: `editable="false"`; `data-theme`, `data-bp-theme` | — | the self-inject path; `--dur-1`, `--font-mono` |
| Barkdown | canvas: `blocks`, `acknowledgedSaves`, `acknowledgeOps`, `applyServerBlocks`, `applyServerBlocksIfIdle`, `discardInflightOps`, `resendPendingOps`, `resolveConflictWithServerBlocks`, `hasPendingChanges`, `flushPendingChanges`, `recoverySnapshot`, `findSet`, `findNext`, `findPrev`, `findState`, `findClear`, `replaceCurrent`, `replaceAll`, `wikilinkSource`, `tagSource`, `linkPreviewSource`, `mediaUploader` | `editable`; `data-theme` on the canvas | `bp-canvas-ops`, `bp-canvas-open-link` | `BP_PAPER_EDITOR_NO_INJECT`; 23 upstream `--tok-*` |
| Barkever | canvas: `blocks`, `acknowledgedSaves`, `flushKeepsSource`, `wikilinkSource`, `linkPreviewSource`, `wikilinkResolve`, `refreshWikilinks`, `identifyOpsRequest`, `acknowledgeOps`, `applyServerBlocks`, `flushPendingChanges`; static `CONTRACT_VERSION` | `editable`, `mention-trigger`, `data-vocabulary`; ancestors `data-strings`, `data-theme`; reads `data-wikilink`, `docid`, `target`, `data-missing`, `data-bp-id` | `bp-canvas-ops`, `bp-canvas-open-link`, `bp-canvas-wikilink-click` | `BP_PAPER_EDITOR_NO_INJECT`; about 41 theme tokens, `--tok-reading-font` |
| barkpark-studio | canvas: the sync set, `can`, `run`, `state`, `undo`, `redo`, find and replace, `setRemoteSelections`, `setCommentRanges`, `commentRanges`, `commentsInSelection`, `selectBlock`, `focusFirstBodyBlock`, `editBlockObject`, `mediaPicker`, `mediaUploader`, `linkPreviewSource`, `wikilinkSource`, `recoverySnapshot`, `resendPendingOps`, `applyServerBlocksIfIdle`, `discardInflightOps(seq, {reason})`; static `CONTRACT_VERSION` | `block-cards`, `format-bubble`, `data-field-caps`, `data-vocabulary`, `editable`; ancestors `data-strings`, `data-paper-masters`, `data-theme`; reads `data-bp-id`, `data-comment-id` | about 13, among them `bp-canvas-history`, `bp-canvas-link-request`, `bp-canvas-comment-click`, `bp-selection-change`, `bp-canvas-node-failed`, `bp-ready` and the master events; dispatches `bp-fleet-paint` | `.bp-paper-editor`; `--tok-reading-font` |

## Known reach-ins

Hosts touched these on 2026-10-31. They are not contract: they can change in any
version, and none is made public here. Each host's profile (Host profiles) lists
the ones it still makes, with a reason; 1.22.0's `focusSelection()` replaces the
focus reach-ins.

| Reach-in | Who | Where |
|---|---|---|
| `canvas._editor` (the TipTap editor: `state.doc`, `state.selection`) | Barkdown | `app/renderer/src/tabs/paper.js:162,413`; 136 uses in `app/tests` |
| `[contenteditable="true"].editor.view.domObserver` `forceFlush()` / `flush()` | Barkever | `app/src/lib/canvas-load.ts:26` (the flush, pending and apply methods read unread typing since 1.15.0) |
| `.ProseMirror` (focus, presence, styling) | Barkdown, Barkever, barkpark-studio | Barkdown `paper.js:22,127,663`, `index.js:813`, `paper-notion.css`; Barkever `editor.css:38`; barkpark-studio `PortableDocEditor.tsx:429`, `styles.css`, 47 lines in `e2e/` |
| `[contenteditable="true"]` inside an element, to focus it | Barkever | `app/src/ui/BodyCanvas.tsx:33` (Studio's moved to `focusSelection()` in 1.22.0) |
| `bp-flush-node` dispatched on every `[data-bp-type]` node | Barkdown | `paper.js:67` (`flushPendingChanges()` does this) |
| `[data-bp-id] > li:nth-child(n)` (a list item's DOM) | Barkever | `app/src/ui/BodyCanvas.tsx:157` |
| internal classes restyled by host CSS | Studio, Barkdown, barkpark-studio | Studio `bp-paper-editor-shell.css` (175 classes, the editor half of the shell); Barkdown `paper-notion.css` (32) and `vendor/bp-paper-popups.css` (31): slash menu, format bubble, link preview, command palette, block handle and menu, code and note nodes; barkpark-studio `styles.css` (29): block handle and menu, field chrome, image and object cards, inline object dialog, link pill, format bubble, slash menu |
| `.bp-paper-format` (the format bubble) as an Escape veto | Studio | `components.ex:829` `data-escape-veto` |
| `textarea.bp-canvas-code-area` | Barkdown | `index.js:813` |
| `.bp-canvas-readonly-chip` written into a paint hole | Studio | `bp-paper-editor-hooks.js:4533` |
| `applyTaskPreviews(previews)`, probed with `typeof` | Studio | `bp-paper-editor-hooks.js:4500`; no element has it, so the call never runs |

The other way round, the editor's stylesheet styles host DOM it does not own:

| Reach-in | Host | Where |
|---|---|---|
| `[data-block-id]`: dark-mode overrides for server-painted blocks | Studio, the reader | `src/styles.css` |
| `[data-bp-paper-conflict]`: the conflict banner, and its `[data-conflict-detail]` and `[data-conflict-message]` | Studio (`bp-paper-editor-hooks.js`) | `src/styles.css` |

The same reach-ins by kind, for `host-profile/surface.json` (`reachIns`) and the
truth test. Private members and internal classes from the rows above are read off
the build into surface.json's `internal`; this table holds the names the build does
not show as its own:

| Kind | Names |
|---|---|
| member | `domObserver`, `pmViewDesc` (ProseMirror's view internals) |
| expando | `editor` (TipTap's editor, set on the contenteditable) |
| attribute | `data-block-id`, `data-bp-paper-conflict`, `data-conflict-detail`, `data-conflict-message` |
| class | `bp-mp-browse`, `bp-mp-empty`, `bp-ref-search-input` (the pickers' own DOM, Host-supplied pieces) |
| event | `bp-flush-node` |

## Invariants

`convert.js` is pure and frozen; the patch-block op shape is stable; one TipTap
`Editor` per element; events are additive (a host may ignore any it doesn't use).
