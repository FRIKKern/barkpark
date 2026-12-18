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
  perspective (no `drafts.` row, whoever asks). A field the caller may not
  read is dropped later, by the hit envelope, before a value can suggest.
  """

  import Ecto.Query

  import Barkpark.Content.Scope,
    only: [scope_to_workspace_or_global: 3, scope_to_owner: 2, maybe_scope_to_grants: 2]

  alias Barkpark.Content.{Document, DocumentAccess, Schema}
  alias Barkpark.Repo
  alias Barkpark.Search.DocumentsRetriever

  # Same as the search: the LIKE patterns are values, so the plan is made for them.
  @planned_per_call [prepare: :unnamed]

  @heavy_content_keys ~w(body body_html blocks cells)

  # Matching documents read per request at most (see `documents/4`).
  @candidates 300

  @doc """
  Up to `limit` documents, one per distinct series text, shortest series
  first, from the first #{@candidates} matching documents. `words` are folded
  with `PrefixSuggest.sql_fold/1`.
  """
  @spec documents([String.t()], String.t(), keyword(), pos_integer()) :: [Document.t()]
  def documents([], _dataset, _opts, _limit), do: []

  def documents(words, dataset, opts, limit) do
    matching =
      Enum.reduce(words, base(dataset, opts), fn word, q ->
        pattern = "% " <> escape_like(word) <> "%"
        where(q, [d], fragment("bp_suggest_series(?) LIKE ?", d.content, ^pattern))
      end)

    # A short prefix matches thousands of documents that share a few series,
    # and each match reads the document's content to recheck. The first
    # @candidates matches the index returns are enough to name the series a
    # reader is typing; a longer prefix narrows the match below the cap.
    candidates =
      from(d in matching,
        where: fragment("bp_suggest_series(?) IS NOT NULL", d.content),
        limit: ^@candidates,
        select: %{
          id: d.id,
          updated_at: d.updated_at,
          series: fragment("bp_suggest_series(?)", d.content)
        }
      )

    # One row per series text, the most recently updated document carrying it.
    distinct_series =
      from(c in subquery(candidates),
        distinct: c.series,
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

  defp base(dataset, opts) do
    workspace_id = Keyword.get(opts, :workspace_id)
    project_id = Keyword.get(opts, :project_id)
    caller = Keyword.get(opts, :caller_context)

    from(d in Document)
    |> DocumentAccess.scope_generic()
    |> scope_to_dataset(dataset, workspace_id, project_id, Keyword.get(opts, :memoize, false))
    |> scope_to_workspace_or_global(workspace_id, project_id)
    |> scope_to_owner(caller)
    |> maybe_scope_to_grants(opts)
    |> visible_types(dataset, caller, opts)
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
  defp visible_types(query, dataset, caller, opts) do
    if Schema.bypasses_visibility_gate?(caller) do
      query
    else
      names =
        Schema.public_type_names(dataset,
          workspace_id: Keyword.get(opts, :workspace_id),
          project_id: Keyword.get(opts, :project_id),
          memoize: Keyword.get(opts, :memoize, false)
        )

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
