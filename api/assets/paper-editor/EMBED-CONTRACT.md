# `<bp-paper-editor>` and `<bp-paper-canvas>` — Embed Contract (v1.29.0)

The normative spec of the editor's host seam. `<bp-paper-editor>` and
`<bp-paper-canvas>` are framework-neutral custom elements: any host (the LiveView
hook, a React `useEffect`, plain JS) drives them through exactly the surfaces
below. This documents what `src/index.js` and `src/canvas/index.js` implement;
`src/contract.js` pins the version.

`BpPaperEditor.CONTRACT_VERSION === "1.29.0"` (also exported as `CONTRACT_VERSION`).
Build identity, the Surface index of every name below, a dated census of what each
host uses, and the reach-ins hosts still make are at the end.

1.1.0 adds the `<bp-paper-canvas>` surface. The `<bp-paper-editor>` surface is
unchanged from 1.0.0. 1.2.0 adds the canvas's toolbar commands, `state()` and
`bp-selection-change`. 1.3.0 adds the canvas's `format-bubble` attribute and
`bp-canvas-link-request`. 1.4.0 adds the `mediaPicker` host callback. 1.5.0 adds the `editBlockObject` host callback. 1.6.0 adds the `insertInline` toolbar command. 1.7.0 adds the `wikilink` toolbar mark (a declared `internalLink`) and `state().wikilink`. 1.8.0 adds comment ranges. 1.9.0 adds `subtitle` and `badge` to `linkPreviewSource` and Remove on the link card. 1.10.0 adds the `undo`/`redo` toolbar commands and `bp-canvas-history`. 1.11.0 adds the `block-cards` attribute. 1.12.0 extends it to declared object blocks and adds `selectBlock(id)`. 1.13.0 adds the `data-field-caps` attribute. 1.14.0 makes `block-cards` draw the link card as Sanity's annotation pill. 1.15.0 adds the `liveRemote` property, `bp-canvas-remote-held` and `bp-canvas-wikilink-click`; for every host, a bare Escape is no longer default-prevented, and the flush, pending and apply methods read typing the DOM holds but ProseMirror has not read yet. 1.16.0 adds the `mention-trigger` attribute, closes an unmatched picker on Enter, and themes the picker with `--paper-picker-*`. 1.17.0 adds the `wikilinkResolve` callback and `refreshWikilinks()` (a document link's live title), lets `linkPreviewSource` answer `{ missing: true }` (marked by `data-missing`), links a typed `[[Title]]` that `wikilinkSource` knows, leaves Mod+Enter to the host, and keeps the picker's footer on one line. 1.18.0 links a pasted `[[Title]]` too. 1.19.0 links `[[Title|words]]` as an alias pick, typed, pasted or picked from the `[[` menu. 1.20.0 adds the `flushKeepsSource` property (a source-mode flush commits the Markdown and keeps source mode open; a server apply reaches a source textarea with no unsaved text) and the `sourceMode` getter; for every host, a block whose kind changes into one it cannot be turned into is sent as a remove and an insert. 1.21.0 adds the `CONTRACT_VERSION`, `EDITOR_VERSION` and `BUILD_SHA` statics on both elements (Build identity), and declares what hosts already used: the editor's modes and members, the canvas's host attributes, rebase and resume-focus methods, paint holes, the DOM a host reads, and the pieces a host supplies. 1.22.0 adds `focusSelection()` on both elements, so hosts stop focusing `[contenteditable]` or `.ProseMirror` inside them, and each host's use is checked against its profile (Host profiles). 1.23.0 adds the canvas's `toMarkdown()` (Markdown export).

1.24.0 adds `data-paper-packs`. By default the canvas offers only inserts that the public PortableDoc validator accepts.
1.25.0 adds seed-bound recovery and scoped conflict resolution on the canvas.
1.26.0 adds host slash menus and block move and table commands.
1.27.0 adds the attributes a host turns the canvas's typing helpers, block handle and shortcuts off with: `typing-rules`, `block-handle`, `palette-key`, `markdown-key`, `duplicate-key`, `move-key`, and `helpers` for them all. In a field without tables or lists, a pasted table or nested list keeps every word.
1.28.0 makes the `table` command, and the canvas's own table buttons, act on the row and column the caret is in. Before, they took the last one and added at the end.
1.29.0 adds "Try again" to an image whose upload failed: `mediaUploader` can be called again with the same `File`.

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
| `hasPendingChanges()` | a debounced op, a table structure change not yet settled, or a table draft kept unsent after `table_draft_incompatible` (until a later version fits it and it is sent, `resolveConflictWithServerBlock()`, or the element leaves the page) | boolean |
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
| `bp-error` | bad `data-block` JSON; in card-body and table modes, a server shape the editor cannot edit (the draft stays, editing stops, and until it can be edited again a line under the block tells the reader so, in the words of `data-strings`) | `{ error, raw }`, or `{ code, error }` with `code` `card_body_source_unsupported`, `table_source_unsupported` or `table_draft_incompatible` |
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
| `slash-menu` attribute | `"host"` sends slash choices to the host. `"off"` disables slash menus. Remove it for the built-in menu. Changing modes closes any open list. |
| `format-bubble` attribute | `"off"` hides the floating format bubble, for a host that draws its own toolbar (Toolbar commands). Observed: setting or clearing it after mount drops or brings back the bubble. With it off, Mod+K and the link card's Edit fire `bp-canvas-link-request` instead |
| `block-cards` attribute | present: an image block is a card, as Sanity's block object: its file name and a … menu (Edit opens its alt, URL and width; Remove takes the block out, one undo step) over the picture. Absent: the picture alone. CSS only, so setting it after mount works at once (1.11.0). A declared object block (a field vocabulary's `of`, e.g. a callout) is a card too: a 33 px tile with its icon, its preview title, and a … with Edit (its own dialog) and Remove (1.12.0)  From 1.14.0 the link card is Sanity's annotation pill there: it follows the caret (not the pointer), shows above the link, names the annotation by its schema title (`blocks.annotations[].title`; else "Link", or "Internal Link" for a document link), and offers Edit and Remove, plus Open for a document link only |
| `mention-trigger` attribute | the literal `"off"` (any other value, or none, keeps `@`): `@` stays plain text and only `[[` opens the `wikilinkSource` menu. Absent: `@` opens it too, at the block start or after a space or `(`/`[`, and the query runs to the caret across spaces (multi-word titles). Per element, and read on every keystroke, so setting it after mount works at once (1.16.0) |
| `typing-rules` attribute | `"off"`: what is stored is what was typed. Any other value, or none, keeps the canvas's typing rules: replaced characters (`--`, `...`, `->`, `(c)`, `1/2`, quotes), Markdown shorthands (`# `, `- `, `1. `, `[ ] `, `> `, `---`, a code fence, `> [!note] `, `**bold**`, `*italic*`, `` `code` ``, `==mark==`, `~~strike~~`), a link made of a typed address or `[[Title]]`, a link that takes in the letter typed straight after it, and the `:` emoji menu. Pasted plain text then goes in as it is too (an empty line starts a new paragraph, a single line break stays one): it is not read as Markdown, and no address or `[[Title]]` in it becomes a link. Pasted HTML, the format bubble, the shortcuts and the commands are unchanged. Read on every keystroke, so setting it after mount works at once (1.27.0) |
| `block-handle` attribute | `"off"` takes away the plus button and the grip beside a block, with the grip's menu and drop line, for mouse, touch and keyboard; no element is left. Observed: setting or clearing it after mount works at once in an editable canvas (1.27.0) |
| `palette-key`, `markdown-key`, `duplicate-key`, `move-key` attributes | each `"off"` gives one shortcut to the host: Mod+P (command menu), Mod+Shift+M (Markdown view, to open and to close), Mod+D (duplicate the block), Mod+Shift+Up and Down (move the block). Mod is Ctrl or Cmd. The canvas and its editor then do nothing with the key and do not prevent its default, and the keydown bubbles out. Only the key goes: `toggleSourceMode()`, the `moveBlock` command and the block menu still work. Read on every key press, so a change after mount works at once (1.27.0) |
| `helpers` attribute | `"off"`, for a host that wants only the text: the same as `"off"` on each of the six attributes above, `format-bubble` and `slash-menu`, where the host sets none itself (`helpers="off" typing-rules="on"` keeps the typing rules). It does nothing of its own. Observed: setting or clearing it after mount works at once. The menus of a source the host sets (`wikilinkSource`, `tagSource`) are not part of it (1.27.0) |
| `data-strings` attribute | on the canvas or an ancestor (`<bp-paper-editor>` reads it too): a JSON map from the canvas's English words to the host's (`{"Link to page": "Link to note", "No matching pages": "No matching notes"}`); a word it leaves out stays English, and a map that is not JSON is ignored. Read when the canvas or the editor connects; one map serves the page, and `<bp-paper-editor>` adds its words to it without removing any. The picker's words are `Link to page` (its label, also the `#` menu's), `Searching…` and `No matching pages`, and its footer's `insert link`, `navigate` and `dismiss` |
| `data-field-caps` attribute | the type's Expectation as JSON, `{fieldName: max | null}`: a bound field block (one carrying `fieldName`) shows its n/max badge (the blocks bound to that name / the max; `n` alone when null) and an unbind × that emits one `patch-block {fieldName: null}`, as LiveView Beta's Properties row. Absent: field blocks unchanged (1.13.0) |
| `data-vocabulary` attribute | a field's block declaration (its `blocks`) as JSON: the slash menu and toolbar offer only what it declares, and an edit that brings in anything else (a node, heading level, list kind or mark) is a no-op. A paste keeps its words: what the field does not hold becomes paragraphs, and in Markdown pasted as plain text its characters stay as written (1.27.0). Read on every edit. Absent: nothing refused |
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
| `data-paper-packs` | the canvas or its nearest declaring ancestor | JSON array of the document’s pack names. Omit for core plus both public packs (`developer-docs`, `data-viz`). An empty or malformed declaration gives core only. The slash menu, command palette and `insertBlock` offer Sheet with `sheets`, field blocks with `schema-fields`, and the Live dashboard preset needs both `tasks` and `data-viz`. The host must persist the declaration with the document. |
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
| `mediaUploader` | `(file) => url \| { src?, url?, alt? }` | a pasted or dropped image shows `no media uploader is connected`. An image that failed has "Try again", which calls `mediaUploader` once more with the same `File` (1.29.0). A failed file upload with only a generated filename shows an error but has no draft to save. Active uploads and authored image fields still guard exit. |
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
The picker follows the image ID, including a verified provisional ID through
its first stamp. Without a stable ID the canvas shows a message and skips the
picker. Switching seeds, editing the image, accepting its server value or
opening another picker for it invalidates the earlier answer.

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
| `bp-error` | pending input could not be projected. Recovery keeps the raw values | `{ code: "pending_input_projection", error }` |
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
| `bp-canvas-slash-menu` | On the canvas with `slash-menu="host"`, for each query or pack refresh. Call `preventDefault()` to present the menu. | `{ input, rect, query, empty, items, composing, dismiss, signal }`. Use the focused element for keys and ARIA, the caret rect for position and the localized empty text when there are no rows. Each item has a group, label and `choose()` command. Call `dismiss()` to keep the text. Remove the menu when the signal aborts. Old choices expire on close, selection change or a new offer. |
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
| `resolveConflictWithServerBlocks(blocks)` | accept the entire current run, including local-only IDs, and take `blocks` | nothing |
| `flushPendingChanges()` | commit node-view inputs, unread DOM typing and any debounced edit, or the text committed around an open IME composition, now. In source mode it parses the Markdown, sends the change and leaves source mode; with `flushKeepsSource` source mode stays open with the textarea, its caret, selection and native undo untouched, and a block keeps its id across flushes, including a block first typed in source mode (1.20.0). A block whose kind changes into one it cannot be turned into (a paragraph an open fence makes code) is removed and inserted, not patched | `true` when it emitted a batch |
| `hasPendingChanges()` | pure probe of the **current seed only**. Reports pending, held, unread or sent input. Parked drafts, a queued remote and released refusals alone are clean | boolean |
| `pendingInputScope()` | read the current seed, parked seed handles, affected IDs, a fresh choice token and optional active receipt | `{ seed, parkedSeeds, ids, token, seq?, requestId? }` |
| `resolveConflictWithServerBlocksV2(blocks, { discardIds, token })` | accept only the reviewed IDs through the click, then reproject and flush survivors | boolean |
| `recoverySnapshot({ seed }?)` | the live document or a parked draft by handle. Unknown handles return null | `{ mode: "rich"\|"markdown", blocks?, raw_input?, raw_source?, raw_editor_document?, serialization_error? }` |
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
ProseMirror's blur can leave the DOM change unread for 20 ms. `flushPendingChanges`
and `applyServerBlocks` capture it first, so a flush
saves it and a server apply cannot overwrite it. Hosts no longer reach into
`view.domObserver`.

### Pending input (1.25.0)

Each assignment to `blocks` after mount starts a fresh seed, including when
IDs repeat. Bind the seed to a single destination. Drain and await saves or
capture recovery under the old destination before reassigning or unmounting.
Undrained input is parked on the element. Keep the old seed handle to read it.
Use `applyServerBlocks` for updates within that session. Halt uses plain apply.

At review, record the destination, source, revision and IDs from the refused
ops or the scope. Show which IDs will be discarded, including later edits to
them through the click. At click recheck authority, capture input, then take
the token from a fresh scope. Use V2 on the chosen canvas and ordinary apply
elsewhere. Empty or missing IDs, a stale or missing token, unresolved saves
and failed preparation return false. Renew review on changed authority.
Keep mine rekeys the refused head once at the reviewed revision.

Flush delivers committed net edits. Coalescing, true revert, explicit discard
or confirmed recovery transfer ends the obligation. Flush before a planned
lock. Revocation closes dispatch immediately, retains work and accepts matching
receipts. Re-enabling automatically flushes. A released refusal remains
recoverable and blocks replacement until retry or choice. A host owns that
warning. `bp-flush-node` projects captured values only. It never sends a batch.
The probe compares unread text without draining observers or touching focus.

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
| `setBlockStyle(style)` | `normal`, `h1`–`h6`, `blockquote`. A quote keeps the block's id and text; in a field canvas it is the quote kind the field admits (its pullquote when `blockquote` maps there), as `> ` makes. Every selected line gets the style, or none does: `false` when one of them can't be turned or the field holds the change back, `true` only when all of them have it now |
| `toggleList(kind)` | `bullet` or `number`. Off a list: makes one. In a list of the other kind: converts it, keeping the list's id. In a list of that kind: lifts the item out |
| `insertBlock(type, { level }?)` | any type the canvas's slash menu offers here (narrowed to the field's vocabulary). Inserts after the caret's block, an empty paragraph is replaced; a declared object block opens its fields first, a type the host builds on the server emits `bp-server-insert` |
| `undo()` / `redo()` | one step of the canvas's own history, as Mod+Z / Shift+Mod+Z in it (1.10.0). For a host that keeps one undo across its form and this canvas, with `bp-canvas-history`. A step takes back only what was done in this canvas: text, blocks, marks and settings that `applyServerBlocks` brought from somebody else stay as they are. When nothing of the step can go without them, nothing changes, the canvas says so, and the next `undo()` takes the step before it |
| `insertInline(type)` | a declared inline object (the field's `blocks.inline`), at the caret, as the slash pick does: its field editor opens first (the popover, or the host's `editBlockObject`) and its answer puts the object in; a cancel inserts nothing. `true` when the editor opened. Only inside text the field writes in (not a code block) |
| `run("moveBlock", { from, to })` | Move a top-level block between zero-based indices. The destination is its final index. |
| `run("table", { action })` | In a single cell: `removeRow` and `removeCol` take the row or column the caret is in, `addRow` and `addCol` put an empty one right after it (1.28.0). In the header row, `addRow` adds a new first body row. `false`, and `can()` is `false`: `removeRow` in the header row, removing a row or column from a cell merged across several of them, removing a column when a row would be left with only merged cells, and removing the only body row or the only column. On a canvas nobody has focused yet, the command uses the resting caret, while the canvas's own buttons work at the end. |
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

Use this recipe for documents and block-editor fields. The canvas API is
unchanged. Paper and session writes have separate routes.

| POST to `opsUrl` plus | Body | Response |
|---|---|---|
| `/open` | `{}` | `result.next` just before the first save |
| (nothing) | `{ requestId, save: { ifRev, ops } }` | A decision in `result` or `error.details` |
| `/settle` | `{ requestId }` | The decision, retiring an undelivered write |
| `/close` | `{ requestId }` | 204 for the last unused ID |

Use the bare document URL `<scope>/v1/data/doc/:ds/:type/:id` as `readUrl`.
Append `/ops` or `/fields/:field/ops` for `opsUrl`. Pass
`readBlocks: doc => doc.blocks` or `readBlocks: doc => doc[field]`.
Supply read/write credentials for one caller. Omit `Idempotency-Key`.
Never fall back to legacy ops. Await connection before mounting a new
canvas. If loading fails, keep editing disabled and offer to reconnect.
Outside a browser supply absolute URLs and `onError`.

Each canvas owns one slot. Freeze the batch before opening it. Only a
matching decision supplies the next ID. A lost response, timeout or bare
412 leaves the write pending. **Check save** sends only its ID. A committed
write needs a fresh draft echo before acknowledgement, even for a no-op.
A retired write cannot arrive later. **Retry save** checks a fresh draft
and recomputes the author's current changes, including corrections made
while waiting. Direct stale or retired writes share three automatic retries,
each with a fresh ID and a checked revision. Never use `details.actual`
alone. The same uncached draft read supplies both blocks and revision
before mounting, after a decision and when reviewing conflicts.

A custom `onError` must show the paused state and offer only the actions
on the latest error. `checkSave()` checks the same request after access
returns. `retryRead()` repeats only the failed read. `retrySave()` requires
an explicit click after any `retryAt` time. Show `serverBlocks` and
`ids` for review before `useServerVersion(selectedIds)`. Include the
refused target and review split children too. Unselected edits survive.
`exportDraft()` returns the current recovery snapshot. If the receipt
expired during recovery or the ID mismatched, export, reload and compare
before reapplying wanted edits.

Keep caller, destination and field selector fixed for the connection.
Pass `isCurrent` to guard changes of session or destination outside the
canvas. Drain before switching. The returned disconnect function flushes
and returns false while edits or recovery remain. Keep that canvas and
connection alive and retry disconnect when clean. On page exit without
an ID, edits remain unsaved. Only display Saved after acknowledgement
and a clean pending probe.

<!-- http-host:begin -->
```js
async function connectCanvasOverHttp(canvas, {
  opsUrl, readUrl, readBlocks, headers = {}, onError,
  timeoutMs = 15000, isCurrent = () => true,
}) {
  const draftUrl = new URL(readUrl, globalThis.document?.baseURI);
  draftUrl.searchParams.set("perspective", "drafts");
  const path = String(opsUrl);
  const auth = { "content-type": "application/json", ...headers };
  const { seed } = canvas.pendingInputScope();
  let connected = true, exiting = false;
  let next = null;
  let active = null;
  let controls;
  const sameSeed = () => connected && isCurrent() && canvas.pendingInputScope().seed === seed;
  const here = () => sameSeed() && canvas.isConnected !== false;
  const send = (url, init) => fetch(url, { credentials: "same-origin", headers: auth, ...init });
  const post = (suffix, body, options) =>
    send(path + suffix, { method: "POST", body: JSON.stringify(body), ...options });
  const validId = id => typeof id === "string" &&
    /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(id);

  // A timeout ends the wait. The write itself may still return a decision.
  function bounded(work) {
    let timer;
    const limit = new Promise(resolve => { timer = setTimeout(() => resolve(null), timeoutMs); });
    return Promise.race([work, limit]).finally(() => clearTimeout(timer));
  }
  async function request(start, current) {
    try {
      const response = await start();
      if (!current()) return null;
      const body = await response.json().catch(() => null);
      return current() ? { response, body } : null;
    } catch {
      return null;
    }
  }
  async function read(current) {
    const reply = await bounded(request(() => send(draftUrl, { cache: "no-store" }), current));
    if (!current() || !reply?.response.ok) return null;
    try {
      const doc = reply.body.result;
      const target = decodeURIComponent(draftUrl.pathname.split("/").at(-1));
      if (doc._id != null && doc._id !== target && doc._id !== "drafts." + target) return null;
      const value = readBlocks(doc);
      const blocks = Array.isArray(value) ? value : value?.blocks;
      if (typeof doc._rev !== "string" || !doc._rev || !Array.isArray(blocks) ||
          blocks.some(b => typeof b?.id !== "string" || !b.id || typeof b.type !== "string" || !b.type) ||
          new Set(blocks.map(b => b.id)).size !== blocks.length) return null;
      return { blocks, rev: doc._rev, source: doc._id };
    } catch {
      return null;
    }
  }

  const beforeLoad = canvas.blocks;
  const loading = () => sameSeed() && !canvas.isConnected && canvas.blocks === beforeLoad;
  let latest = await read(loading);
  let checkNext = false;
  if (!loading()) throw new Error("Canvas changed while loading");
  if (!latest) throw new Error("Could not load the document");
  canvas.acknowledgedSaves = true;
  canvas.blocks = latest.blocks;

  function show(error) {
    controls?.remove();
    if (onError) return onError(error);
    controls = document.createElement("div");
    controls.setAttribute("role", "alert");
    controls.textContent = error.message;
    const button = (label, action) => {
      if (!action) return;
      const el = document.createElement("button");
      el.type = "button";
      el.textContent = label;
      el.onclick = () => action();
      controls.append(el);
    };
    button("Check save", error.checkSave);
    button("Retry read", error.retryRead);
    button("Retry save", error.retrySave);
    if (error.useServerVersion) {
      const review = document.createElement("pre");
      review.textContent = JSON.stringify(error.serverBlocks, null, 2);
      controls.append(review);
      const choices = error.ids.map(id => {
        const label = document.createElement("label");
        const box = document.createElement("input");
        box.type = "checkbox";
        label.append(box, id);
        controls.append(label);
        return box;
      });
      button("Use server version", () => error.useServerVersion(error.ids.filter((_, i) => choices[i].checked)));
    }
    button("Export draft", () => {
      const link = document.createElement("a");
      link.href = URL.createObjectURL(new Blob([JSON.stringify(error.exportDraft())], { type: "application/json" }));
      link.download = "draft.json";
      link.click();
      setTimeout(() => URL.revokeObjectURL(link.href), 1000);
    });
    canvas.after(controls);
  }

  function onOps({ detail: { seq, ops, conflictBlocks } }) {
    if (!here() || canvas.pendingInputScope().seq !== seq || active?.seq === seq) return;
    const frozen = structuredClone(ops);
    const batch = active = { seq };
    let id = null, retries = 0, step = 0, refused = false;
    const current = () => {
      const scope = canvas.pendingInputScope();
      return here() && active === batch && scope.seq === seq && (scope.requestId ?? null) === id;
    };
    // Each prompt is single-use. A double click shares the same operation.
    function pause(code, message, actions = {}, data = {}) {
      const ticket = ++step;
      let pending;
      const error = Object.assign(new Error(message), data, {
        code, exportDraft: () => canvas.recoverySnapshot({ seed }),
      });
      for (const [name, action] of Object.entries(actions)) {
        error[name] = (...args) => {
          if (pending) return pending;
          if (!current() || step !== ticket || Date.now() < data.retryAt) return;
          step++;
          controls?.remove();
          return pending = Promise.resolve(action(...args));
        };
      }
      return show(error);
    }
    function refuse() {
      if (!refused) canvas.acknowledgeOps(seq, false);
      refused = true;
    }
    async function refresh(then, committed = false, retry = then) {
      const ticket = ++step;
      const valid = () => current() && ticket === step;
      const doc = await read(valid);
      if (!valid()) return;
      if (!doc) return pause(committed ? "echo_unavailable" : "read_unavailable",
        committed ? "Saved, but refresh failed. Later edits are waiting." : "Cannot read the draft. Saving paused.",
        { retryRead: () => refresh(retry, committed) });
      return then(doc);
    }

    function review(doc, code = "conflict", message = "Conflicting edits. Your draft is unsaved.") {
      refuse();
      const ids = canvas.pendingInputScope().ids;
      function useServerVersion(selected) {
        canvas.flushPendingChanges();
        const { token } = canvas.pendingInputScope();
        if (!Array.isArray(selected) || !selected.length || selected.some(key => !ids.includes(key))) return review(doc);
        const discardIds = [...selected];
        return refresh(fresh => {
          if (fresh.rev !== doc.rev || fresh.source !== doc.source ||
              JSON.stringify(fresh.blocks) !== JSON.stringify(doc.blocks)) return review(fresh);
          // Resolution may synchronously emit surviving edits.
          latest = fresh;
          checkNext = true;
          if (!canvas.resolveConflictWithServerBlocksV2(fresh.blocks, { discardIds, token })) return review(fresh);
          if (active === batch) active = null;
          if (here()) canvas.flushPendingChanges();
        }, false, fresh => review(fresh));
      }
      return pause(code, message, { useServerVersion, ...(code === "conflict" ? {} : { retrySave }) },
        { ids: [...ids], rev: doc.rev, serverBlocks: structuredClone(doc.blocks) });
    }

    function retrySave() {
      return withSlot(() => refresh(doc => {
        if (canvas.rebaseSafe(seq, doc.blocks) !== true) return review(doc);
        latest = doc;
        checkNext = true;
        // Both calls can emit synchronously. A false return can also mean
        // held input. Only bp-noop proves the new diff was empty.
        let reverted = false;
        const noop = () => { reverted = true; };
        canvas.addEventListener("bp-noop", noop);
        try {
          if (!canvas.discardInflightOps(seq) || !here() || active !== batch) return;
          active = null;
          if (canvas.resendPendingOps() || !reverted || canvas.hasPendingChanges()) return;
          const { ids, token } = canvas.pendingInputScope();
          if (ids.length) canvas.resolveConflictWithServerBlocksV2(doc.blocks, { discardIds: ids, token });
          else canvas.applyServerBlocks(doc.blocks);
        } finally {
          canvas.removeEventListener("bp-noop", noop);
        }
      }));
    }
    async function withSlot(run) {
      if (next) return run();
      if (exiting) {
        refuse();
        return pause("unsaved", "Your edits are unsaved. Retry when you return.", { retrySave });
      }
      const ticket = ++step;
      const valid = () => current() && ticket === step;
      const reply = await bounded(request(() => post("/open", {}), valid));
      if (!valid()) return;
      const slot = reply?.body?.result?.next;
      if (reply?.response.status === 200 && validId(slot)) {
        next = slot;
        return run();
      }
      refuse();
      const status = reply?.response.status;
      const wait = status === 429 ? Number(reply.response.headers?.get("Retry-After")) || 60 : 0;
      return pause("open_failed", wait ? `Save limit reached. Retry in ${wait} seconds.` :
        status === 403 ? "Read and write access required. Your edits are here." : "Could not start saving. Your edits are here.",
        { retrySave }, { retryAt: Date.now() + wait * 1000 });
    }

    function write() {
      if (!current() || !canvas.identifyOpsRequest(seq, next, id)) return;
      id = next;
      next = null;
      const requestId = id;
      const started = Date.now();
      let decided = false, uncertain = false;
      const waiting = () => !decided && current() && id === requestId;
      function checkSave() {
        return attempt(true);
      }
      function unconfirmed(status) {
        uncertain = true;
        const access = [401, 403, 404].includes(status) ? " Restore access with the same account or token." : "";
        return pause("save_unconfirmed", "Save unconfirmed. Your edits are here." + access, { checkSave });
      }
      function decide(reply, checking, late = false) {
        const status = reply?.response.status;
        const error = reply?.body?.error;
        const receipt = status === 200 ? reply.body?.result : error?.details;
        const direct = !checking && !uncertain && Date.now() - started < 86400000;
        if ((status === 409 && error?.code === "request_mismatch") || (status === 410 && !direct)) {
          decided = true;
          return pause("compare", "Save history unavailable. Export your draft and reload to compare.");
        }
        if (status === 410 && direct) {
          decided = true;
          refuse();
          return pause("expired", "Save expired. Retry to check your edits.", { retrySave });
        }
        const matched = receipt?.requestId === id && validId(receipt.next) && receipt.next !== id;
        const committed = matched && status === 200 && receipt.outcome === "committed" &&
          typeof receipt.rev === "string" && receipt.rev && typeof receipt.no_op === "boolean";
        const refusal = { 409: "request_retired", 412: "precondition_failed", 422: "invalid_op" };
        const retired = matched && receipt.outcome === "retired" &&
          (checking ? status === 200 : refusal[status] && error?.code === refusal[status]);
        if (!committed && !retired) return late ? undefined : unconfirmed(status);
        decided = true;
        controls?.remove();
        next = receipt.next;
        if (committed) return refresh(doc => {
          latest = doc;
          canvas.applyServerBlocks(doc.blocks, { mode: "own", requestId });
          if (!current()) return;
          active = null;
          checkNext = true;
          canvas.acknowledgeOps(seq, true);
          if (here() && !active && !canvas.hasPendingChanges()) checkNext = false;
        }, true);
        if (direct && (status === 412 || status === 409)) {
          return refresh(doc => {
            if (canvas.rebaseSafe(seq, doc.blocks) !== true) return review(doc);
            if (retries++ >= 3) return review(doc, "retry_limit", "The document keeps changing. Saving paused.");
            latest = doc;
            return write();
          });
        }
        refuse();
        return refresh(doc => review(doc, "refused", status === 422 ?
          "Save refused. Correct your draft and retry." : "The write did not commit. Retry to save your current edits."));
      }

      async function attempt(checking) {
        const ticket = ++step;
        const start = checking ? () => post("/settle", { requestId }) :
          () => post("", { requestId, save: { ifRev: latest.rev, ops: frozen } }, { keepalive: exiting });
        const work = request(start, waiting);
        const reply = await bounded(work);
        if (!waiting() || step !== ticket) return;
        if (!reply) {
          // Only a matching decision can win after a timeout. A late failure
          // must not replace a newer prompt or interrupt a settlement read.
          work.then(late => { if (waiting()) return decide(late, checking, true); });
        }
        return decide(reply, checking);
      }
      return attempt(false);
    }

    if ((conflictBlocks && canvas.rebaseSafe(seq, conflictBlocks) !== true) ||
        (checkNext && canvas.rebaseSafe(seq, latest.blocks) !== true)) return review(latest);
    return withSlot(write);
  }

  function drain() {
    if (!here()) return false;
    canvas.flushPendingChanges();
    if (!here() || active || canvas.hasPendingChanges()) return false;
    if (next) {
      const requestId = next;
      next = null;
      post("/close", { requestId }, { keepalive: exiting }).catch(() => {});
    }
    return true;
  }
  const hide = () => {
    exiting = true;
    try { drain(); } finally { exiting = false; }
  };
  canvas.addEventListener("bp-canvas-ops", onOps);
  globalThis.window?.addEventListener("pagehide", hide);
  return () => {
    if (!drain()) return false;
    connected = false;
    controls?.remove();
    canvas.removeEventListener("bp-canvas-ops", onOps);
    globalThis.window?.removeEventListener("pagehide", hide);
    return true;
  };
}
```
<!-- http-host:end -->

`src/__canvas_http_host.test.mjs` and `src/__canvas_http_settlement.test.mjs`
run this block against the mounted canvas.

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
| `CONTRACT_VERSION` | this document's version, `"1.29.0"`. `<bp-paper-editor>` had it before 1.21.0 |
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
`src/__contract_truth.test.mjs` runs 23 package checks.

- This table and `index.d.ts` must agree in both directions. The test compares
  every backticked `--paper-*` or `--bp-*` name in this file with `BpPaperThemeToken`.
- Both elements must implement their declared members. Public prototype members,
  statics and own properties on newly created and connected elements (no leading
  `_`) must be declared.
- The source must dispatch declared outbound events, listen for inbound events,
  write declared DOM attributes and use the names the host supplies. The scan
  matches declared attributes, classes and globals on name boundaries after
  stripping comments.
- Dispatched events and non-DOM events listened for by literal name must be
  declared, editor-internal or listed by kind in Known reach-ins.
- Check 22 applies the same rule to attribute and class reads on ancestors and
  the document. A read chained onto `closest()`, such as
  `this.closest("form")?.dataset.x`, counts as an ancestor read. The scan also
  looks for `data-*` attributes and `bp-*` classes in `closest()` and document
  query selectors and checks leading attributes in stylesheet selectors.
- Check 23 covers attribute and class reads chained onto `querySelector()`
  results or numerically indexed `querySelectorAll()` results, such as
  `el.querySelectorAll("li")[0].dataset.x`. In addition to the names check 22
  accepts, it allows names the build or reader writes and global HTML attributes.

The package scan treats `[|attr]`, `[ns|attr]` and `[*|attr]` as `[attr]` in
selectors. It leaves the dash-match operator in `[lang|=en]` intact. It follows
optional chains (`?.`) and chains split across lines.

Barkpark's `paper-editor-host-tests/contract-truth.test.mjs` also checks reads
on the element itself, parents and the document root. It covers `getAttribute`,
`hasAttribute`, `getAttributeNode`, `getAttributeNS`, `hasAttributeNS`,
`attributes[…]`, `dataset.x`, `dataset["x"]`, `"x" in dataset`, a destructured
`dataset`, `matches` and `closest`. Receivers include `this`, `parentElement`,
`parentNode`, `offsetParent`, `getRootNode()` and, on `document` or
`ownerDocument`, `documentElement`, `body`, `getElementById(…)`,
`querySelector(…)` and `querySelectorAll(…)`. The host checks apply the same
exceptions as check 23 to these reads and to attributes anywhere in stylesheet
selectors, including `@supports selector(…)` and `@scope (…)`. They also check
that the stylesheet still reads each upstream token in Styling.

The scan cannot follow a result stored in a variable. In
`const f = this.closest("form"); f.dataset.x` it misses the read of `data-x`.
Review aliases of `this` and other stored references by hand, along with
computed attribute or event names (`getAttribute(name)`,
`` addEventListener(`${x}`) ``, `this[prop]`), loops over `attributes`,
`getAttributeNames()` or the dataset's keys (`Object.keys(this.dataset)`),
`on*` handler properties and public properties first set after mount.

The package scan does not read the hosts. Each host checks
its own sources against `host-profile/surface.json`, whose groups are `declared`
and `host` (index.d.ts), `reachIns` (the table below), `reader` (PortableDoc's page
vocabulary: the classes and `data-*` the reader writes, which a host may style)
and `internal` (the rest of what the build writes; members only those of the two
element classes).

| Kind | On | Names |
|---|---|---|
| static | both | `BUILD_SHA`, `CONTRACT_VERSION`, `EDITOR_VERSION` |
| member | canvas | `acknowledgedSaves`, `acknowledgeOps`, `applyServerBlocks`, `applyServerBlocksIfIdle`, `blocks`, `can`, `captureResumeFocus`, `commentRanges`, `commentsInSelection`, `discardInflightOps`, `editBlockObject`, `findClear`, `findNext`, `findPrev`, `findSet`, `findState`, `flushKeepsSource`, `flushPendingChanges`, `focusBlock`, `focusFirstBodyBlock`, `focusSelection`, `hasPendingChanges`, `identifyOpsRequest`, `insertBlock`, `insertInline`, `linkPreviewSource`, `liveRemote`, `localEditsRebaseSafe`, `mediaPicker`, `mediaUploader`, `pendingInputScope`, `rebaseSafe`, `recoverySnapshot`, `redo`, `refreshWikilinks`, `replaceAll`, `replaceCurrent`, `resendPendingOps`, `resolveConflictWithServerBlocks`, `resolveConflictWithServerBlocksV2`, `restoreResumeFocus`, `run`, `selectBlock`, `setBlockStyle`, `setCommentRanges`, `setRemoteSelections`, `sourceMode`, `state`, `tagSource`, `toMarkdown`, `toggleList`, `toggleMark`, `toggleSourceMode`, `undo`, `wikilinkResolve`, `wikilinkSource` |
| tag | canvas | `bp-paper-canvas` |
| tag | editor | `bp-paper-editor` |
| tag | picker | `bp-media-picker`, `bp-reference-picker` |
| member | picker | `openBrowser`, `openFileDialog`, `value` |
| attribute | picker | `chrome`, `data-strings`, `data-token`, `dataset`, `ref-type`, `scope-prefix`, `value` |
| member | mermaid | `runMermaid` |
| member | editor | `applyTableProjection`, `block`, `flushPendingChanges`, `focusSelection`, `hasPendingChanges`, `resolveConflictWithServerBlock`, `tableMutationResult`, `tagSource`, `trackTableMutation`, `waitForTableSettlement`, `wikilinkSource` |
| attribute | canvas | `block-cards`, `block-handle`, `data-constraints`, `data-dataset`, `data-field-caps`, `data-locked-tail`, `data-media-strings`, `data-picker-browse`, `data-reference-strings`, `data-scope-prefix`, `data-token`, `data-vocabulary`, `duplicate-key`, `editable`, `format-bubble`, `helpers`, `markdown-key`, `mention-trigger`, `move-key`, `palette-key`, `slash-menu`, `typing-rules` |
| attribute | editor | `data-block`, `data-editor-mode`, `editable` |
| ancestor attribute | canvas | `data-bp-theme`, `data-expected-fields`, `data-field-name`, `data-paper-container-kind`, `data-paper-doc-key`, `data-paper-masters`, `data-paper-packs`, `data-paper-palette`, `data-server-insert`, `data-strings`, `data-theme` |
| DOM attribute | canvas | `alias`, `data-bp-fleet-body`, `data-bp-fleet-id`, `data-bp-id`, `data-bp-role`, `data-comment-id`, `data-media-picker`, `data-missing`, `data-mount-failed`, `data-wikilink`, `docid`, `target` |
| event | canvas | `bp-canvas-comment-click`, `bp-canvas-comment-ranges`, `bp-canvas-history`, `bp-canvas-link-request`, `bp-canvas-mount-failed`, `bp-canvas-node-failed`, `bp-canvas-open-link`, `bp-canvas-ops`, `bp-canvas-remote-held`, `bp-canvas-selection`, `bp-canvas-slash-menu`, `bp-canvas-wikilink-click`, `bp-error`, `bp-master-insert`, `bp-noop`, `bp-ready`, `bp-save-master`, `bp-selection-change`, `bp-server-insert` |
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
| Studio (`bp-paper-editor-hooks.js`, `paper_editor.ex`, `field_inputs.ex`, `root.html.heex`) | canvas: `blocks`, `acknowledgedSaves`, `mediaUploader`, `wikilinkSource`, `tagSource`, `acknowledgeOps`, `identifyOpsRequest`, `discardInflightOps(seq, {reason})`, `resolveConflictWithServerBlocks`, `resolveConflictWithServerBlocksV2`, `pendingInputScope`, `hasPendingChanges`, `rebaseSafe`, `localEditsRebaseSafe`, `captureResumeFocus`, `restoreResumeFocus`, `applyServerBlocks`, `focusBlock`, `setRemoteSelections`, `recoverySnapshot`, `flushPendingChanges`; editor: `block`, `flushPendingChanges`, `hasPendingChanges`, `resolveConflictWithServerBlock`, `applyTableProjection`, `trackTableMutation`, `tableMutationResult`, `waitForTableSettlement`, `wikilinkSource`, `tagSource` | canvas: `data-dataset`, `data-token`, `data-scope-prefix`, `data-picker-browse`, `data-media-strings`, `data-reference-strings`, `data-locked-tail`, `data-constraints`, `data-vocabulary`; ancestors: `data-server-insert`, `data-strings`, `data-paper-container-kind`, `data-paper-doc-key`, `data-expected-fields`, `data-paper-masters`, `data-field-name`, `data-theme`, `data-bp-theme`; editor: `data-block`, `data-editor-mode` | listens: `bp-op`, `bp-local-change`, `bp-noop`, `bp-canvas-ops`, `bp-slash-insert`, `bp-save-master`, `bp-master-insert`, `bp-server-insert`, `bp-canvas-selection`, `bp-canvas-open-link`, `bp-ready`, `bp-error`; dispatches `bp-fleet-paint` | `.bp-paper-editor`, `.bp-paper-edit-field`; `BP_PAPER_EDITOR_NO_INJECT`, `BarkparkPaperMermaid`; upstream tokens |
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
| `canvas._sawServerBlocks(blocks, rev, wroteOn)`, called with every stored version as it reaches the page (`wroteOn`: the revision the save it answers was written on) | Studio | `bp-paper-editor-hooks.js`, before `applyServerBlocks`: undo reads from the revisions which changes are this page's own, also when a version waits |
| `[data-paper-rev]` on an ancestor, read when the canvas gets its `blocks` | Studio | the revision those blocks were stored at; without it the first answer is taken for the next one |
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
| attribute | `data-block-id`, `data-bp-paper-conflict`, `data-conflict-detail`, `data-conflict-message`, `data-paper-rev` |
| class | `bp-mp-browse`, `bp-mp-empty`, `bp-ref-search-input` (the pickers' own DOM, Host-supplied pieces) |
| event | `bp-flush-node` |

## Invariants

`convert.js` is pure and frozen; the patch-block op shape is stable; one TipTap
`Editor` per element; events are additive (a host may ignore any it doesn't use).
