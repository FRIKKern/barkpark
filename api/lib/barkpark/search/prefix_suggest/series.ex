defmodule Barkpark.Search.PrefixSuggest.Series do
  @moduledoc """
  The documents whose series name has a word starting with every query word,
  one per distinct series, for `Barkpark.Search.PrefixSuggest`
  (task-80c016030f4a4657).

  It reads `bp_suggest_series(content)` through its partial trigram index
  (migration 20261218120000); the expression here must stay identical to the
  index expression. Each query word is a `LIKE '% <word>%'` on it.

  The read is clamped exactly as `Barkpark.Search.DocumentsRetriever` clamps a
  search, through the same functions, in the same order: plugin-managed rows
  out, the dataset and the tenant, the owner, the grant, the public types for
  a caller who does not bypass the visibility gate, and the published
  perspective (no `drafts.` row, whoever asks).

  ## Fields the caller may not read

  A series key the caller may not read never selects, merges or orders a
  document. `hidden_keys/2` names, per schema type, each series key that is
  not readable for the caller (the key, or a name inside it, is `private`,
  `visibility: private` or `owner_only`, or has a `readable_by` the caller
  is not on); `owner_only` counts as unreadable here, since one shared query
  cannot know each row's owner. The index reads every key, so for those types
  the match is checked again on the content without those keys, and the
  series text that merges and orders documents is that same text. The hit
  envelope then drops those fields from the documents as well, so their
  values never suggest.
  """

  import Ecto.Query

  import Barkpark.Content.Scope,
    only: [scope_to_workspace_or_global: 3, scope_to_owner: 2, maybe_scope_to_grants: 2]

  alias Barkpark.Content.{CallerContext, Document, DocumentAccess, Envelope, Schema}
  alias Barkpark.Repo
  alias Barkpark.Search.DocumentsRetriever

  # Same as the search: the LIKE patterns are values, so the plan is made for them.
  @planned_per_call [prepare: :unnamed]

  @heavy_content_keys ~w(body body_html blocks cells)

  # Matching documents read per request at most (see `documents/4`).
  @candidates 300

  # The keys the index reads, in its order, and the names inside an object.
  @series_keys ~w(series Series seriesTitle SeriesTitle seriesName SeriesName)
  @name_keys ~w(name title displayName PersonName TitleText)

  @doc "The content keys a series is read from, in order."
  @spec series_keys() :: [String.t()]
  def series_keys, do: @series_keys

  @doc "The keys inside an object value that hold its text, in order."
  @spec name_keys() :: [String.t()]
  def name_keys, do: @name_keys

  @doc """
  Up to `limit` documents, one per distinct series text, shortest series
  first, from the first #{@candidates} matching documents. `words` are folded
  with `PrefixSuggest.sql_fold/1`.
  """
  @spec documents([String.t()], String.t(), keyword(), pos_integer()) :: [Document.t()]
  def documents([], _dataset, _opts, _limit), do: []

  def documents(words, dataset, opts, limit) do
    caller = Keyword.get(opts, :caller_context)
    schemas = catalog(dataset, caller, opts)
    hidden = hidden_keys(schemas, caller)
    hidden_types = Map.keys(hidden)
    patterns = Enum.map(words, &("% " <> escape_like(&1) <> "%"))

    # The indexed expression narrows; for a type with an unreadable series key
    # the match is checked again without those keys (see the moduledoc).
    matching =
      Enum.reduce(patterns, base(dataset, opts, schemas), fn pattern, q ->
        q = where(q, [d], fragment("bp_suggest_series(?) LIKE ?", d.content, ^pattern))

        if hidden == %{},
          do: q,
          else:
            where(
              q,
              [d],
              d.type not in ^hidden_types or
                fragment(
                  "bp_suggest_series(? - ARRAY(SELECT jsonb_array_elements_text(coalesce(?::jsonb -> ?, '[]'::jsonb)))) LIKE ?",
                  d.content,
                  type(^hidden, :map),
                  d.type,
                  ^pattern
                )
            )
      end)

    # A short prefix matches thousands of documents that share a few series,
    # and each match reads the document's content to recheck. The first
    # @candidates matches the index returns are enough to name the series a
    # reader is typing; a longer prefix narrows the match below the cap.
    candidates =
      from(d in matching,
        where: fragment("bp_suggest_series(?) IS NOT NULL", d.content),
        limit: ^@candidates,
        select: %{id: d.id, updated_at: d.updated_at}
      )
      |> select_merge(^%{series: series_text(hidden), series_key: series_key(hidden)})

    # One row per distinct readable series value tuple, the most recently updated
    # document carrying it — preserves individual value boundaries (e.g.
    # "Nord-Krim" vs ["Nord", "Krim"]) while still collapsing identical series.
    distinct_series =
      from(c in subquery(candidates),
        distinct: [c.series, c.series_key],
        order_by: [desc: c.updated_at, desc: c.id],
        select: %{id: c.id, series: c.series}
      )

    from(d in Document,
      join: s in subquery(distinct_series),
      on: s.id == d.id,
      order_by: [asc: fragment("length(?)", s.series), asc: s.series],
      limit: ^limit,
      select: %{
        d
        | content: type(fragment("(? - ?::text[])", d.content, ^@heavy_content_keys), :map)
      }
    )
    |> Repo.all(@planned_per_call)
  end

  # The series text a document is merged and ordered by: only readable keys.
  defp series_text(hidden) when hidden == %{},
    do: dynamic([d], fragment("bp_suggest_series(?)", d.content))

  defp series_text(hidden),
    do:
      dynamic(
        [d],
        fragment(
          "bp_suggest_series(? - ARRAY(SELECT jsonb_array_elements_text(coalesce(?::jsonb -> ?, '[]'::jsonb))))",
          d.content,
          type(^hidden, :map),
          d.type
        )
      )

  # Distinct key preserving individual value boundaries across readable series keys.
  defp series_key(hidden) when hidden == %{} do
    dynamic(
      [d],
      fragment(
        "jsonb_build_array(? -> 'series', ? -> 'Series', ? -> 'seriesTitle', ? -> 'SeriesTitle', ? -> 'seriesName', ? -> 'SeriesName')",
        d.content,
        d.content,
        d.content,
        d.content,
        d.content,
        d.content
      )
    )
  end

  defp series_key(hidden) do
    dynamic(
      [d],
      fragment(
        """
        (SELECT jsonb_build_array(c -> 'series', c -> 'Series', c -> 'seriesTitle', c -> 'SeriesTitle', c -> 'seriesName', c -> 'SeriesName')
         FROM (SELECT (? - ARRAY(SELECT jsonb_array_elements_text(coalesce(?::jsonb -> ?, '[]'::jsonb)))) AS c) s)
        """,
        d.content,
        type(^hidden, :map),
        d.type
      )
    )
  end

  # One catalog read serves the type gate and `hidden_keys/2`: the read the
  # search's gate makes. A caller who passes the gate reads every type, so
  # its catalog takes in the shared global layer too (`get_schema_for_redaction/3`
  # falls back to it); that answer is never stored by a shared cache.
  defp catalog(dataset, caller, opts) do
    base = [
      workspace_id: Keyword.get(opts, :workspace_id),
      project_id: Keyword.get(opts, :project_id),
      memoize: Keyword.get(opts, :memoize, false)
    ]

    if Schema.bypasses_visibility_gate?(caller),
      do: Schema.list_schemas(dataset, [include_global: true] ++ base),
      else: Schema.list_schemas(dataset, base)
  end

  @doc """
  `%{type => keys}`: the series keys `caller` may not read, for each schema
  of `schemas` that has one. Empty for an admin, or when no schema restricts
  a series key.
  """
  @spec hidden_keys([term()], term()) :: %{String.t() => [String.t()]}
  def hidden_keys(schemas, caller) do
    caller = caller || CallerContext.anonymous()

    schemas
    |> Enum.reduce(%{}, fn schema, acc ->
      case Enum.reject(@series_keys, &readable_key?(schema, &1, caller)) do
        [] -> acc
        keys -> Map.update(acc, schema_name(schema), keys, &Enum.uniq(&1 ++ keys))
      end
    end)
    |> Map.delete(nil)
  end

  defp readable_key?(schema, key, caller) do
    Envelope.content_field_readable?(schema, key, caller) and
      Enum.all?(@name_keys, &Envelope.content_field_readable?(schema, key <> "." <> &1, caller))
  end

  defp schema_name(%{name: name}) when is_binary(name), do: name
  defp schema_name(%{"name" => name}) when is_binary(name), do: name
  defp schema_name(_), do: nil

  defp base(dataset, opts, schemas) do
    workspace_id = Keyword.get(opts, :workspace_id)
    project_id = Keyword.get(opts, :project_id)
    caller = Keyword.get(opts, :caller_context)

    from(d in Document)
    |> DocumentAccess.scope_generic()
    |> scope_to_dataset(dataset, workspace_id, project_id, Keyword.get(opts, :memoize, false))
    |> scope_to_workspace_or_global(workspace_id, project_id)
    |> scope_to_owner(caller)
    |> maybe_scope_to_grants(opts)
    |> visible_types(caller, schemas)
    |> DocumentsRetriever.perspective_filter(:published)
    |> types(Keyword.get(opts, :type), Keyword.get(opts, :types))
  end

  # `DocumentsRetriever.scope_to_dataset/5`'s rule: the dataset id the read's
  # scope resolves, else the dataset string.
  defp scope_to_dataset(query, dataset, workspace_id, project_id, memoize) do
    opts =
      if is_binary(workspace_id),
        do: [project_id: project_id, workspace_id: workspace_id, memoize: memoize],
        else: [project_id: project_id, memoize: memoize]

    case Barkpark.Content.resolve_read_dataset_id(dataset, opts) do
      id when is_binary(id) -> where(query, [d], d.dataset_id == ^id)
      _ -> where(query, [d], d.dataset == ^dataset)
    end
  end

  # `DocumentsRetriever.restrict_anonymous_to_public_types/3`'s rule: an
  # allowlist of public schema types unless the caller has earned more.
  defp visible_types(query, caller, schemas) do
    if Schema.bypasses_visibility_gate?(caller) do
      query
    else
      names = Schema.public_type_names(schemas)
      where(query, [d], d.type in ^names)
    end
  end

  defp types(query, type, _types) when is_binary(type), do: where(query, [d], d.type == ^type)

  defp types(query, _type, [_ | _] = types), do: where(query, [d], d.type in ^types)

  defp types(query, _type, _types), do: query

  defp escape_like(word) do
    word
    |> String.replace("\\", "\\\\")
    |> String.replace("%", "\\%")
    |> String.replace("_", "\\_")
  end
end
