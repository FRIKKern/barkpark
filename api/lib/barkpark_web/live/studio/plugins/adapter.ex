defmodule BarkparkWeb.Studio.Plugins.Adapter do
  @moduledoc """
  Studio editor adapter for v2 plugin schema field types.

  The base Studio LiveView (`BarkparkWeb.Studio.StudioLive`) historically
  matched on `field["type"]` and rendered a static set of v1 inputs (string,
  text, boolean, select, …). The Phase 4 adapter slots in BEFORE that match:
  if the field declares a v2 type — `composite`, `arrayOf`, `codelist`, or
  `localizedText` — the adapter parses it into a
  `Barkpark.Content.SchemaDefinition.Field` struct and dispatches to the
  matching component under `BarkparkWeb.Studio.Plugins.FieldComponents`.

  v1 fields never enter this module: `v2?/1` returns `false` and StudioLive
  uses its existing `render_input/2` clauses unchanged. This is the
  no-regression guarantee for legacy seed schemas (post, page, author,
  category, project, siteSettings, navigation, colors).

  ## Plugin owner discovery

  A schema's plugin owner is the `:plugin_name` we pass into codelist
  components for registry scoping (Decision 20). The adapter resolves it in
  this order:

    1. Explicit `field["plugin"]` on a per-field basis (rare).
    2. The schema's top-level `"plugin"` key — when a plugin's
       `register_schemas/1` callback emits a SchemaDefinition with a `plugin`
       attribute in `raw_payload`, the adapter respects it.
    3. Otherwise the prefix of `codelist_id` itself: `"onixedit:role"` →
       plugin `"onixedit"` (matches `Barkpark.Content.Codelists`'s convention).
    4. Falls back to `"core"`.

  No `Code.eval_*` is used (decision D7). The TUI is read-only for v2
  (decision D12); the TUI's read-only path lives in `cmd/barkpark/tui.go`.
  """

  use Phoenix.Component

  alias Barkpark.Content.SchemaDefinition.Field
  alias BarkparkWeb.Studio.Desk.Panes
  alias BarkparkWeb.Studio.Plugins.FieldComponents
  alias BarkparkWeb.Studio.StudioLive.Handlers.RowMounts
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  @v2_types ~w(composite arrayOf codelist localizedText)

  # [whole-form-autosave] task-cb60c4bab77fbd06. The inputs inside an array,
  # composite or localized-text field carry NO phx-change of their own. When
  # the binding sits on the input, LiveView serializes ONLY that input
  # (view.js `pushInput` -> `serializeForm(form, opts, [inputEl.name])`), so
  # typing in the second row of `keywords: [alpha, beta, gamma]` posted just
  # `doc[keywords][1]` and the save stored `[betaX]` — every other row gone.
  # The Studio editor form already binds `phx-change="autosave"`, which posts
  # the whole form, rows and subfields included.
  @structured_on_change nil

  @doc """
  Returns `true` if `field` is a v2 plugin field type that this adapter
  handles. Accepts string-keyed maps (the on-disk shape from
  `SchemaDefinition.fields`) or `%Field{}` structs.
  """
  @spec v2?(map()) :: boolean()
  def v2?(%Field{type: t}) when t in @v2_types, do: true
  def v2?(%{"type" => t}) when t in @v2_types, do: true
  def v2?(_), do: false

  @doc """
  Returns the list of v2 type names this adapter handles. Useful for tests
  and for documenting the contract with WI1/WI2/WI3.
  """
  def v2_types, do: @v2_types

  @doc """
  Render `field` for the Studio editor. The caller is the existing Studio
  LiveView; `assigns` carries `editor_form` (and optionally `editor_schema`).

  Returns a Phoenix LiveView rendered struct. Callers should only invoke
  this when `v2?(field)` returns `true`. v1 fields fall through to
  StudioLive's `render_input/2`.
  """
  def render(assigns, %{"type" => type, "name" => name} = raw_field)
      when type in @v2_types do
    plugin = resolve_plugin(assigns, raw_field)
    parsed = to_field_struct(raw_field)
    value = field_value(assigns, name, type)
    path = "doc[#{name}]"
    # In the desk (the only host with a `:desk_base`) an input is named by
    # its bare field path, `cta.kind` as Sanity's Studio names it; elsewhere
    # nil, and the ids stay as they were.
    id_base =
      if is_binary(Map.get(assigns, :desk_base)),
        do: BarkparkWeb.Components.Fields.DomId.desk_segment(name)

    case type do
      "composite" ->
        FieldComponents.composite(%{
          field: parsed,
          value: ensure_map(value),
          errors: errors_for(assigns, name),
          warnings: warnings_for(assigns, name),
          on_change: @structured_on_change,
          plugin_name: plugin,
          path: path,
          switch_doc: PostIdentity.of(%{assigns: assigns}),
          id_segments: [name],
          # Picker context for reference / image subfields (Gyldendal E1.6).
          dataset: Map.get(assigns, :dataset, "production"),
          scope_prefix: Map.get(assigns, :scope_prefix, ""),
          api_token_raw: Map.get(assigns, :api_token_raw, ""),
          # The document a nested `visibleWhen` reads by default (task-9905a69475b1ff3b).
          root: Map.get(assigns, :editor_form),
          # Remounts a row's rich text editor when another row came under it (`RowMounts`).
          row_mounts: RowMounts.drawn(assigns),
          id_base: id_base,
          read_doc: desk_readonly?(assigns),
          # The titles for the item previews of an array inside this object (`Desk.ItemRefs`).
          ref_titles: visible_ref_titles(assigns)
        })

      "arrayOf" ->
        FieldComponents.array_of(%{
          field: parsed,
          value: ensure_list(value),
          errors: errors_for(assigns, name),
          warnings: warnings_for(assigns, name),
          on_change: @structured_on_change,
          on_reorder: "array_op",
          # A read-only desk document (its published version, an old
          # revision, a viewer): each item's menu offers Copy only (#26963).
          read_doc: desk_readonly?(assigns),
          plugin_name: plugin,
          path: path,
          switch_doc: PostIdentity.of(%{assigns: assigns}),
          id_segments: [name],
          # Picker context for reference rows (tsk-dossier-ref-picker).
          dataset: Map.get(assigns, :dataset, "production"),
          scope_prefix: Map.get(assigns, :scope_prefix, ""),
          api_token_raw: Map.get(assigns, :api_token_raw, ""),
          # The document a nested `visibleWhen` reads by default (task-9905a69475b1ff3b).
          root: Map.get(assigns, :editor_form),
          # Remounts a row's rich text editor when another row came under it (`RowMounts`).
          row_mounts: RowMounts.drawn(assigns),
          id_base: id_base,
          # The desk's titles of the items' reference targets (`Desk.ItemRefs`).
          ref_titles: visible_ref_titles(assigns),
          # And the whole targets, for the rows of an array of references,
          # which link to them in the next pane (`ArrayRefRow`).
          ref_targets: visible_ref_targets(assigns),
          ref_link: ref_link(assigns)
        })

      "codelist" ->
        FieldComponents.codelist(%{
          field: parsed,
          # A stored number is drawn as its text (`CodelistField`).
          value: if(is_number(value), do: value, else: ensure_string(value)),
          # A stored value that is no code (a number, an object) is drawn as
          # no code; the tree then posts nothing for it, so it is kept.
          kept: not (is_nil(value) or is_binary(value)),
          errors: errors_for(assigns, name),
          on_change: "autosave",
          plugin_name: plugin,
          path: path,
          id_base: id_base
        })

      "localizedText" ->
        FieldComponents.localized_text(%{
          field: parsed,
          value: ensure_map(value),
          errors: errors_for(assigns, name),
          on_change: @structured_on_change,
          path: path,
          wrap_key: widget_wrap_key(assigns),
          id_base: id_base
        })
    end
  end

  def render(assigns, _other) do
    # Defensive: if a caller invokes us on a non-v2 field, render nothing.
    # StudioLive will use `render_input/2` for v1 fields via the dispatch
    # check at the call site (see the `v2?/1` fork in
    # `StudioComponents.Editor.studio_field_renderer/1`).
    ~H""
  end

  defp visible_ref_titles(%{desk_viewer: %Barkpark.Content.CallerContext{} = viewer} = assigns) do
    if Map.get(assigns, :desk_item_ref_viewer) == viewer,
      do: Map.get(assigns, :desk_item_refs) || %{},
      else: %{}
  end

  defp visible_ref_titles(assigns), do: Map.get(assigns, :desk_item_refs) || %{}

  # The same guard for the targets: none read for another viewer.
  defp visible_ref_targets(%{desk_viewer: %Barkpark.Content.CallerContext{} = viewer} = assigns) do
    if Map.get(assigns, :desk_item_ref_viewer) == viewer,
      do: Map.get(assigns, :desk_item_ref_targets) || %{},
      else: %{}
  end

  defp visible_ref_targets(assigns), do: Map.get(assigns, :desk_item_ref_targets) || %{}

  # In a desk document pane (`EditorHost.pane/2`), where a reference row's
  # target opens: the pane after this one, from this row (`parentRefPath`),
  # in the page's perspective. nil in any other host: the row is then not a
  # link.
  defp ref_link(%{chain: [_ | _] = chain, view: %{index: index}, base: base})
       when is_integer(index) and is_binary(base) do
    fn id, type, path ->
      next = %{kind: :doc, id: id, type: type, parent_ref_path: path}
      chain |> Panes.open_after(index, next, base) |> Panes.in_perspective(chain)
    end
  end

  defp ref_link(_assigns), do: nil

  # ─── plugin owner resolution ────────────────────────────────────────────

  defp resolve_plugin(assigns, raw_field) do
    cond do
      is_binary(raw_field["plugin"]) and raw_field["plugin"] != "" ->
        raw_field["plugin"]

      schema_plugin(assigns) != nil ->
        schema_plugin(assigns)

      raw_field["type"] == "codelist" and is_binary(raw_field["codelistId"]) ->
        case String.split(raw_field["codelistId"], ":", parts: 2) do
          [plugin, _] when plugin != "" -> plugin
          _ -> "core"
        end

      # Composite / arrayOf top-level fields don't carry `codelistId` themselves;
      # walk the subtree and inherit the plugin prefix from the first nested
      # codelist. Without this, nested codelists default to `"core"` and look
      # up `core:<plugin>:<list>` → MISS → "(no codelist registered)" placeholder.
      raw_field["type"] in ["composite", "arrayOf"] ->
        case find_nested_codelist_plugin(raw_field) do
          nil -> "core"
          plugin -> plugin
        end

      true ->
        "core"
    end
  end

  # Walks composite / arrayOf subtrees for the first nested codelist's plugin
  # prefix. Returns `nil` when no nested codelist is found (the caller falls
  # back to `"core"`). For composites with codelists from multiple plugins
  # (rare polymorphic case) the first encountered prefix wins — documented
  # limitation.
  defp find_nested_codelist_plugin(%{"type" => "composite", "fields" => fields})
       when is_list(fields) do
    Enum.find_value(fields, &find_nested_codelist_plugin/1)
  end

  defp find_nested_codelist_plugin(%{"type" => "arrayOf", "of" => of}) when is_map(of) do
    find_nested_codelist_plugin(of)
  end

  defp find_nested_codelist_plugin(%{"type" => "codelist", "codelistId" => id})
       when is_binary(id) do
    case String.split(id, ":", parts: 2) do
      [plugin, _] when plugin != "" -> plugin
      _ -> nil
    end
  end

  defp find_nested_codelist_plugin(_), do: nil

  defp schema_plugin(%{editor_schema: %{plugin: plugin}}) when is_binary(plugin) and plugin != "",
    do: plugin

  defp schema_plugin(%{editor_schema: %{} = schema}) do
    case Map.get(schema, "plugin") do
      p when is_binary(p) and p != "" -> p
      _ -> nil
    end
  end

  defp schema_plugin(_), do: nil

  # ─── value extraction ───────────────────────────────────────────────────

  # The open document's published id plus the Studio form generation — the
  # same pair `FieldInputs.doc_wrap_id/4` keys top-level widgets by — so a v2
  # rich-text wrapper remounts on a document switch or a server-side value
  # replacement, and never while its own tab types.
  defp widget_wrap_key(assigns) do
    doc_key =
      case assigns do
        %{editor_doc: %{doc_id: id}} when is_binary(id) ->
          Barkpark.Content.DraftId.published_id(id)

        _ ->
          "doc"
      end

    case Map.get(assigns, :editor_form_gen, 0) do
      gen when is_integer(gen) and gen > 0 -> "#{doc_key}-g#{gen}"
      _ -> doc_key
    end
  end

  defp field_value(%{editor_form: form}, name, _type) when is_map(form), do: Map.get(form, name)
  defp field_value(_, _, _), do: nil

  defp ensure_map(v) when is_map(v), do: v
  defp ensure_map(_), do: %{}

  defp ensure_list(v) when is_list(v), do: v
  defp ensure_list(_), do: []

  defp ensure_string(v) when is_binary(v), do: v
  defp ensure_string(_), do: nil

  # The field's subtree out of `Validation.check_tree/3` (Gyldendal parity
  # E1.11): a map keyed by subfield name / row index, with the field's own
  # findings under `:__self__` — a bare list (own findings only, or a flat
  # legacy verdict) is lifted into that shape so the components never index a
  # list.
  defp errors_for(%{validation_errors: errs}, name) when is_map(errs), do: subtree(errs[name])
  defp errors_for(_, _), do: %{}

  defp warnings_for(%{validation_warnings: warns}, name) when is_map(warns),
    do: subtree(warns[name])

  defp warnings_for(_, _), do: %{}

  defp subtree(map) when is_map(map), do: map
  defp subtree(list) when is_list(list), do: %{__self__: list}
  defp subtree(_), do: %{}

  # ─── raw map → %Field{} conversion (mirrors SchemaDefinition.parse_field/2,
  # which is private; we deliberately avoid `Code.eval_*` per D7). ─────────

  @doc """
  The `%Field{}` the editor components render for a raw schema field map, the
  same parse `render/2` applies. The Portable Text block dialog uses it for a
  block type's fields (task-19392d1e6fc661e6).
  """
  def field_struct(%{} = raw), do: raw |> stringify() |> to_field_struct()

  defp to_field_struct(%{"type" => type, "name" => name} = raw) do
    base = %Field{
      name: name,
      type: type,
      title: raw["title"],
      options: raw["options"],
      validations: raw["validations"] || [],
      onix: raw["onix"],
      raw: raw
    }

    case type do
      "composite" ->
        %Field{
          base
          | fields:
              raw
              |> Map.get("fields", [])
              |> Enum.map(&to_field_struct_or_nil/1)
              |> Enum.reject(&is_nil/1)
        }

      # Several named member types (`of: [{"name": "ctaSection", ...}, ...]`,
      # Sanity's page-builder array). Each item names its member in `_type`.
      # Before, the list reached `stringify/1`, which takes a map only, and
      # the whole document route answered 500 (task-592dee75ffef0c06).
      "arrayOf" when is_map_key(raw, "of") and is_list(:erlang.map_get("of", raw)) ->
        members =
          raw["of"]
          |> Enum.filter(&is_map/1)
          |> Enum.map(&stringify/1)
          |> Enum.flat_map(fn member ->
            case member["name"] || member["type"] do
              member_name when is_binary(member_name) and member_name != "" ->
                field =
                  member
                  |> Map.put_new("type", member_name)
                  |> Map.put("name", member_name)
                  |> to_field_struct()

                [{member_name, field}]

              _ ->
                []
            end
          end)

        %Field{
          base
          | ordered: !!Map.get(raw, "ordered", false),
            of_types: Map.new(members)
        }

      "arrayOf" ->
        %Field{
          base
          | ordered: !!Map.get(raw, "ordered", false),
            of: item_struct(Map.get(raw, "of"), name)
        }

      "codelist" ->
        %Field{
          base
          | codelist_id: raw["codelistId"],
            version: raw["version"]
        }

      "localizedText" ->
        %Field{
          base
          | languages: raw["languages"] || [],
            format: localized_format(raw["format"] || "plain"),
            fallback_chain: raw["fallbackChain"] || []
        }

      _ ->
        base
    end
  end

  # The item of a single-shape array. No `of`, or an `of` that names no type
  # (`of: {"name": "w"}`), has no item to draw: nil, and `ArrayField` draws
  # the stored items read-only, as TanStack does. An untyped `of` crashed
  # the editor before (task-04004b6d634dd535).
  defp item_struct(%{} = of, name) do
    case of |> stringify() |> Map.put_new("name", "#{name}[item]") do
      %{"type" => type} = of when is_binary(type) -> to_field_struct(of)
      _untyped -> nil
    end
  end

  defp item_struct(_other, _name), do: nil

  defp to_field_struct_or_nil(%{"type" => _, "name" => _} = raw), do: to_field_struct(raw)

  defp to_field_struct_or_nil(other) when is_map(other),
    do: to_field_struct_or_nil(stringify(other))

  defp to_field_struct_or_nil(_), do: nil

  defp localized_format("rich"), do: :rich
  defp localized_format(_), do: :plain

  defp stringify(map) when is_map(map) do
    Map.new(map, fn
      {k, v} when is_atom(k) -> {Atom.to_string(k), v}
      {k, v} -> {k, v}
    end)
  end

  defp desk_readonly?(assigns),
    do:
      is_binary(Map.get(assigns, :desk_base)) and
        BarkparkWeb.Studio.Desk.ReadonlyFields.readonly?(assigns)
end
