defmodule Barkpark.Search.DocumentsRetriever.ReferenceTitles do
  @moduledoc """
  A typed search also finds a document through the titles of the documents it
  refers to (FRIKKern/barkpark#26374, the TanStack journey ref-order.spec.ts):
  `lovelace` lists the posts whose `author` is "Ada Lovelace".

  `arm/5` returns one more match arm for the retriever, or `nil`:

    1. the referenced documents: rows of the caller's own scoped search base
       BEFORE the type filter (workspace, project, dataset, owner, grants,
       anonymous type gate, pending-refresh gate, perspective all applied), of
       a type the reference field declares (`refType`, `to`, `refTypes`),
       whose search title holds every query word (`:all`) or one (`:any`) at a
       word start. A caller who does not read the full index (not an admin)
       matches only target types whose title fields it may read in stored
       content (`Envelope.content_field_readable?/3`), and only documents with
       no restricted field, as the retriever's own slot arms do, so no hidden
       title is ever an oracle;
    2. the referring documents: rows of the searched type(s) whose reference
       field — a `reference`, or an array of references, bare id or `{_ref}` —
       holds one of those ids. Only fields the caller may read in stored
       content take part; a nil caller reads none, and a field that declares no
       target type takes no part.

  The referenced documents are a SQL subquery of the same statement: no extra
  round trip and no cap, so every match counts and pages.
  """

  import Ecto.Query

  alias Barkpark.Content.{CallerContext, DraftId, Envelope, Schema, WriteScope}
  alias Barkpark.Search.Fold

  # The fields a document's search title may be read from (`bp_search_slots`).
  @label_fallbacks ~w(name displayName label heading headline)

  @spec arm(Ecto.Queryable.t(), [map()], :all | :any, String.t(), keyword()) ::
          Ecto.Query.dynamic_expr() | nil
  def arm(_scoped, [], _match, _dataset, _opts), do: nil

  def arm(scoped, groups, match, dataset, opts) do
    ctx = Keyword.get(opts, :caller_context)

    # A nil caller reads no declared field, so an anonymous search pays no
    # schema read for an arm it cannot have.
    with true <- not is_nil(ctx),
         [_ | _] = fields <- ref_fields(searched_types(opts), dataset, ctx, opts),
         title when not is_nil(title) <- title_match(groups, match) do
      fields
      |> Enum.map(fn {type, field, targets} ->
        ids = target_ids(scoped, title, targets, ctx)

        dynamic(
          [d],
          d.type == ^type and
            fragment(
              "EXISTS (SELECT 1 FROM jsonb_array_elements(CASE jsonb_typeof(?->?) WHEN 'array' THEN ?->? ELSE jsonb_build_array(?->?) END) AS e(j) WHERE (CASE jsonb_typeof(e.j) WHEN 'string' THEN e.j #>> '{}' WHEN 'object' THEN e.j ->> '_ref' END) IN ?)",
              d.content,
              ^field,
              d.content,
              ^field,
              d.content,
              ^field,
              subquery(ids)
            )
        )
      end)
      |> Enum.reduce(&dynamic([d], ^&2 or ^&1))
    else
      _ -> nil
    end
  end

  defp searched_types(opts) do
    case {Keyword.get(opts, :type), Keyword.get(opts, :types)} do
      {type, _} when is_binary(type) and type != "" -> [type]
      {_, types} when is_list(types) -> Enum.filter(types, &(is_binary(&1) and &1 != ""))
      _ -> []
    end
  end

  # `{type, field, target_types}` for each reference field the caller may read,
  # narrowed to the target types whose title the caller may read.
  defp ref_fields(types, dataset, ctx, opts) do
    scope_opts = Keyword.take(opts, [:workspace_id, :project_id])

    # One schema read per type and request: the recovery passes ask again.
    schemas =
      WriteScope.request_memo(opts, {:search_reference_fields, dataset, scope_opts, types}, fn ->
        searched = read_schemas(Enum.uniq(types), dataset, scope_opts)

        targets =
          for {_type, schema} <- searched,
              %{"name" => name} = field when is_binary(name) <- List.wrap(schema.fields),
              target <- ref_types(field),
              uniq: true,
              do: target

        Map.merge(read_schemas(targets -- Map.keys(searched), dataset, scope_opts), searched)
      end)

    for type <- Enum.uniq(types),
        {:ok, schema} <- [Map.fetch(schemas, type)],
        %{"name" => name} = field when is_binary(name) <- List.wrap(schema.fields),
        [_ | _] = declared <- [ref_types(field)],
        Envelope.content_field_readable?(schema, name, ctx),
        [_ | _] = targets <- [Enum.filter(declared, &title_readable?(schemas[&1], ctx))],
        do: {type, name, targets}
  end

  defp read_schemas(types, dataset, scope_opts) do
    for type <- types,
        {:ok, schema} <- [Schema.get_schema_for_redaction(type, dataset, scope_opts)],
        into: %{},
        do: {type, schema}
  end

  # The target types a reference field declares; none for a non-reference field.
  defp ref_types(%{"type" => "reference"} = field), do: declared_types(field)

  defp ref_types(%{"type" => kind, "of" => of}) when kind in ["array", "arrayOf"] do
    of
    |> List.wrap()
    |> Enum.filter(&match?(%{"type" => "reference"}, &1))
    |> Enum.flat_map(&declared_types/1)
    |> Enum.uniq()
  end

  defp ref_types(_field), do: []

  defp declared_types(field) do
    ([field["refType"]] ++ type_names(field["to"]) ++ type_names(field["refTypes"]))
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
    |> Enum.uniq()
  end

  defp type_names(list) when is_list(list),
    do:
      Enum.map(list, fn
        %{"type" => t} -> t
        t -> t
      end)

  defp type_names(t) when is_binary(t), do: [t]
  defp type_names(_), do: []

  # Whether the caller may read every field a target type's search title can
  # come from: `title`, a `search: "title"` field, the list preview's title and
  # the name-like fallbacks. A type with no schema is read only in full.
  defp title_readable?(_schema, %CallerContext{is_admin: true}), do: true
  defp title_readable?(_schema, :internal), do: true
  defp title_readable?(nil, _ctx), do: false

  defp title_readable?(schema, ctx),
    do: Enum.all?(label_fields(schema), &Envelope.content_field_readable?(schema, &1, ctx))

  defp label_fields(schema) do
    searched =
      for %{"name" => name, "search" => "title"} when is_binary(name) <- List.wrap(schema.fields),
          do: name

    preview =
      case schema.list_preview do
        %{"title" => name} when is_binary(name) -> [name]
        %{"title" => %{"field" => name}} when is_binary(name) -> [name]
        _ -> []
      end

    Enum.uniq(["title" | searched ++ preview ++ @label_fallbacks])
  end

  # The folded search title (the same expression as the retriever's
  # `folded_search_label/0`, so its trigram index serves it) holding each
  # group's word at a word start.
  defp title_match(groups, match) do
    groups
    |> Enum.map(fn %{members: members} ->
      members
      |> Enum.map(&Fold.fold/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.map(fn folded ->
        start = escape_like(folded) <> "%"
        inner = "% " <> escape_like(folded) <> "%"

        dynamic(
          [t],
          like(fragment("bp_search_label_fold(?.search_title_fold, ?.title)", t, t), ^start) or
            like(fragment("bp_search_label_fold(?.search_title_fold, ?.title)", t, t), ^inner)
        )
      end)
      |> combine(:any)
    end)
    |> combine(match)
  end

  # The ids of the caller's matching targets, and each draft's published id,
  # as a subquery of the search's own statement.
  defp target_ids(scoped, title, targets, ctx) do
    prefix = DraftId.drafts_prefix()

    scoped
    |> exclude(:order_by)
    |> exclude(:select)
    |> exclude(:preload)
    |> where(^title)
    |> where(^public_only(ctx))
    |> where([t], t.type in ^targets)
    |> select(
      [t],
      fragment(
        "unnest(ARRAY[?, CASE WHEN starts_with(?, ?) THEN substr(?, ?) ELSE ? END])",
        t.doc_id,
        t.doc_id,
        ^prefix,
        t.doc_id,
        ^(String.length(prefix) + 1),
        t.doc_id
      )
    )
  end

  # The search title slot is filled from unredacted content; outside the full
  # index only a document with no restricted field (public vector NULL) shows it.
  defp public_only(%Barkpark.Content.CallerContext{is_admin: true}), do: dynamic(true)
  defp public_only(:internal), do: dynamic(true)
  defp public_only(_ctx), do: dynamic([t], fragment("?.public_search_vector IS NULL", t))

  defp combine([], _), do: nil

  defp combine(clauses, mode) do
    case Enum.reject(clauses, &is_nil/1) do
      [] when mode == :all -> nil
      [] -> nil
      [first | rest] when mode == :all -> Enum.reduce(rest, first, &dynamic(^&2 and ^&1))
      [first | rest] -> Enum.reduce(rest, first, &dynamic(^&2 or ^&1))
    end
  end

  defp escape_like(text), do: String.replace(text, ~r/([\\%_])/, "\\\\\\1")
end
