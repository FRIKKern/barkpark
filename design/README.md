<!-- doc-tier: human -->
# design/

The source of Barkpark's look. `tokens.json` is the one hand-edited source of
colours, type, spacing and status glyphs; everything else here either checks
it, derives from it, or writes it out to each surface (Studio CSS, web,
paper editor, Go TUI and pdrender, Elixir). Generated regions are never
edited by hand; change `tokens.json` (or a theme) and re-emit.

## The pipeline

Run by hand, in this order, after changing `tokens.json` or `themes/evergreen.json`:

```bash
node design/validate.mjs              # 1. tokens.json is well-formed and complete
node design/sync-evergreen.mjs        # 2. copy derive(themes/evergreen.json) into tokens.json
node design/emit.mjs --write          # 3. regenerate every surface artifact
node design/check.mjs                 # 4. prove every surface matches (CI runs this)
```

Step 2 is a by-hand step: `emit.mjs` refuses to load if `tokens.json`'s colour
tree differs from the derived evergreen theme, so both must move together.
`sync-evergreen.mjs --check` reports that drift without writing.

## Root files

| File | What it is |
|---|---|
| `tokens.json`, `tokens.schema.json` | The single source and its JSON schema |
| `validate.mjs` | Shape and completeness gate for `tokens.json` |
| `derive.mjs` | Colour math: derives a full palette from a theme's few inputs |
| `sync-evergreen.mjs` | By-hand pipeline step 2 (above) |
| `emit.mjs`, `emit/` | The emitter; one `emit/*.mjs` module per surface |
| `emit-manifest.json` | Generated: one hash per emitted region, so `check.mjs` can tell emitted bytes from hand edits |
| `check.mjs`, `check/` | The drift gate. Each `check/part-<topic>.mjs` is one check, named for what it checks (its output keeps the letter label, e.g. `Part A`), run in import order; `check/state.mjs` holds the shared failure count; `check/selftest.mjs` is the body of `check.mjs --selftest` (forces each part to fail and checks the gate reports it) |
| `exemptions.json` | Frozen count of hand-written colour literals per file (a ratchet read by `check.mjs`) |
| `paper-editor-mirror.mjs` | Owns the token mirror inside the paper editor's CSS bundle |
| `reading-measure.mjs` | Measured reading widths per font, checked against the paper surface |
| `bp-graph-copies.mjs` | Lists the `bp-graph.js` copies that must match the canonical file |
| `status-manifest.json` | The task status vocabulary (glyphs, roles, colours) every surface derives from |
| `barkui-tui.json` | What the terminal kits add on top of the BarkUI sheet (read by the Go TUI) |
| `ladder-refusal-fixture.json` | Malformed type-ladder cases every ladder implementation must refuse |
| `preview-inventory.json` | Which templates and themes have visual output worth a thumbnail |
| `*.test.mjs` | Tests; see below |

## Folders

| Folder | What it is |
|---|---|
| `themes/` | Theme inputs (`evergreen` is the default); `derive.mjs` expands each |
| `marks/` | The dog marks: `charts.mjs` describes them, `emit.mjs` draws `out/`, `check.mjs` compares |
| `fixtures/` | Test fixtures; `theme-nesting-harness.html` is a by-hand browser page |
| `handover/` | A frozen design-agency handover; one `tokens.json` in it is read by `agency-provenance.test.mjs` |

## What runs in CI

| Workflow | Runs |
|---|---|
| `lane-gates.yml` | `validate.mjs`, `check.mjs`, `check.mjs --selftest`, `marks/check.mjs` and most `*.test.mjs` |
| `bp-graph-drift.yml` | `bp-graph-mirror-census.test.mjs`, `graph-palette-authority.test.mjs` |
| `console-harness.yml` | `emit-fence.test.mjs` |
