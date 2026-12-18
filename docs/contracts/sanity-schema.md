<!-- doc-tier: agent | canonical-for: sanity-schema-mapping | budget: 1000tok -->
# Sanity schema features in Barkpark

How each Sanity Studio schema feature is written in a Barkpark schema, or that it is not supported. Barkpark schemas are JSON data: no schema code runs on the server (Decision 7 in [schema-v2.md](schema-v2.md)), so a Sanity callback is supported only when a declarative condition can express it. Keys and checks: [schema-reference.md](schema-reference.md).

| Sanity | Barkpark |
|---|---|
| `fieldsets: [{name, title, options}]`, field `fieldset` | Same keys. `options.collapsible`, `collapsed` and `columns` fold and lay out the set in the desk. A field that names an undeclared fieldset is drawn on its own. |
| `groups`, field `group` | Same keys: editor tabs. |
| `Rule.required()` | `validation: {required: true}`. A bare field `required` is refused. |
| `Rule.min(n)`, `Rule.max(n)` | `min`, `max`: string length, number value, `arrayOf` item count. |
| `Rule.length`, `uppercase`, `lowercase`, `positive`, `negative`, `greaterThan`, `lessThan`, `precision` | Same names as rule keys. |
| `Rule.regex(re, {invert})` | `pattern` (PCRE, not JavaScript) and `invert`. A pattern that does not compile is refused when the schema is saved. |
| `Rule.unique()` | `unique: true` on an `arrayOf`; `uniqueBy` names a field. |
| `.warning(msg)`, `.error(msg)` | `level` and `message` in the rule map. |
| `Rule.uri()` | `url` type: Studio and explicit publishes check an http(s) address. |
| `Rule.email()` | Not built in. Use `pattern`. |
| `Rule.custom(fn)` | Not supported. Use `cross_validations` for rules across fields, or `jsonSchema` for one value's shape. |
| `hidden: true` | `hidden: true`. |
| `hidden: ({document, parent}) => …` | `hidden: {field, operator, value}`: hidden while the condition holds. Or `visibleWhen`, its inverse. |
| `readOnly: true` or a callback | `readOnly: true` or the same condition. Non-admin API writes are refused too. |
| `initialValue` on the type | The schema's `initial_values` map; `"$today"` for today's date. |
| `initialValue` on an array member | `of[].initialValue`. |
| `initialValue` as a function | Not supported. |
| `preview: {select, prepare}` | `list_preview` with paths, templates and parts. A `prepare` function is not supported. |
| `components.preview`, `components.input` | Not supported: Studio draws its own inputs and rows. |
| `options.list` | `select` type with `options`. |
| `deprecated` | `deprecated`. |

## Conditions

A condition reads other values of the same document. `scope: "document"` (the default) starts at the document root, so a top-level field reads its siblings. `scope: "parent"` starts at the enclosing object or array item. Operators: `eq`, `neq`, `in`, `empty`, `non_empty`, `starts_with`, `truthy`, `falsy`, `count_eq`, `count_neq`, `count_gt`, `count_lt`, `gt`, `gte`, `lt`, `lte`; `valueField` compares two fields. `all`, `any` and `one` combine conditions.

```json
{"name": "url", "type": "url",
 "hidden": {"field": "kind", "operator": "neq", "value": "url", "scope": "parent"}}
```

This is Sanity's `hidden: ({parent}) => parent?.kind !== "url"`. Sanity's `!parent?.done` is `{"field": "done", "operator": "falsy", "scope": "parent"}`. `falsy` holds for `null`, `false`, `""`, `0` and an empty list.

A schema save refuses a `hidden` or `readOnly` condition with an unknown operator or no `field`, and `"scope": "parent"` on a top-level field of a document schema. A condition that reads the current user or calls a function is not supported.

## Code anchors

- `api/lib/barkpark/content/field_visibility.ex` — `visible?/3`, `hidden_condition/1`, `operators/0`
- `api/lib/barkpark/content/schema_definition/field_rules_check.ex` — `problems/2`
- `api/lib/barkpark/content/validation/safe_regex.ex` — `problem/1`, `match/2`
