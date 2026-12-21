defmodule Barkpark.Content.SchemaDefinition do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}

  schema "schema_definitions" do
    field :name, :string
    field :title, :string
    field :icon, :string
    field :visibility, :string, default: "public"

    # Row/ownership ACL opt-in (Phase 4, core-auth). When `true`, reads of this
    # type's documents are restricted by `Barkpark.Content.Scope.scope_to_owner/2`
    # (non-admin users see only their own + unowned rows; admins / api-tokens see
    # all), and writes stamp the acting user's id into `documents.owner_id`.
    # Defaults to `false` → byte-identical to today for every existing schema.
    field :owner_scoped, :boolean, default: false

    # Desk-placement opt-in (issue #8463). A non-plugin-owned schema that no
    # curated host group claimed is, by default, generic consumer content —
    # `Barkpark.Structure` gives it a browsable `:document_type_list` node
    # (same pane the curated host groups use) so any of a project's own
    # registered types can be opened and edited in Studio. `singleton: true`
    # opts a schema OUT of that generic bucket and into the siteSettings-style
    # behavior instead: a single `:document` node whose id equals the type
    # name (the config-object shape — one canonical row, no list to browse).
    # Defaults to `false` → a schema that never sets this is treated as
    # ordinary content, never silently buried as a dead singleton.
    #
    # This flag is the SOLE desk discriminant. `visibility` below is an access
    # control and is deliberately NOT consulted for placement (Gyldendal #25):
    # it defaults to "public", so keying placement on it stranded every schema
    # registered without an explicit `visibility`.
    # See `Barkpark.Structure.build_settings_group/3`.
    field :singleton, :boolean, default: false
    # Gyldendal parity E3.6: "document" (owns documents, sits on the desk) or
    # "object" (a named composite referenced by type name from other schemas,
    # inlined at read time; owns no documents, never on the desk).
    field :kind, :string, default: "document"
    field :fields, {:array, :map}, default: []
    field :dataset, :string, default: "production"
    field :cors_origins, {:array, :string}, default: []
    field :actions, {:array, :map}, default: []
    field :groups, {:array, :map}, default: []
    # Sanity's document-level fieldsets: `[%{"name", "title", "options"}]`.
    # A field joins one by its `fieldset` key.
    field :fieldsets, {:array, :map}, default: []
    field :desk_groups, {:array, :map}, default: []

    # Generic list-row preview (additive, SOFT — pure render metadata).
    # Names 1–2 content fields the Studio list panes show per row:
    #   %{"badge" => <field-or-spec>, "meta" => <field-or-spec>}
    # where a spec is a field-name string or %{"field" => f, "prefix" => p}.
    # Consumed generically by `BarkparkWeb.Studio.PaneBuilder` for every
    # doc type; empty map (default) → rows render unchanged.
    field :list_preview, :map, default: %{}
    # Gyldendal parity E3 — the schema-level DESK block. `orderings` is a list of
    # %{"field" => name, "direction" => "asc" | "desc"} the desk list applies
    # that together make the list's default sort. `sortOrderings` holds named
    # sorts the list's sort menu offers without changing that default. Empty
    # map == no declaration, the list keeps today's order.
    field :desk, :map, default: %{}
    field :initial_values, :map, default: %{}
    field :cross_validations, {:array, :map}, default: []

    # Expectation layer (additive, SOFT — never blocks a document).
    #   * `layout`  — ordered list interleaving field-refs with free-content
    #                 region markers; see `default_layout/1` for the shape.
    #   * `prefill`  — scaffold used to pre-fill a new document; evolves the
    #                 flat `initial_values`. See `default_prefill/1`.
    field :layout, {:array, :map}, default: []
    field :prefill, :map, default: %{}
    # Which writes a READ seat may make on this type (task-97702b326b8bfd6d):
    # `%{"create" => bool, "patchFields" => [field]}`; nil = none.
    # Enforced by `Barkpark.Content.ReaderWrites`.
    field :reader_writes, :map
    # The ids of a type's fixed set of documents (task-f4c80d82cc25b19b); nil =
    # no limit. Enforced by `Barkpark.Content.FixedDocuments`.
    field :fixed_documents, {:array, :string}
    # Sanity's document-type keys (gh-27014). `live_edit` (`liveEdit` on the
    # wire): every write lands on the published document, no draft
    # (`Barkpark.Content.LiveEdit`). `deprecated`: `%{"reason" => text}`, served
    # back so a studio can show the reason and leave the type out of "Create
    # new"; nil = not deprecated.
    field :live_edit, :boolean, default: false
    field :deprecated, :map

    belongs_to :workspace, Barkpark.Tenancy.Workspace, type: :binary_id
    belongs_to :project, Barkpark.Tenancy.Project, type: :binary_id

    # W2 additive seam. `:dataset_entity` — the legacy `dataset` STRING field
    # still owns `:dataset` (dual presence). FK column is `dataset_id`.
    belongs_to :dataset_entity, Barkpark.Tenancy.Dataset,
      foreign_key: :dataset_id,
      type: :binary_id

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  def changeset(schema_def, attrs) do
    schema_def
    |> cast(
      attrs
      |> alias_reader_writes()
      |> Barkpark.Content.FixedDocuments.alias_key()
      |> Barkpark.Content.LiveEdit.alias_key()
      |> normalise_rich_text_aliases(),
      [
        :name,
        :title,
        :icon,
        :visibility,
        :owner_scoped,
        :singleton,
        :kind,
        :fields,
        :dataset,
        :cors_origins,
        :actions,
        :groups,
        :fieldsets,
        :desk_groups,
        :desk,
        :list_preview,
        :initial_values,
        :cross_validations,
        :layout,
        :prefill,
        :reader_writes,
        :fixed_documents,
        :live_edit,
        :deprecated,
        :workspace_id,
        :project_id,
        :dataset_id
      ]
    )
    |> validate_required([:name, :title])
    |> validate_inclusion(:visibility, ~w(public private))
    |> validate_inclusion(:kind, ~w(document object))
    |> validate_no_bare_required()
    |> validate_array_of()
    |> validate_unique_field_names()
    |> validate_rich_text_formats()
    |> validate_inline_field_names()
    |> validate_visible_when_scopes()
    |> validate_field_rules()
    |> validate_reference_filters()
    |> validate_desk_group_filters()
    |> validate_desk_block()
    |> validate_desk_views()
    |> validate_desk_sort_orderings()
    |> validate_desk_editor()
    |> validate_reader_writes()
    |> Barkpark.Content.Derived.Rules.validate_changeset()
    |> Barkpark.Content.FixedDocuments.validate()
    |> Barkpark.Content.LiveEdit.validate_deprecated()
    # W2 uniqueness flip: schema identity is now (name, dataset_id) — a project
    # can hold the same schema NAME in distinct datasets (e.g. "post" in
    # production + test), so the dataset_id leaf keeps them from colliding. The
    # `dataset` STRING stays as a mirror.
    |> unique_constraint([:name, :dataset_id],
      name: :schema_definitions_name_dataset_id_index
    )
    # Companion to the (name, dataset_id) index: rows with a NULL dataset_id are
    # NOT protected by that index (Postgres treats each NULL as distinct), so a
    # PARTIAL unique index on (name, dataset) WHERE dataset_id IS NULL backstops
    # the flat-deployment case (no project → no dataset_id). Map its violation
    # to a changeset error instead of a raised Ecto.ConstraintError.
    |> unique_constraint([:name, :dataset],
      name: :schema_definitions_name_dataset_null_dataset_id_index
    )
    # ...split by owner since 20261005210000: the index above now covers shared
    # rows (workspace_id NULL) and this one each workspace's own rows.
    |> unique_constraint([:name, :dataset],
      name: :schema_definitions_ws_name_dataset_null_dataset_id_index
    )
    # FK-abort containment (Felix W16). `workspace_id/project_id/dataset_id` are
    # real Postgres FKs (schema_definitions_<col>_fkey, migration
    # 20260527160000_cascade_content_on_scope_delete). `Content.upsert_schema/3`
    # writes this changeset raw via Repo.insert()/update() — without these, an
    # insert referencing a scope row deleted concurrently RAISES Ecto.ConstraintError
    # (a 500) instead of returning {:error, changeset}. Bare calls → Ecto-default
    # constraint names.
    |> foreign_key_constraint(:workspace_id)
    |> foreign_key_constraint(:project_id)
    |> foreign_key_constraint(:dataset_id)
  end

  # THE BARE `required` SPELLING IS REFUSED (owner ruling #48,
  # task-09b145e53c43fd58). `{name, type, required: true}` is the Sanity habit,
  # but `Barkpark.Content.Validation` reads the rule only from
  # `validation: {required: true}`, so the bare key was stored, echoed back as
  # required, and never checked: documents published with the field empty.
  # Refusing it at schema apply ends that silent trap. A census found no stored
  # schema using the bare key on three servers. Only a CHANGED `fields` list
  # is checked, so an unrelated update to an old row is never blocked.
  defp validate_no_bare_required(changeset) do
    case get_change(changeset, :fields) do
      fields when is_list(fields) ->
        case bare_required_paths(fields, []) do
          [] ->
            changeset

          paths ->
            add_error(
              changeset,
              :fields,
              "#{Enum.map_join(paths, ", ", &~s("#{&1}"))}: top-level `required` is not a " <>
                "supported rule and is never checked; write it as " <>
                "`\"validation\": {\"required\": true}` (validation.required)"
            )
        end

      _ ->
        changeset
    end
  end

  # An `arrayOf` must name its items' type (`ArrayOfCheck`,
  # task-33f3ce6c95c48851). Only a CHANGED `fields` list is checked, so an
  # unrelated update to an old row is never blocked.
  defp validate_array_of(changeset) do
    case get_change(changeset, :fields) do
      fields when is_list(fields) ->
        fields
        |> Barkpark.Content.SchemaDefinition.ArrayOfCheck.problems()
        |> Enum.reduce(changeset, fn msg, cs -> add_error(cs, :fields, msg) end)

      _ ->
        changeset
    end
  end

  # A field name appears once in its list (`UniqueFieldNames`), at any depth:
  # two `title` fields drew two desk inputs with one id. Only a CHANGED
  # `fields` list is checked, so an unrelated update to an old row is never
  # blocked.
  defp validate_unique_field_names(changeset) do
    case get_change(changeset, :fields) do
      fields when is_list(fields) ->
        fields
        |> Barkpark.Content.SchemaDefinition.UniqueFieldNames.problems()
        |> Enum.reduce(changeset, fn msg, cs -> add_error(cs, :fields, msg) end)

      _ ->
        changeset
    end
  end

  # Inline object field names that collide with the node's own keys
  # (task-85fee859cf3bfef6). An inline object is stored flat inside prose,
  # `{type: name, ...fields}`, so a declared field named `type` would overwrite
  # the discriminator, and `_type`/`_key` are the Sanity spellings an import
  # maps or drops. Every renderer reads `children` as a wrapper's inline run,
  # `content` as a block wrapper, and `marks` as a text leaf's marks, so a field
  # with one of those names would be rendered as something else. `text` is NOT
  # reserved: an inline object is never a text leaf (its `type` is its declared
  # name), the built-in verdict chip already carries `text`, and so does the
  # Sanity chip this feature exists for.
  @inline_reserved_field_names ~w(type _type _key marks children content)

  @doc false
  def declares_field?(%{fields: fields}, name) when is_list(fields) do
    Enum.any?(fields, fn
      %{"name" => ^name} -> true
      %{name: ^name} -> true
      _ -> false
    end)
  end

  def declares_field?(_schema, _name), do: false

  @doc "Field names an inline object (`blocks.inline`) may not declare."
  def inline_reserved_field_names, do: @inline_reserved_field_names

  defp validate_inline_field_names(changeset) do
    case get_change(changeset, :fields) do
      fields when is_list(fields) ->
        Enum.reduce(inline_reserved_field_paths(fields, "/fields"), changeset, fn {path, name},
                                                                                  cs ->
          add_error(
            cs,
            :fields,
            "#{path}: inline object field name `#{name}` is reserved; it collides with " <>
              "the inline node's own keys (#{Enum.join(@inline_reserved_field_names, ", ")})",
            validation: :inline_field_reserved
          )
        end)

      _ ->
        changeset
    end
  end

  @doc false
  # `{path, name}` for every reserved field name a `blocks.inline` entry declares,
  # in any richText field, including one nested in a composite or arrayOf.
  def inline_reserved_field_paths(fields, prefix) when is_list(fields) do
    fields
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {%{} = f, i} ->
        f = Map.new(f, fn {k, v} -> {to_string(k), v} end)
        path = "#{prefix}/#{i}"

        own =
          case f["blocks"] do
            %{} = b ->
              for {%{} = entry, j} <- Enum.with_index(List.wrap(b["inline"] || b[:inline])),
                  {%{} = field, k} <-
                    Enum.with_index(List.wrap(entry["fields"] || entry[:fields])),
                  name = field["name"] || field[:name],
                  name in @inline_reserved_field_names,
                  do: {"#{path}/blocks/inline/#{j}/fields/#{k}", name}

            _ ->
              []
          end

        nested_of =
          case f["of"] do
            %{} = one -> inline_reserved_field_paths([one], "#{path}/of")
            list when is_list(list) -> inline_reserved_field_paths(list, "#{path}/of")
            _ -> []
          end

        own ++ inline_reserved_field_paths(List.wrap(f["fields"]), "#{path}/fields") ++ nested_of

      _ ->
        []
    end)
  end

  def inline_reserved_field_paths(_fields, _prefix), do: []

  # A reference field's `options.filter` must be GROQ that parses with its
  # `filterParams` (task-281dfb5b6e350517), so a typo is refused at apply
  # instead of leaving the picker with no hits.
  defp validate_reference_filters(changeset) do
    case get_change(changeset, :fields) do
      fields when is_list(fields) ->
        fields
        |> Barkpark.Content.ReferenceFilter.problems()
        |> Enum.reduce(changeset, fn msg, cs -> add_error(cs, :fields, msg) end)

      _ ->
        changeset
    end
  end

  # A `pattern` that does not compile, and a `hidden` or `readOnly` condition
  # that cannot be read (`FieldRulesCheck`, task-3e869c5cf35966c0). Only a
  # CHANGED `fields` list is checked, so an unrelated update to an old row is
  # never blocked.
  defp validate_field_rules(changeset) do
    fields_changed? = is_list(get_change(changeset, :fields))
    kind_to_document? = get_change(changeset, :kind) == "document"

    case {fields_changed? or kind_to_document?, get_field(changeset, :fields)} do
      {true, fields} when is_list(fields) ->
        nested? = get_field(changeset, :kind) == "object"

        fields
        |> Barkpark.Content.SchemaDefinition.FieldRulesCheck.problems(nested?)
        |> Enum.reduce(changeset, fn msg, cs -> add_error(cs, :fields, msg) end)

      _ ->
        changeset
    end
  end

  # `visibleWhen.scope` (task-9905a69475b1ff3b): "document" (default) or
  # "parent". A document schema's top-level field has no parent, so "parent"
  # there is refused with its path instead of silently reading the document
  # root. A `kind: "object"` schema's top-level fields have one.
  defp validate_visible_when_scopes(changeset) do
    case get_change(changeset, :fields) do
      fields when is_list(fields) ->
        # A named object type's own fields sit inside the object where it is used.
        nested? = get_field(changeset, :kind) == "object"

        Enum.reduce(visible_when_scope_problems(fields, [], nested?), changeset, fn msg, cs ->
          add_error(cs, :fields, msg)
        end)

      _ ->
        changeset
    end
  end

  @doc false
  # One message per field whose `visibleWhen.scope` is not allowed where it sits.
  def visible_when_scope_problems(fields, prefix, nested?) when is_list(fields) do
    Enum.flat_map(fields, fn
      field when is_map(field) ->
        name = to_string(fget(field, "name") || "?")
        path = Enum.join(prefix ++ [name], ".")
        own = scope_problem(visible_when_of(field), path, nested?)

        kids =
          case fget(field, "fields") do
            list when is_list(list) -> visible_when_scope_problems(list, prefix ++ [name], true)
            _ -> []
          end

        of =
          case fget(field, "of") do
            %{} = d ->
              # The single `of` descriptor has no name of its own: its predicate
              # sits at the list path, its subfields under it.
              item = prefix ++ [name <> "[]"]

              scope_problem(visible_when_of(d), Enum.join(item, "."), true) ++
                visible_when_scope_problems(List.wrap(fget(d, "fields")), item, true)

            list when is_list(list) ->
              visible_when_scope_problems(list, prefix ++ [name <> "[]"], true)

            _ ->
              []
          end

        own ++ kids ++ of

      _ ->
        []
    end)
  end

  def visible_when_scope_problems(_fields, _prefix, _nested?), do: []

  defp scope_problem(%{} = pred, path, nested?) do
    case group_of(pred) do
      preds when is_list(preds) -> Enum.flat_map(preds, &scope_problem(&1, path, nested?))
      nil -> leaf_scope_problem(pred, path, nested?)
    end
  end

  defp scope_problem(_, _, _), do: []

  defp leaf_scope_problem(pred, path, nested?) do
    path = String.trim_trailing(path, ".")

    case Map.get(pred, "scope", Map.get(pred, :scope)) do
      nil ->
        []

      "document" ->
        []

      "parent" when nested? ->
        []

      "parent" ->
        [
          ~s("#{path}": visibleWhen "scope": "parent" needs an enclosing object or array item, ) <>
            ~s(and a top-level field has none; use "document" \(the default\) to read the document)
        ]

      other ->
        [~s("#{path}": visibleWhen "scope" must be "document" or "parent", got #{inspect(other)})]
    end
  end

  # The predicate list of an `all` / `any` group, or nil for a single predicate.
  defp group_of(pred) do
    Enum.find_value([pred["all"], pred[:all], pred["any"], pred[:any]], &if(is_list(&1), do: &1))
  end

  # `fget/2` falls back to `String.to_existing_atom/1`, which raises when no
  # module has interned the atom yet; read the predicate by its string key and
  # only use an atom key the map actually has.
  defp visible_when_of(%{"visibleWhen" => pred}), do: pred
  defp visible_when_of(%{visibleWhen: pred}), do: pred
  defp visible_when_of(_), do: nil

  @doc false
  # Field paths (`seo.title`, `rows[].label`) whose definition carries the bare
  # `required` key, depth-first in declaration order.
  def bare_required_paths(fields, prefix) when is_list(fields) do
    Enum.flat_map(fields, fn
      field when is_map(field) ->
        name = to_string(fget(field, "name") || "?")
        path = Enum.join(prefix ++ [name], ".")

        own =
          if Map.has_key?(field, "required") or Map.has_key?(field, :required),
            do: [path],
            else: []

        kids =
          case fget(field, "fields") do
            list when is_list(list) -> bare_required_paths(list, prefix ++ [name])
            _ -> []
          end

        of =
          case fget(field, "of") do
            %{} = descriptor ->
              descriptor_paths(descriptor, prefix ++ [name <> "[]"])

            list when is_list(list) ->
              Enum.flat_map(list, fn
                %{} = d -> descriptor_paths(d, prefix ++ [name <> "[]"])
                _ -> []
              end)

            _ ->
              []
          end

        own ++ kids ++ of

      _ ->
        []
    end)
  end

  def bare_required_paths(_fields, _prefix), do: []

  # An `of` descriptor is a field without a name of its own: its bare
  # `required` is reported at the list path, its subfields under it.
  defp descriptor_paths(descriptor, prefix) do
    own =
      if Map.has_key?(descriptor, "required") or Map.has_key?(descriptor, :required),
        do: [Enum.join(prefix, ".")],
        else: []

    kids =
      case fget(descriptor, "fields") do
        list when is_list(list) -> bare_required_paths(list, prefix)
        _ -> []
      end

    own ++ kids
  end

  defp fget(map, key) when is_binary(key) do
    case Map.fetch(map, key) do
      {:ok, v} -> v
      :error -> Map.get(map, String.to_existing_atom(key))
    end
  end

  # `desk_groups` is a bare `{:array, :map}` — until this guard, NOTHING checked
  # what was inside one. A chip carrying a typo'd filter op
  # (`%{"filter" => %{"status" => %{"bogus" => "x"}}}`) was accepted at WRITE,
  # stored, and then detonated at RENDER inside the Studio LiveView, because the
  # query builder now refuses an unsupported op instead of silently returning
  # every row. Catching it here is the honest half of that trade: the person who
  # can fix the typo is the one who gets the error, at the moment they make it.
  #
  # Only a CHANGED `desk_groups` is validated (`get_change/2`), so an unrelated
  # update to a schema that already stores a bad chip is not blocked — that chip
  # is handled at render by `BarkparkWeb.Studio.PaneBuilder`'s pre-flight.
  #
  # The error names the field as well as the op: this is an authenticated admin
  # write path, on the caller's OWN schema, so there is no field-visibility gate
  # to sit past (unlike the read-path envelope — see
  # `Barkpark.Content.InvalidFilterError`).
  # `desk.orderings` must be a list of %{"field" => binary, "direction" =>
  # "asc"|"desc"} — validated only when changed, like desk_groups, so an
  # unrelated update never reds on a legacy value.
  defp validate_desk_block(changeset) do
    case get_change(changeset, :desk) do
      %{} = desk ->
        case Map.get(desk, "orderings") || Map.get(desk, :orderings) do
          nil ->
            changeset

          list when is_list(list) ->
            case Enum.find(list, &(not valid_ordering?(&1))) do
              nil ->
                changeset

              bad ->
                add_error(
                  changeset,
                  :desk,
                  "orderings entries must be %{\"field\" => name, \"direction\" => \"asc\" | \"desc\"}, got #{inspect(bad)}"
                )
            end

          other ->
            add_error(changeset, :desk, "orderings must be a list, got #{inspect(other)}")
        end

      _ ->
        changeset
    end
  end

  # `desk.sortOrderings` (task-fa57815041bead3d) — Sanity's `orderings`: named
  # sorts the desk list's sort menu offers. Choosing none keeps the list's
  # default order, so declaring them never changes how a list opens. Each entry
  # is %{"name" => id, "title" => label, "by" => [ordering, …]}, where an
  # ordering has the `desk.orderings` entry shape.
  #
  #   "desk": {"sortOrderings": [{"name": "manual", "title": "Manual order",
  #                               "by": [{"field": "orderRank", "direction": "asc"}]}]}
  defp validate_desk_sort_orderings(changeset) do
    case get_change(changeset, :desk) do
      %{} = desk ->
        case Map.get(desk, "sortOrderings") || Map.get(desk, :sortOrderings) do
          nil ->
            changeset

          list when is_list(list) ->
            case Enum.find(list, &(not valid_sort_ordering?(&1))) do
              nil ->
                changeset

              bad ->
                add_error(
                  changeset,
                  :desk,
                  "sortOrderings entries need a non-empty \"name\" and \"title\" and a " <>
                    "non-empty \"by\" list of %{\"field\" => name, \"direction\" => \"asc\" | \"desc\"}, " <>
                    "got #{inspect(bad)}"
                )
            end

          other ->
            add_error(changeset, :desk, "sortOrderings must be a list, got #{inspect(other)}")
        end

      _ ->
        changeset
    end
  end

  defp valid_sort_ordering?(%{} = o) do
    name = Map.get(o, "name") || Map.get(o, :name)
    title = Map.get(o, "title") || Map.get(o, :title)
    by = Map.get(o, "by") || Map.get(o, :by)

    is_binary(name) and name != "" and is_binary(title) and title != "" and is_list(by) and
      by != [] and Enum.all?(by, &valid_ordering?/1)
  end

  defp valid_sort_ordering?(_), do: false

  # `desk.editor` — the editor a type's documents open in: "freeform" (the
  # block editor) or "classic" (the schema form, also the default when absent).
  # The toggle still switches either way (task-d80fe8cbfdc9cbcc).
  @desk_editors ~w(freeform classic)

  defp validate_desk_editor(changeset) do
    case get_change(changeset, :desk) do
      %{} = desk ->
        case Map.get(desk, "editor", Map.get(desk, :editor)) do
          nil ->
            changeset

          editor when editor in @desk_editors ->
            changeset

          other ->
            add_error(
              changeset,
              :desk,
              "editor must be \"freeform\" or \"classic\", got #{inspect(other)}"
            )
        end

      _ ->
        changeset
    end
  end

  # Gyldendal parity E10 — `desk.views`: Sanity's `defaultDocumentNode` adds a
  # tab beside «Felt» that lists OTHER documents related to the open one
  # («Bøker i serien», «Bøker av forfatteren», «Utgivelser i kategorien»). The
  # declaration lives under `desk` rather than in a column of its own so a
  # schema gains views with no migration, beside `orderings` and `hidden`.
  #
  #   "desk": {"views": [{"id": "boker-i-serien", "title": "Bøker i serien",
  #                       "type": "publication", "by": "content.series",
  #                       "icon": "book",
  #                       "orderings": [{"field": "title", "direction": "asc"}]}]}
  #
  # `by` is the FIELD PATH on the listed type that holds the reference back to
  # the open document, in the same grammar a desk filter uses. Every key but
  # `icon` and `orderings` is required: a view missing one would render a tab
  # that lists nothing, which reads to an editor as "there are none".
  #
  # A path that ends in `[]` or `[]._ref` names an ARRAY of references
  # (`content.parentCategories[]._ref`), and the view matches an element of
  # it. `[]` anywhere else is refused, because no read answers it.
  defp validate_desk_views(changeset) do
    case get_change(changeset, :desk) do
      %{} = desk ->
        case Map.get(desk, "views") || Map.get(desk, :views) do
          nil ->
            changeset

          list when is_list(list) ->
            case Enum.find(list, &(not valid_view?(&1))) do
              nil ->
                changeset

              bad ->
                add_error(
                  changeset,
                  :desk,
                  "views entries need non-empty \"id\", \"title\", \"type\" and \"by\" " <>
                    "(plus optional \"icon\" and valid \"orderings\"); \"by\" may end in " <>
                    "\"[]\" or \"[]._ref\" for an array of references and holds no other " <>
                    "\"[]\", got #{inspect(bad)}"
                )
            end

          other ->
            add_error(changeset, :desk, "views must be a list, got #{inspect(other)}")
        end

      _ ->
        changeset
    end
  end

  defp valid_view?(%{} = v) do
    # String key first, atom key second, and the atom is a LITERAL — never
    # `String.to_existing_atom/1` on the loop variable, which raises for a key
    # no atom exists for and would turn a validation into a 500.
    required =
      Enum.all?(
        [
          Map.get(v, "id") || Map.get(v, :id),
          Map.get(v, "title") || Map.get(v, :title),
          Map.get(v, "type") || Map.get(v, :type),
          Map.get(v, "by") || Map.get(v, :by)
        ],
        fn val -> is_binary(val) and String.trim(val) != "" end
      )

    orderings =
      case Map.get(v, "orderings") || Map.get(v, :orderings) do
        nil -> true
        list when is_list(list) -> Enum.all?(list, &valid_ordering?/1)
        _ -> false
      end

    required and orderings and valid_view_by?(Map.get(v, "by") || Map.get(v, :by))
  end

  defp valid_view?(_), do: false

  # `[]` only as the array marker at the end: `a.b[]` or `a.b[]._ref`.
  defp valid_view_by?(by) when is_binary(by) do
    base =
      cond do
        String.ends_with?(by, "[]._ref") -> binary_part(by, 0, byte_size(by) - 7)
        String.ends_with?(by, "[]") -> binary_part(by, 0, byte_size(by) - 2)
        true -> by
      end

    base != "" and not String.contains?(base, ["[", "]"])
  end

  defp valid_view_by?(_), do: false

  defp valid_ordering?(%{} = o) do
    field = Map.get(o, "field") || Map.get(o, :field)
    dir = Map.get(o, "direction") || Map.get(o, :direction) || "asc"
    is_binary(field) and field != "" and dir in ["asc", "desc"]
  end

  defp valid_ordering?(_), do: false

  @doc """
  True when `view` is a well-formed `desk.views` entry. A declared desk list
  (`deskStructure`) checks its own `views` with the same rule.
  """
  def valid_desk_view?(view), do: valid_view?(view)

  defp validate_desk_group_filters(changeset) do
    case get_change(changeset, :desk_groups) do
      groups when is_list(groups) ->
        case Enum.find_value(groups, &offending_desk_group_filter/1) do
          nil -> changeset
          message -> add_error(changeset, :desk_groups, message)
        end

      _ ->
        changeset
    end
  end

  defp offending_desk_group_filter(group) when is_map(group) do
    name = Map.get(group, "name") || Map.get(group, :name) || "(unnamed)"

    case Map.get(group, "filter") || Map.get(group, :filter) do
      nil ->
        nil

      filter ->
        case Barkpark.Content.Query.validate_filter_map(filter) do
          :ok ->
            nil

          {:error, {nil, :not_a_map}} ->
            "desk group #{inspect(to_string(name))}: filter must be a map of " <>
              "field => %{op => value}"

          {:error, {field, op}} ->
            "desk group #{inspect(to_string(name))}: unsupported filter operator " <>
              "#{inspect(op)} on field #{inspect(field)}; valid operators: " <>
              Enum.join(Barkpark.Content.Query.valid_filter_ops(), ", ")
        end
    end
  end

  defp offending_desk_group_filter(_group), do: nil

  # ─────────────────────────────────────────────────────────────────────────────
  # Schema Definition v2 spec — Phase 0 (masterplan-20260425-085425, decisions
  # 7, 12, 17, 20). Compile-time data-only DSL — NO Code.eval, NO runtime macro
  # evaluation, NO dynamic compilation. Owns:
  #
  #   * nested `composite` (object with named subfields)
  #   * `arrayOf` (with `ordered: true|false`)
  #   * `codelist` (with `version: integer`)
  #   * `localizedText` (with `languages`, `format`, `fallbackChain`)
  #   * top-level `validations: [...]` slot (rule evaluator ships in Phase 3)
  #   * per-field `onix:` metadata pass-through (emission ships in Phase 6)
  #   * reserved namespaces:
  #       - `bp_*`           plugin custom fields (locked — audit clean)
  #       - `plugin:<n>:<f>` plugin private fields (rejected for non-plugin
  #                          schemas via parse/2 `plugin:` opt)
  # ─────────────────────────────────────────────────────────────────────────────

  @plugin_reserved_prefix "plugin:"
  @plugin_custom_prefix "bp_"

  @v2_field_types ~w(composite arrayOf codelist localizedText)
  @number_types ~w(number integer float)
  @valid_localized_formats ~w(plain rich)

  @doc "Reserved field-name prefix for plugin-private fields."
  def plugin_reserved_prefix, do: @plugin_reserved_prefix

  @doc "Locked plugin custom-field prefix (Phase 0 audit: no collisions)."
  def plugin_custom_prefix, do: @plugin_custom_prefix

  defmodule Parsed do
    @moduledoc false
    defstruct [:name, :title, :version, :fields, :validations, :raw]

    @type t :: %__MODULE__{
            name: String.t() | nil,
            title: String.t() | nil,
            version: 1 | 2,
            fields: [Barkpark.Content.SchemaDefinition.Field.t()],
            validations: [map()],
            raw: map()
          }
  end

  defmodule Field do
    @moduledoc false
    defstruct [
      :name,
      :type,
      :title,
      :options,
      # composite
      :fields,
      # arrayOf — single-shape (legacy, unchanged): :of is a %Field{}.
      :of,
      # arrayOf — several NAMED member types (task-b3ebbd3ab1575e2a): a
      # `name => %Field{}` map, mutually exclusive with :of (parse_field_type
      # sets exactly one of the two, never both). nil/empty for every
      # existing schema, so a schema that never used this stays
      # byte-identical. Each array item is discriminated by its own
      # `"_type"` key against this map's keys, mirroring Sanity's object
      # arrays — the whole point of this field (post.links: externalLink |
      # docLink).
      :of_types,
      :ordered,
      # codelist
      :codelist_id,
      :version,
      # localizedText
      :languages,
      :format,
      :fallback_chain,
      # passthrough
      :onix,
      :validations,
      # sidebar-test classification (pd-doctrine t7, rule 4). Data-only, additive,
      # opt-in — codifies "does this field read as part of the article?" as a
      # SCHEMA FACT rather than editor folklore. Consumed later by sidebar-v2 (D1
      # says the schema-v2 generalization lands as pure metadata; no editor
      # consumer this wave). Valid values are EXACTLY:
      #   * `"body"`    — reads as the article (title, body, rich text, featured
      #                   image, content blocks).
      #   * `"sidebar"` — WordPress-style right rail (slug, status, taxonomies,
      #                   relations, dates, trade metadata, settings).
      #   * `nil`       — unclassified (the attribute is absent). Byte-compatible
      #                   with every existing schema; a schema without `surface`
      #                   parses and round-trips unchanged (D3-additive).
      # Any other value is rejected as `{:error, :field_surface_invalid}`.
      :surface,
      # field-encryption marker (Phase 2, core-auth). Data-only — `true` flags a
      # field whose value is stored ciphertext-at-rest via
      # `Barkpark.Content.Encryption` on the write path. No migration: this lives
      # on the parsed Field struct, derived from the schema's `fields` JSON.
      # Defaults to `false` when the attribute is absent (legacy schemas).
      :encrypted,
      :raw,
      # field-visibility metadata (Phase 3, core-auth). Data-only, additive,
      # opt-in — consumed ONLY by `Barkpark.Content.Envelope.render/3`, which is
      # the single output chokepoint that DROPS a field a caller may not see.
      # No migration: these live inline in the schema's `fields` JSON.
      #   * `private`     — `true` hides the field from every non-admin caller.
      #   * `visibility`  — "public" | "private" | "owner_only" (no validation).
      #   * `readable_by`  — allowlist of user_ids / token_ids that may see it.
      # Absent ⇒ `private: false`, `visibility: nil`, `readable_by: []` ⇒ public,
      # so a legacy schema is byte-identical to today.
      private: false,
      visibility: nil,
      readable_by: []
    ]

    @type t :: %__MODULE__{}
  end

  @doc """
  Parses a v2 schema map and returns `{:ok, %Parsed{}}` or `{:error, reason}`.

  Accepts atom-keyed or string-keyed maps. The result's `version` field is `2`
  if any top-level field uses a v2 type (`composite`, `arrayOf`, `codelist`,
  `localizedText`); otherwise `1` (a "flat" schema — see `flat?/1`).

  ## Options

    * `:plugin` — when set to a plugin name string (e.g. `"onixedit"`), fields
      named `plugin:<plugin>:<field>` are allowed (matching their own plugin
      namespace). Defaults to `false`, which rejects any field name in the
      reserved `plugin:` namespace.
  """
  @spec parse(map(), keyword()) :: {:ok, Parsed.t()} | {:error, term()}
  def parse(schema, opts \\ [])

  def parse(schema, opts) when is_map(schema) do
    plugin = Keyword.get(opts, :plugin, false)
    schema_str = stringify(schema)

    with {:ok, fields_raw} <- fetch_fields(schema_str),
         {:ok, parsed_fields} <-
           parse_fields(fields_raw, plugin, Map.get(schema_str, "kind") == "object"),
         {:ok, validations} <- parse_validations(Map.get(schema_str, "validations", [])) do
      version = if Enum.any?(parsed_fields, &v2_shape?/1), do: 2, else: 1

      {:ok,
       %Parsed{
         name: Map.get(schema_str, "name"),
         title: Map.get(schema_str, "title"),
         version: version,
         fields: parsed_fields,
         validations: validations,
         raw: schema_str
       }}
    end
  end

  def parse(_, _), do: {:error, :schema_must_be_a_map}

  @doc """
  Returns `true` for legacy schemas (no v2 field types and empty `validations`
  slot). The recursive validator (W2.2) calls this to decide `flat_mode`.

  Existing seed schemas (post, author, page, …) MUST return `true` here — that
  is the legacy-parity invariant locked by the masterplan.
  """
  @spec flat?(Parsed.t() | map()) :: boolean()
  def flat?(%Parsed{} = parsed) do
    parsed.validations == [] and not Enum.any?(parsed.fields, &v2_shape?/1)
  end

  def flat?(schema) when is_map(schema) do
    case parse(schema) do
      {:ok, parsed} -> flat?(parsed)
      {:error, _} -> false
    end
  end

  # ─────────────────────────────────────────────────────────────────────────────
  # Expectation layer — Exp-P1 (barkpark-u7q5). An Expectation is today's
  # schema_definition PLUS two additive, SOFT parts: `layout` and `prefill`.
  # Both are metadata, never constraints — a document with missing or reordered
  # fields is always valid. These pure functions DERIVE a sensible default
  # Expectation from an existing schema so nothing has to migrate.
  #
  # ## Shapes
  #
  #   layout  = [
  #     %{"kind" => "field",  "name" => "title", "max" => 1, "enforce" => false},
  #     %{"kind" => "field",  "name" => "slug",  "max" => 1, "enforce" => false},
  #     ...one entry per top-level field, in declared order...,
  #     %{"kind" => "region", "name" => "body"}   # trailing free-content region
  #   ]
  #
  #   prefill = the schema's `initial_values` map verbatim (a flat scaffold),
  #             or `%{}` when none is declared.
  #
  # A `field` entry references a top-level field by `name`. It MAY carry optional
  # CARDINALITY keys (EX1, barkpark-q39y):
  #
  #   * `"max"`     — integer cap on how many bound blocks of this field a
  #                   document may hold; `nil`/absent means unlimited.
  #   * `"enforce"` — boolean (default `false`). When `true`, the cap is HARD:
  #                   inserting past `max` is rejected. When `false`, the cap is
  #                   SOFT: the slash menu hides the field at the cap, but a
  #                   block can still be inserted programmatically.
  #
  # A `region` entry marks a free-content area (rich blocks live here) and is
  # UNCHANGED — it carries no cardinality. The derived default always appends
  # exactly one trailing `body` region.
  # ─────────────────────────────────────────────────────────────────────────────

  @default_region_name "body"

  @doc """
  Synthesize a default `layout` from a schema's field order.

  Accepts a `%SchemaDefinition{}`, a `%Parsed{}`, or a raw schema map. Each
  top-level field becomes a
  `%{"kind" => "field", "name" => <name>, "max" => 1, "enforce" => false}` entry
  in declared order (EX1: each derived field is expected exactly once, SOFTLY —
  the slash menu hides it at the cap but never blocks an insert), followed by
  one trailing `%{"kind" => "region", "name" => "body"}` free-content marker.

  Fields without a usable string `name` are skipped. The region is appended
  unless a non-`richText` field already owns its name (see below).
  """
  #
  # ONE BINDING PER KEY (task-9f230ad6d5b50fb0). A schema with a field named
  # like the region (`body`) would otherwise bind `content.body` twice: a
  # field row and the region below it, two editors writing two shapes. A
  # `richText` body is edited by the region (the block editor; the stored
  # value takes the `{html, blocks}` shape Classic already recognises), so its
  # field entry is dropped. Any other `body` field keeps its entry and the
  # region is dropped, so the stored value keeps the type the field declares.
  @spec default_layout(t() | Parsed.t() | map()) :: [map()]
  def default_layout(schema) do
    names = field_names(schema)

    region_field_type =
      if @default_region_name in names, do: field_type(schema, @default_region_name)

    field_entries =
      names
      |> Enum.reject(&(&1 == @default_region_name and region_field_type == "richText"))
      |> Enum.map(fn name ->
        %{"kind" => "field", "name" => name, "max" => 1, "enforce" => false}
      end)

    region =
      if region_field_type in [nil, "richText"],
        do: [%{"kind" => "region", "name" => @default_region_name}],
        else: []

    field_entries ++ region
  end

  # The declared type of the top-level field `name`, as a string, or nil.
  defp field_type(%__MODULE__{fields: fields}, name) when is_list(fields) do
    Enum.find_value(fields, fn f ->
      if (f["name"] || f[:name]) == name, do: to_string(f["type"] || f[:type] || "")
    end)
  end

  defp field_type(%Parsed{fields: fields}, name) when is_list(fields) do
    Enum.find_value(fields, fn f -> if f.name == name, do: to_string(f.type || "") end)
  end

  defp field_type(schema, name) when is_map(schema) do
    case parse(schema) do
      {:ok, parsed} -> field_type(parsed, name)
      {:error, _} -> nil
    end
  end

  @doc """
  Synthesize a default `prefill` scaffold from a schema's `initial_values`.

  Returns the `initial_values` map verbatim when present, else `%{}`. Dynamic
  tokens (`$today`, `$today.year`) are preserved unresolved — resolution
  happens at document-create time, not here.
  """
  @spec default_prefill(t() | Parsed.t() | map()) :: map()
  def default_prefill(%__MODULE__{initial_values: iv}) when is_map(iv), do: iv
  def default_prefill(%Parsed{raw: raw}) when is_map(raw), do: prefill_from_raw(raw)
  def default_prefill(schema) when is_map(schema), do: prefill_from_raw(schema)
  def default_prefill(_), do: %{}

  @doc """
  Resolve the full Expectation for a schema: returns `{layout, prefill}`.

  Explicit stored `layout`/`prefill` win when non-empty; otherwise the
  field-order default is derived. This is the SOFT, never-blocking read used
  by the schema read API (`Content.resolve_expectation/1`).
  """
  @spec resolve_expectation(t() | Parsed.t() | map()) :: %{
          layout: [map()],
          prefill: map()
        }
  def resolve_expectation(%__MODULE__{} = schema) do
    layout =
      case schema.layout do
        list when is_list(list) and list != [] -> list
        _ -> default_layout(schema)
      end

    prefill =
      case schema.prefill do
        map when is_map(map) and map_size(map) > 0 -> map
        _ -> default_prefill(schema)
      end

    %{layout: layout, prefill: prefill}
  end

  def resolve_expectation(schema) do
    %{layout: default_layout(schema), prefill: default_prefill(schema)}
  end

  # Top-level field names in declared order, from any accepted input shape.
  defp field_names(%__MODULE__{fields: fields}) when is_list(fields) do
    fields
    |> Enum.map(fn f -> f["name"] || f[:name] end)
    |> Enum.filter(&is_binary/1)
  end

  defp field_names(%Parsed{fields: fields}) when is_list(fields) do
    fields
    |> Enum.map(& &1.name)
    |> Enum.filter(&is_binary/1)
  end

  defp field_names(schema) when is_map(schema) do
    case parse(schema) do
      {:ok, parsed} -> field_names(parsed)
      {:error, _} -> []
    end
  end

  defp field_names(_), do: []

  defp prefill_from_raw(raw) do
    case Map.get(raw, "initial_values") || Map.get(raw, :initial_values) do
      map when is_map(map) -> map
      _ -> %{}
    end
  end

  # ─── private ────────────────────────────────────────────────────────────────

  defp fetch_fields(schema_str) do
    case Map.get(schema_str, "fields") do
      list when is_list(list) -> {:ok, list}
      nil -> {:error, :missing_fields}
      _ -> {:error, :fields_must_be_list}
    end
  end

  # `nested?` is true for every field inside a composite, an image/file's
  # subfields or an array item: only those have a parent a `visibleWhen` with
  # `"scope": "parent"` can read (task-9905a69475b1ff3b). A `kind: "object"`
  # schema's top-level fields are nested too: they sit inside the object
  # wherever the type is used (task-a20f897d2dbaf824).
  defp parse_fields(fields, plugin, nested?) when is_list(fields) do
    fields
    |> Enum.reduce_while({:ok, []}, fn raw_field, {:ok, acc} ->
      case parse_field(raw_field, plugin, nested?) do
        {:ok, f} -> {:cont, {:ok, [f | acc]}}
        {:error, _} = err -> {:halt, err}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      err -> err
    end
  end

  defp parse_fields(_, _, _), do: {:error, :fields_must_be_list}

  defp parse_field(raw, plugin, nested?) when is_map(raw) do
    f = stringify(raw)
    name = Map.get(f, "name")
    type = Map.get(f, "type")

    with :ok <- validate_field_name(name, plugin),
         :ok <- validate_visible_when_scope(Map.get(f, "visibleWhen"), name, nested?),
         {:ok, surface} <- parse_field_surface(Map.get(f, "surface")),
         {:ok, %Field{} = base} <- parse_field_type(type, f, plugin) do
      {:ok,
       %{
         base
         | name: name,
           type: type,
           title: Map.get(f, "title"),
           options: Map.get(f, "options"),
           onix: Map.get(f, "onix"),
           validations: Map.get(f, "validations", []),
           encrypted: Map.get(f, "encrypted", false),
           private: Map.get(f, "private", false),
           visibility: Map.get(f, "visibility"),
           readable_by: Map.get(f, "readable_by", []),
           surface: surface,
           raw: f
       }}
    end
  end

  defp parse_field(_, _, _), do: {:error, :field_must_be_a_map}

  # `visibleWhen.scope` (task-9905a69475b1ff3b): "document" (the default — the
  # path walks from the document root) or "parent" (the enclosing object or
  # array item). A document schema's top-level field has no parent, so "parent"
  # there is an error rather than a silent fallback. `all` / `any` groups are
  # checked leaf by leaf.
  @visible_when_scopes ~w(document parent)
  defp validate_visible_when_scope(%{} = pred, name, nested?) do
    case group_of(pred) do
      preds when is_list(preds) ->
        Enum.find_value(preds, :ok, fn p ->
          case validate_visible_when_scope(p, name, nested?) do
            :ok -> nil
            err -> err
          end
        end)

      nil ->
        validate_leaf_scope(pred, name, nested?)
    end
  end

  defp validate_visible_when_scope(_, _, _), do: :ok

  defp validate_leaf_scope(pred, name, nested?) do
    case Map.get(pred, "scope", Map.get(pred, :scope)) do
      nil -> :ok
      "parent" when not nested? -> {:error, {:visible_when_parent_at_top_level, name}}
      scope when scope in @visible_when_scopes -> :ok
      scope -> {:error, {:visible_when_scope_invalid, name, scope}}
    end
  end

  # sidebar-test classification (pd-doctrine t7, rule 4). Absent ⇒ nil
  # (unclassified — byte-compatible with every legacy schema). Only the two
  # canonical values pass; anything else is a hard parse error.
  defp parse_field_surface(nil), do: {:ok, nil}
  defp parse_field_surface(v) when v in ~w(body sidebar), do: {:ok, v}
  defp parse_field_surface(_), do: {:error, :field_surface_invalid}

  defp validate_field_name(nil, _), do: {:error, :field_missing_name}

  defp validate_field_name(name, plugin) when is_binary(name) do
    if String.starts_with?(name, @plugin_reserved_prefix) do
      cond do
        is_binary(plugin) and
            String.starts_with?(name, "#{@plugin_reserved_prefix}#{plugin}:") ->
          :ok

        true ->
          {:error, {:reserved_namespace, name}}
      end
    else
      :ok
    end
  end

  defp validate_field_name(_, _), do: {:error, :field_name_must_be_string}

  # composite — recursive object with named subfields
  defp parse_field_type("composite", f, plugin) do
    case parse_fields(Map.get(f, "fields", []), plugin, true) do
      {:ok, kids} -> {:ok, %Field{fields: kids}}
      err -> err
    end
  end

  # arrayOf — `ordered: true|false` flag, plus EITHER a single `of` shape
  # descriptor (legacy) OR a list of several NAMED member types
  # (task-b3ebbd3ab1575e2a: `of: [{"name": "externalLink", ...}, {"name":
  # "docLink", ...}]`, Sanity's object-array shape). The two are mutually
  # exclusive by the cond's own ordering: a list routes to
  # `parse_array_of_types/4` before the single-map branch is ever reached.
  defp parse_field_type("arrayOf", f, plugin) do
    of = Map.get(f, "of")
    ordered = Map.get(f, "ordered", false)
    name = Map.get(f, "name", "array")

    cond do
      not is_boolean(ordered) ->
        {:error, {:array_ordered_must_be_boolean, name}}

      is_list(of) ->
        parse_array_of_types(of, ordered, name, plugin)

      is_nil(of) or not is_map(of) ->
        {:error, {:array_missing_of, name}}

      true ->
        item_raw = Map.put(stringify(of), "name", name <> "[item]")

        case parse_field(item_raw, plugin, true) do
          {:ok, child} -> {:ok, %Field{ordered: ordered, of: child}}
          err -> err
        end
    end
  end

  # codelist — registry-backed enum with pinned issue version
  defp parse_field_type("codelist", f, _plugin) do
    codelist_id = Map.get(f, "codelistId")
    version = Map.get(f, "version")

    cond do
      not is_binary(codelist_id) ->
        {:error, {:codelist_missing_id, Map.get(f, "name")}}

      not (is_nil(version) or is_integer(version)) ->
        {:error, {:codelist_version_must_be_integer, codelist_id}}

      true ->
        {:ok, %Field{codelist_id: codelist_id, version: version}}
    end
  end

  # localizedText — multi-language string with fallback chain
  defp parse_field_type("localizedText", f, _plugin) do
    languages = Map.get(f, "languages", [])
    format_str = Map.get(f, "format", "plain")
    fallback = Map.get(f, "fallbackChain", [])

    cond do
      not (is_list(languages) and Enum.all?(languages, &is_binary/1)) ->
        {:error, {:localized_invalid_languages, Map.get(f, "name")}}

      format_str not in @valid_localized_formats ->
        {:error, {:localized_invalid_format, format_str}}

      not (is_list(fallback) and Enum.all?(fallback, &is_binary/1)) ->
        {:error, {:localized_invalid_fallback, Map.get(f, "name")}}

      true ->
        {:ok,
         %Field{
           languages: languages,
           format: localized_format_atom(format_str),
           fallback_chain: fallback
         }}
    end
  end

  # image — a leaf, unless it declares `fields` (task-f0f51946d2de672d).
  # Sanity puts an image's own fields (`alt`, a caption) on the image object
  # beside `asset`/`hotspot`/`crop`; declared here, they are validated like a
  # composite's subfields. `options` (e.g. `hotspot: true`) stays in `raw`.
  defp parse_field_type("image", f, plugin) do
    case Map.get(f, "fields") do
      nil ->
        {:ok, %Field{}}

      kids when is_list(kids) ->
        case parse_fields(kids, plugin, true) do
          {:ok, parsed} -> {:ok, %Field{fields: parsed}}
          err -> err
        end

      _ ->
        {:error, {:image_fields_must_be_list, Map.get(f, "name")}}
    end
  end

  # file (task-681df8da723386b8) — a leaf, unless it declares `fields`, exactly
  # the same shape as `image` above: Sanity's `file` type is an asset
  # reference that may carry its own siblings (a caption, an alt-text-like
  # label) beside `asset`. No `image`-only concept (hotspot/crop) applies, so
  # this clause is the SAME subfields branch without the options.hotspot leg.
  defp parse_field_type("file", f, plugin) do
    case Map.get(f, "fields") do
      nil ->
        {:ok, %Field{}}

      kids when is_list(kids) ->
        case parse_fields(kids, plugin, true) do
          {:ok, parsed} -> {:ok, %Field{fields: parsed}}
          err -> err
        end

      _ ->
        {:error, {:file_fields_must_be_list, Map.get(f, "name")}}
    end
  end

  # any other binary type-tag (string, slug, text, richText, image, select,
  # boolean, datetime, color, reference, array, …) is treated as a v1
  # leaf — parsed permissively, preserved verbatim in `raw`.
  defp parse_field_type(t, _f, _plugin) when is_binary(t) do
    {:ok, %Field{}}
  end

  defp parse_field_type(_, _, _), do: {:error, :field_type_must_be_string}

  # The several-named-member-types `of: [...]` branch of
  # parse_field_type("arrayOf", ...) above — kept out of that clause group so
  # the `parse_field_type/3` clauses themselves stay contiguous.
  #
  # `of: []` is the SAME shape-less declaration `of: null`/`of: {}` already
  # refuses — an array with no member type is not a valid descriptor either
  # way, and treating an empty list as "no types" rather than silently
  # parsing to an empty map keeps the error message's reason consistent.
  defp parse_array_of_types([], _ordered, name, _plugin), do: {:error, {:array_missing_of, name}}

  defp parse_array_of_types(list, ordered, name, plugin) do
    with {:ok, pairs} <- parse_array_of_type_members(list, name, plugin),
         :ok <- ensure_unique_member_names(pairs, name) do
      {:ok, %Field{ordered: ordered, of_types: Map.new(pairs)}}
    end
  end

  defp parse_array_of_type_members(list, array_name, plugin) do
    Enum.reduce_while(list, {:ok, []}, fn entry, {:ok, acc} ->
      case parse_array_of_type_member(entry, array_name, plugin) do
        {:ok, pair} -> {:cont, {:ok, [pair | acc]}}
        {:error, _} = err -> {:halt, err}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      err -> err
    end
  end

  defp parse_array_of_type_member(entry, array_name, plugin) when is_map(entry) do
    case Map.get(entry, "name") || Map.get(entry, :name) do
      member_name when is_binary(member_name) and member_name != "" ->
        item_raw = Map.put(stringify(entry), "name", array_name <> "[" <> member_name <> "]")

        case parse_field(item_raw, plugin, true) do
          {:ok, child} -> {:ok, {member_name, child}}
          err -> err
        end

      _ ->
        {:error, {:array_of_type_missing_name, array_name}}
    end
  end

  defp parse_array_of_type_member(_entry, array_name, _plugin),
    do: {:error, {:array_of_type_missing_name, array_name}}

  defp ensure_unique_member_names(pairs, array_name) do
    names = Enum.map(pairs, &elem(&1, 0))

    if length(Enum.uniq(names)) == length(names) do
      :ok
    else
      {:error, {:array_of_type_names_not_unique, array_name}}
    end
  end

  defp parse_validations(v) when is_list(v), do: {:ok, v}
  defp parse_validations(_), do: {:error, :validations_must_be_list}

  defp v2_shape?(%Field{type: t}) when t in @v2_field_types, do: true
  # An image with declared subfields (or Sanity's `options.hotspot`) has a
  # structure the v2 walker checks; a bare image stays a v1 leaf.
  defp v2_shape?(%Field{type: "image", fields: [_ | _]}), do: true
  # file (task-681df8da723386b8) — same rule as image above, minus the
  # options.hotspot leg (no such concept for a non-image asset).
  defp v2_shape?(%Field{type: "file", fields: [_ | _]}), do: true
  # A richText vocabulary declaring custom object blocks (`blocks.of` entries
  # shaped `{name, fields}`) has block fields the v2 walker checks.
  # Inline object types (`blocks.inline`, task-85fee859cf3bfef6) likewise: the
  # v2 walker checks their fields and refuses undeclared inline types.
  defp v2_shape?(%Field{type: "richText", raw: %{"blocks" => %{} = blocks} = raw}) do
    (is_list(blocks["of"]) and Enum.any?(blocks["of"], &is_map/1)) or
      Barkpark.PortableDoc.FieldVocabulary.declares_inline?(raw)
  end

  defp v2_shape?(%Field{type: "image", raw: %{"options" => %{"hotspot" => true}}}), do: true

  # A number field with a numeric rule (`min`, `max`, `positive`, …): only the
  # v2 walker range-checks a number, so on a flat schema the rule was stored
  # and never run (task-3e869c5cf35966c0).
  defp v2_shape?(%Field{type: t, raw: raw}) when t in @number_types and is_map(raw),
    do: raw |> Map.get("validation", Map.get(raw, :validation)) |> numeric_rule?()

  defp v2_shape?(_), do: false

  defp numeric_rule?(rules) when is_list(rules), do: Enum.any?(rules, &numeric_rule?/1)

  defp numeric_rule?(%{} = rules) do
    Enum.any?(rules, fn {key, value} ->
      case {to_string(key), value} do
        {k, n} when k in ~w(min max greaterThan lessThan) and is_number(n) -> true
        {k, true} when k in ~w(positive negative) -> true
        {"precision", n} when is_integer(n) -> true
        _ -> false
      end
    end)
  end

  defp numeric_rule?(_), do: false

  defp localized_format_atom("plain"), do: :plain
  defp localized_format_atom("rich"), do: :rich

  defp stringify(map) when is_map(map) do
    Map.new(map, fn
      {k, v} when is_atom(k) -> {Atom.to_string(k), v}
      {k, v} -> {k, v}
    end)
  end

  # `readerWrites` (the spelling the ruling and the GET echo use) is accepted
  # as an alias of the stored `reader_writes`.
  defp alias_reader_writes(%{"readerWrites" => rw} = attrs)
       when not is_map_key(attrs, "reader_writes"),
       do: Map.put(attrs, "reader_writes", rw)

  defp alias_reader_writes(attrs), do: attrs

  # `{"type": "portableText"}` and Sanity's array of blocks are stored as
  # `richText` with a declared `format` (owner decision D1,
  # `Barkpark.Content.RichTextFormat`). Normalised before the cast, so the
  # named-type check and every reader only ever see `richText`.
  defp normalise_rich_text_aliases(%{"fields" => fields} = attrs) when is_list(fields),
    do: Map.put(attrs, "fields", Barkpark.Content.RichTextFormat.normalise_fields(fields))

  defp normalise_rich_text_aliases(%{fields: fields} = attrs) when is_list(fields),
    do: Map.put(attrs, :fields, Barkpark.Content.RichTextFormat.normalise_fields(fields))

  defp normalise_rich_text_aliases(attrs), do: attrs

  # An unknown richText `format`, and `format: portableText` on a
  # block-editor field, are refused. Only a CHANGED `fields` list is checked,
  # like `validate_no_bare_required/1`.
  defp validate_rich_text_formats(changeset) do
    case get_change(changeset, :fields) do
      fields when is_list(fields) ->
        case Barkpark.Content.RichTextFormat.format_problems(fields) do
          [] ->
            changeset

          problems ->
            add_error(
              changeset,
              :fields,
              Enum.map_join(problems, "; ", fn {path, msg} -> ~s("#{path}": #{msg}) end)
            )
        end

      _ ->
        changeset
    end
  end

  # `reader_writes` is an authorization grant, so its shape is strict: only the
  # two known keys, a boolean `create`, and a list of field names.
  defp validate_reader_writes(changeset) do
    case get_change(changeset, :reader_writes) do
      nil ->
        changeset

      rw when is_map(rw) ->
        keys = rw |> Map.keys() |> Enum.map(&to_string/1)
        create = Map.get(rw, "create", Map.get(rw, :create, false))
        fields = Map.get(rw, "patchFields", Map.get(rw, :patchFields, []))

        cond do
          keys -- ["create", "patchFields"] != [] ->
            add_error(changeset, :reader_writes, "only `create` and `patchFields` are allowed")

          not is_boolean(create) ->
            add_error(changeset, :reader_writes, "`create` must be true or false")

          not (is_list(fields) and Enum.all?(fields, &(is_binary(&1) and &1 != ""))) ->
            add_error(changeset, :reader_writes, "`patchFields` must be a list of field names")

          true ->
            put_change(changeset, :reader_writes, %{"create" => create, "patchFields" => fields})
        end

      _ ->
        add_error(changeset, :reader_writes, "must be an object")
    end
  end
end
