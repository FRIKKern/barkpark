defmodule Barkpark.Search.DocumentsRetriever.ReferenceTitles do
  @moduledoc """
  A typed search also finds a document through the titles of the documents it
  refers to (FRIKKern/barkpark#26374, the TanStack journey ref-order.spec.ts):
  `lovelace` lists the posts whose `author` is "Ada Lovelace".

  `arm/5` returns one more match arm for the retriever, or `nil`:

    1. the referenced documents: rows of the caller's own scoped search base
       BEFORE the type filter (workspace, project, dataset, owner, grants,
       anonymous type gate, pending-refresh gate, perspective all applied) whose
       search title holds every query word (`:all`) or one (`:any`) at a word
       start. A caller who does not read the full index (not an admin) matches
       only titles of documents with no restricted field, as the retriever's own
       slot arms do, so no hidden title is ever an oracle;
    2. the referring documents: rows of the searched type(s) whose reference
       field — a `reference`, or an array of references, bare id or `{_ref}` —
       holds one of those ids. Only fields the caller may read
       (`Envelope.field_readable?/3`) take part; a nil caller reads none.

  Without a `type`/`types` there are no reference fields to read and no arm.
  """

  import Ecto.Query

  alias Barkpark.Content.{DraftId, Envelope, Schema, WriteScope}
  alias Barkpark.Search.Fold

  # Referenced documents read per search: enough for a picker's page.
  @max_targets 200

  @spec arm(Ecto.Queryable.t(), [map()], :all | :any, String.t(), keyword()) ::
          Ecto.Query.dynamic_expr() | nil
  def arm(_scoped, [], _match, _dataset, _opts), do: nil

  def arm(scoped, groups, match, dataset, opts) do
    ctx = Keyword.get(opts, :caller_context)

    # A nil caller reads no declared field (`Envelope.field_readable?/3`), so
    # an anonymous search pays no schema read for an arm it cannot have.
    with true <- not is_nil(ctx),
         [_ | _] = fields <- ref_fields(searched_types(opts), dataset, ctx, opts),
         title when not is_nil(title) <- title_match(groups, match),
         [_ | _] = ids <- target_ids(scoped, title, ctx) do
      fields
      |> Enum.map(fn {type, field} ->
        dynamic(
          [d],
          d.type == ^type and
            fragment(
              "EXISTS (SELECT 1 FROM jsonb_array_elements(CASE jsonb_typeof(?->?) WHEN 'array' THEN ?->? ELSE jsonb_build_array(?->?) END) AS e(j) WHERE (CASE jsonb_typeof(e.j) WHEN 'string' THEN e.j #>> '{}' WHEN 'object' THEN e.j ->> '_ref' END) = ANY(?))",
              d.content,
              ^field,
              d.content,
              ^field,
              d.content,
              ^field,
              type(^ids, {:array, :string})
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

  defp ref_fields(types, dataset, ctx, opts) do
    scope_opts = Keyword.take(opts, [:workspace_id, :project_id])

    # One schema read per type and request: the recovery passes ask again.
    schemas =
      WriteScope.request_memo(opts, {:search_reference_fields, dataset, scope_opts, types}, fn ->
        for type <- Enum.uniq(types),
            {:ok, schema} <- [Schema.get_schema_for_redaction(type, dataset, scope_opts)],
            do: {type, schema}
      end)

    for {type, schema} <- schemas,
        %{"name" => name} = field when is_binary(name) <- List.wrap(schema.fields),
        reference_field?(field),
        Envelope.field_readable?(schema, name, ctx),
        do: {type, name}
  end

  defp reference_field?(%{"type" => "reference"}), do: true

  defp reference_field?(%{"type" => kind, "of" => of}) when kind in ["array", "arrayOf"],
    do: of |> List.wrap() |> Enum.any?(&match?(%{"type" => "reference"}, &1))

  defp reference_field?(_), do: false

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

  defp target_ids(scoped, title, ctx) do
    scoped
    |> exclude(:order_by)
    |> exclude(:select)
    |> where(^title)
    |> where(^public_only(ctx))
    |> limit(@max_targets)
    |> select([t], t.doc_id)
    |> Barkpark.Repo.all()
    |> Enum.flat_map(&[&1, DraftId.published_id(&1)])
    |> Enum.uniq()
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
