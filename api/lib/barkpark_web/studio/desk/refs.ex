defmodule BarkparkWeb.Studio.Desk.Refs do
  @moduledoc """
  The documents a desk-slice document points at, so its pane can offer each
  reference as a link that opens the target in the next pane (the TanStack
  Studio's endless pane chain).

  A reference is stored as `%{"_ref" => id}` or, on older rows, a bare id
  string. A reference field is `type: "reference"`; an array of them is
  `type: "arrayOf"` (or `"array"`) whose `of` is, or holds, a reference.
  All targets of one document are read in one query, whatever their types.

  A target is named as the desk's rows name it: a type with no `title` field
  by its `list_preview.title` field (an author's `name`), which a rename
  moves, while the stored `title` column keeps the first name the document
  had (refs.spec:179). Each target type's schema is read once per call.
  """

  alias Barkpark.Content
  alias Barkpark.Content.TitleDerivation
  alias BarkparkWeb.Studio.StudioLive.ViewerClamp

  @type target :: %{
          required(:id) => String.t(),
          required(:type) => String.t() | nil,
          required(:title) => String.t(),
          optional(:type_title) => String.t(),
          optional(:icon) => String.t(),
          optional(:hidden) => boolean()
        }

  @doc "The reference fields of `schema`, as `{name, :one | :many}`."
  @spec fields(map()) :: [{String.t(), :one | :many}]
  def fields(schema) do
    for %{"name" => name} = field <- Map.get(schema, :fields) || [],
        kind = kind(field),
        do: {name, kind}
  end

  defp kind(%{"type" => "reference"}), do: :one

  defp kind(%{"type" => type, "of" => of}) when type in ["arrayOf", "array"] do
    if Enum.any?(List.wrap(of), &match?(%{"type" => "reference"}, &1)), do: :many
  end

  defp kind(_field), do: nil

  @doc """
  The document types the reference fields of `schema` can point at (their
  `to`), or `:any` when one of them names none. A document of another type
  is never among its references, so a save of one changes nothing it shows.
  """
  @spec target_types(map()) :: MapSet.t(String.t()) | :any
  def target_types(schema) do
    refs =
      for %{"type" => type} = field <- Map.get(schema, :fields) || [],
          ref <- if(type == "reference", do: [field], else: of_refs(field)),
          do: ref["to"] |> List.wrap() |> Enum.map(&to_name/1)

    if Enum.any?(refs, &(&1 == [] or nil in &1)),
      do: :any,
      else: refs |> List.flatten() |> MapSet.new()
  end

  @doc """
  The document types a list row's preview of `schema` reads through a
  reference (`list_preview.subtitle: "author.name"`, or an `each` over a
  reference array), or `:any` when such a reference names none. A list of
  `schema`'s documents shows those documents' values, so a change of one of
  them changes its rows.
  """
  @spec preview_target_types(map()) :: MapSet.t(String.t()) | :any
  def preview_target_types(schema) do
    heads = preview_heads(Map.get(schema, :list_preview) || Map.get(schema, "list_preview"))

    fields =
      for %{"name" => name} = field <- Map.get(schema, :fields) || [],
          MapSet.member?(heads, name),
          do: field

    target_types(%{fields: fields})
  end

  # The first segment of every path the preview walks further (`author` of
  # `author.name` or `{author.name}`), and every `each` path.
  defp preview_heads(preview) when is_map(preview) or is_list(preview) do
    each = for {"each", path} <- flat(preview), is_binary(path), do: path

    dotted =
      for {_key, text} <- flat(preview),
          is_binary(text),
          [_, head] <- Regex.scan(~r/(?<![\w.])([A-Za-z_]\w*)(?:\.\d+)*\.[A-Za-z_]/, text),
          do: head

    MapSet.new(each ++ dotted)
  end

  defp preview_heads(_preview), do: MapSet.new()

  # Every key and string value of a nested spec, as `{key, value}`.
  defp flat(map) when is_map(map),
    do: Enum.flat_map(map, fn {k, v} -> if is_binary(v), do: [{k, v}], else: flat(v) end)

  defp flat(list) when is_list(list),
    do: Enum.flat_map(list, fn v -> if is_binary(v), do: [{nil, v}], else: flat(v) end)

  defp flat(_value), do: []

  defp of_refs(%{"type" => type, "of" => of}) when type in ["arrayOf", "array"],
    do: for(%{"type" => "reference"} = ref <- List.wrap(of), do: ref)

  defp of_refs(_field), do: []

  defp to_name(name) when is_binary(name) and name != "", do: name
  defp to_name(%{"type" => name}) when is_binary(name) and name != "", do: name
  defp to_name(_to), do: nil

  @doc """
  The targets of every reference field of `doc`, by field name, in stored
  order. A target that cannot be read (deleted, outside the caller's scope,
  or of a type with no schema here or one the viewer may not see) keeps its
  id and has no type, and its stored title is never read.

  `scope` may carry `viewer:` (`ViewerClamp.viewer/1`): each target is then
  clamped for that viewer before its title is derived, so a private title or
  preview-title source does not appear on a reference card.
  """
  @spec resolve(map(), map(), String.t(), keyword()) :: %{optional(String.t()) => [target()]}
  def resolve(doc, schema, dataset, scope) do
    {viewer, scope} = Keyword.pop(scope, :viewer)
    ids_by_field = ids(doc, schema)

    found = lookup(ids_by_field |> Map.values() |> List.flatten() |> Enum.uniq(), dataset, scope)
    schemas = schemas(found, dataset, scope)

    Map.new(ids_by_field, fn {name, ids} ->
      {name, Enum.map(ids, &target(&1, found[&1], schemas, viewer))}
    end)
  end

  # The schema of each type among the targets: one read per type.
  defp schemas(found, dataset, scope) do
    for %{type: type} when is_binary(type) <- Map.values(found), uniq: true, into: %{} do
      case Content.resolve_schema(type, dataset, scope) do
        {:ok, schema} -> {type, schema}
        _ -> {type, nil}
      end
    end
  end

  @doc """
  The ids every reference field of `doc` holds, by field name, in stored
  order. Read from the document alone: no query.
  """
  @spec ids(map(), map()) :: %{optional(String.t()) => [String.t()]}
  def ids(doc, schema) do
    content = Map.get(doc, :content) || %{}

    for {name, kind} <- fields(schema), into: %{} do
      values = if kind == :one, do: [content[name]], else: List.wrap(content[name])
      {name, values |> Enum.map(&ref_id/1) |> Enum.reject(&is_nil/1)}
    end
  end

  @doc """
  The title of each of the documents `ids` (published ids), as `resolve/4`
  names a target: an id that cannot be read is its own title. One query.
  `scope` may carry `viewer:`, as `resolve/4` does.
  """
  @spec titles([String.t()], String.t(), keyword()) :: %{optional(String.t()) => String.t()}
  def titles(ids, dataset, scope),
    do: ids |> targets(dataset, scope) |> Map.new(fn {id, target} -> {id, target.title} end)

  @doc """
  Each of the documents `ids` (published ids) as `resolve/4` names a
  target, by id: its type (nil when it cannot be read: deleted, never
  there, outside `scope`, of a type with no schema here or one the viewer
  may not see; its title is then its id), its title, the type's name and
  icon. One
  query. `scope` may carry `viewer:`, as `resolve/4` does; a target whose
  title the viewer may not read is named by its id and says so
  (`hidden: true`), so a caller can tell it from a target that has no title.
  """
  @spec targets([String.t()], String.t(), keyword()) :: %{optional(String.t()) => target()}
  def targets(ids, dataset, scope) do
    {viewer, scope} = Keyword.pop(scope, :viewer)
    found = lookup(ids, dataset, scope)
    schemas = schemas(found, dataset, scope)
    Map.new(ids, fn id -> {id, target(id, found[id], schemas, viewer)} end)
  end

  @doc "The type of the document `id`, whatever it is, or nil when it cannot be read."
  @spec type_of(String.t(), String.t(), keyword()) :: String.t() | nil
  def type_of(id, dataset, scope) do
    id = Content.published_id(id)
    {viewer, scope} = Keyword.pop(scope, :viewer)

    with %{type: type} <- lookup([id], dataset, scope)[id],
         {:ok, schema} <- Content.resolve_schema(type, dataset, scope),
         true <- readable_type?(schema, viewer) do
      type
    else
      _ -> nil
    end
  end

  # Published id => the draft when there is one, else the published row.
  defp lookup([], _dataset, _scope), do: %{}

  defp lookup(ids, dataset, scope) do
    rows = Content.get_documents_by_ids(ids ++ Enum.map(ids, &("drafts." <> &1)), dataset, scope)

    Map.new(ids, fn id -> {id, rows["drafts." <> id] || rows[id]} end)
  end

  # A target that cannot be read is named by its id and has no type: the
  # row and the strip say "Document unavailable" and are not links.
  defp target(id, nil, _schemas, _viewer), do: unavailable(id)

  # FAIL CLOSED (#26340 review). A document whose type has no schema here
  # (force-deleted, its documents left behind) has no privacy rules to clamp
  # it by, and no pane can open it: it is unavailable, and its stored title
  # column is never read. So is one of a type the viewer's tier may not see.
  defp target(id, raw, schemas, viewer) do
    case schemas[raw.type] do
      %{} = schema ->
        if readable_type?(schema, viewer),
          do: named(id, raw, schema, viewer),
          else: unavailable(id)

      _ ->
        unavailable(id)
    end
  end

  defp unavailable(id), do: %{id: id, type: nil, title: id}

  defp readable_type?(_schema, nil), do: true
  defp readable_type?(schema, viewer), do: Content.Schema.visible_schemas([schema], viewer) != []

  defp named(id, raw, schema, viewer) do
    doc = ViewerClamp.for_viewer(raw, schema, viewer)
    title = own_title(doc, schema)

    # The type's name and icon, for a reference drawn as TanStack's card: the
    # document icon for a type that has none, as a desk row. `hidden`: the
    # viewer's clamp took the title the document has (never the title itself).
    %{
      id: id,
      type: doc.type,
      title: title || id,
      type_title: type_title(schema, doc.type),
      icon: BarkparkWeb.Icons.row_icon(Map.get(schema, :icon)),
      hidden: is_nil(title) and viewer != nil and own_title(raw, schema) != nil
    }
  end

  defp own_title(doc, schema) do
    TitleDerivation.preview_title(doc, schema) ||
      if(is_binary(doc.title) and String.trim(doc.title) != "", do: doc.title)
  end

  defp type_title(%{title: title}, _type) when is_binary(title) and title != "", do: title
  defp type_title(_schema, type), do: type

  defp ref_id(%{"_ref" => id}) when is_binary(id) and id != "", do: Content.published_id(id)
  defp ref_id(id) when is_binary(id) and id != "", do: Content.published_id(id)
  defp ref_id(_value), do: nil
end
