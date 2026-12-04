<!-- doc-tier: agent | canonical-for: schema-field-reference | budget: 2400tok -->
# Schema reference

Every key a schema may declare when you `POST /v1/schemas/:dataset` (or `bp schema apply`), what each field `type` means, and what the server checks. The four nested v2 types, stored value shapes and `flat_mode` are detailed in [schema-v2.md](schema-v2.md).

## The schema object

`name` and `title` are required. The changeset stores these keys and drops any other: `icon`, `visibility` (`public` | `private`), `kind` (`document` | `object`: a named type used as a field `type`), `singleton`, `owner_scoped`, `fields`, `groups` (editor tabs: `{name, title, icon}`), `fieldsets`, `desk_groups`, `desk` (`orderings`, `views`, `editor`: `freeform` | `classic`), [`list_preview`](list-preview.md), [`initial_values`](initial-values.md), `cross_validations`, `layout`, `prefill`, `actions`, `cors_origins`, `reader_writes` (`{create, patchFields}`: `Content.ReaderWrites`), [`fixed_documents`](fixed-documents.md).

A top-level `validations` list is read by `parse/2` but not cast, so it is not stored.

`GET /v1/schemas` serves five of these keys in camelCase: `deskGroups`, `listPreview`, `initialValues`, `crossValidations` and `ownerScoped`. The POST accepts those spellings and stores them under the snake_case key, so a pulled schema posted back unchanged keeps them. When a body carries both spellings, the snake_case value wins. `?definition=stored` serves `fields` as stored.

## Keys every field accepts

| Key | Meaning |
|---|---|
| `name` | Required string. `plugin:<name>:` is reserved for plugins (422). |
| `type` | Required string: a built-in type below, or the `name` of a `kind: "object"` schema in scope. |
| `title`, `description` | Label and help text in Studio. |
| `validation` | Rules, see [Validation](#validation). |
| `visibleWhen` | `{field, operator, value?, scope?}`. Operators and `valueField`: [schema-cross-validations.md](schema-cross-validations.md). An unknown operator means visible. `field` is a dotted path; `scope` is `document` (default) or `parent` (the enclosing object or array item; refused 422 on a top-level field of a document schema, allowed on a `kind: "object"` schema's own fields, which read the object where the type is used). `{all|any|one: [...]}` combine predicates and may nest, as in `cross_validations`; each predicate carries its own `scope`. Hidden fields are still validated. |
| `hidden` | `true` hides the field in Studio whatever `visibleWhen` says. The stored value stays: a save writes only the fields the form posts, so the hidden value is kept. Only the literal `true` counts; for a condition use `visibleWhen`. Hidden fields are still validated and still returned by the API. |
| `readOnly` | `true`, or a `visibleWhen`-shaped predicate (read-only while it holds; `_createdAt` etc. too). Non-admin API writes, top-level only. |
| `group`, `fieldset` | The schema `groups` tab (one name or a list) and `fieldsets` entry this field sits in (or a composite's `groups` tab). A top-level field naming one the schema does not declare, or a name declared twice, is refused 422. |
| `surface` | `body` or `sidebar`; anything else is refused. Metadata only. |
| `encrypted`, `private`, `visibility`, `readable_by` | Encryption at rest and per-field read visibility. |
| `options` | Type-specific, below. |
| `onix` | Passed through for ONIX export. |
| `search` | `title` or `author`: [search slots](search-query.md). |

## Field types

The `builtin_field_types/0` list in `Barkpark.Content.Schema`. "No value check" means `Content.Validation` applies only the generic rules; Studio draws a text input unless noted.

| Type | Meaning and type-specific keys |
|---|---|
| `string` | One line of text. |
| `text` | Multi-line text; `rows` sets the textarea height (default 3). |
| `number`, `integer`, `float` | Numeric input. `min`/`max` compare the value (v2 schemas only). |
| `boolean` | Checkbox. |
| `date`, `datetime`, `time` | Datetime picker for `datetime`; no value check. |
| `color` | Colour picker. |
| `url`, `email` | No value check; use `pattern`. |
| `slug` | Text with a Generate button. `options.source` (or `source`) names the field it derives from, default `title`. Stored as `{_type: "slug", current}` or a string. |
| `select` | `options` is a list of values or `{value, title}` (or `label`) pairs. `layout: "radio"` draws radio buttons. The server does not check membership. |
| `tags` | No value check. |
| `reference` | Points at another document. Targets: `refType` (one type), `to` (list of type names or `{type}`), or `refTypes`. `refTypeTolerant: true` keeps `refType` for the picker but resolves the target as any type. Stored as `{_ref, _type: "reference"}` or a bare id. `options.filter` (GROQ) and `options.filterParams` narrow the picker: [reference-filter.md](reference-filter.md). |
| `image` | URL or `{asset: {_ref}, hotspot, crop}`. `options.hotspot: true` (or `hotspot: true`) enables the focal point and checks `hotspot`/`crop` sides are numbers 0–1. `fields` adds subfields (for example `alt`) checked like a composite's; `alt: true` shows an alt input. `valueShape: "assetRef"` (or `options.valueShape`) makes a pick into an empty field write `{_type, asset: {_ref}}` instead of `{url, assetId}`. |
| `file` | URL or `{asset: {_ref}}`. `fields` as for `image`; no hotspot. |
| `richText` | Rich text. `format` declares the stored value: `portableText` (Sanity's block array, edited by the Classic editor) or `portableDoc` (PortableDoc blocks, edited by the block editor, `editor: "blocks"`). With no `format`, `editor: "blocks"` means PortableDoc, a field named `body` or `blocks` is read by its stored value, and any other field is Portable Text. `type: "portableText"` and Sanity's `array` of `block` are saved as `richText` with `format: "portableText"`. `blocks` declares the vocabulary: `styles`, `lists`, `marks`, `annotations`, `of`, `inline`. Defaults, the aliases and the Portable Text checks: [rich-text-format.md](rich-text-format.md). |
| `markdown`, `json`, `embed`, `geopoint` | No value check. |
| `source` | Read-only verbatim text in Studio. |
| `array`, `object` | v1 structured values, read-only JSON in Studio. `array` takes `of` or `options.list` for the SDK echo. No `min`/`max`/`unique` check: use `arrayOf`. |
| `composite` | Object with `fields`; recursive. Optional `groups` tabs. |
| `arrayOf` | List. `of` is one field shape, or a list of `{name, …}` member types matched on each item's `_type`. `ordered: true` adds reordering. |
| `codelist` | `codelistId` (`<plugin>:<name>`), optional integer `version`. Value is a non-empty string without whitespace. |
| `localizedText` | `languages` list, `format` (`plain` \| `rich`), `fallbackChain`. Value is a map of language to text. |
| `paragraph`, `park`, `sheet`, `valueref`, `task`, `paper`, `portableDocument` | Types used by shipped templates and plugins. No value check. |

## Validation

`validation` is one rule map or a list of rule maps:

```json
"validation": [
  {"required": true},
  {"pattern": "^[a-z0-9-]+$", "message": "Lowercase letters, digits and dashes."},
  {"max": 200, "level": "warning", "message": "Over 200 characters is cut on the card."}
]
```

| Key | Effect |
|---|---|
| `required` | `true` fails on `null` or `""` only. An empty list or map passes; use `min: 1` on an `arrayOf`. A `localizedText` needs text in at least one language; its `pattern`/`min`/`max` apply to each language at `/field/<lang>`. A bare `required` on the field (outside `validation`) is refused 422. |
| `min`, `max` | String: character count (an empty string skips `min`). Number: the value, v2 schemas only. `arrayOf`: item count. Non-number bounds are ignored. |
| `pattern` | Regex the string must match. Skipped for empty or non-string values; an invalid regex is ignored. |
| `unique` | `true` on an `arrayOf`: no two items with the same `_ref` or value. |
| `message` | Replaces the wording of every finding the map produces with one finding, code `custom`. |
| `level` | `error` (default), `warning` or `info`. `warning` and `info` never block. Any other value counts as `error`. |

`pattern` with `message` is enforced on top-level fields and nested ones. In a list, the maps at one level are merged and a later key wins, so a `message` in one error-level map rewords every error-level finding on that field.

Where findings go: Studio blocks publish on errors and shows warnings. API writes return them as `warnings` (code `schema_validation`) unless the dataset is listed in `BARKPARK_SCHEMA_ENFORCE_DATASETS`, where errors refuse the write with 422 `validation_failed`.

A flat schema (no `composite`, `arrayOf`, `codelist`, `localizedText`, structured `image`/`file`, or object blocks) checks top-level fields only and never range-checks numbers.

## Cross-field rules

`cross_validations`: [schema-cross-validations.md](schema-cross-validations.md).

## Unknown keys

An unknown field `type` is refused 422; any other unknown key is stored or dropped with an advisory warning: [schema-unknown-keys.md](schema-unknown-keys.md).

## Code anchors

- `api/lib/barkpark/content/schema_definition.ex` — `changeset/2`, `parse/2`
- `api/lib/barkpark/content/schema.ex` — `builtin_field_types/0`, `upsert_schema/3`
- `api/lib/barkpark/content/validation.ex` — `check/3`, `rules_at/2`
- `api/lib/barkpark/content/schema_unknown_keys.ex` — `unknown/1`
- `api/lib/barkpark/content/field_visibility.ex`, `api/lib/barkpark/content/cross_validator.ex`, `api/lib/barkpark/content/read_only_fields.ex`
- `api/lib/barkpark/portable_doc/field_vocabulary.ex` — `from_field/1`
- `api/lib/barkpark/content/rich_text_format.ex` — `format/1`, `normalise_fields/1`
