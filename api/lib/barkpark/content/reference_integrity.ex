defmodule Barkpark.Content.ReferenceIntegrity do
  @moduledoc """
  Which documents still point at a document before delete or unpublish
  removes it (task-c8c22ee8076535fe).

  Sanity refuses to delete a document that another document references with a
  strong reference, and so does Barkpark's `/mutate` door now. A referrer is
  any other document in the same dataset and tenant whose content holds:

    * a reference object `{"_ref": "<id>"}` anywhere — top level, nested in an
      object, or inside an array — unless it is marked `"_weak": true`; or
    * a bare-id value in a field the schema declares as `reference` (the older
      shape `Content.find_referencing_docs/3` already reads). That scan runs
      with `bare_only: true`: a `{"_ref", "_weak": true}` object in such a field
      is a weak reference and does not count.

  Both scans pick candidate documents by one dataset rule,
  `WriteScope.filter_dataset/3`, the same one `Content.list_documents/3` uses
  for the bare-id scan: `dataset_id` when the dataset resolves, the `dataset`
  name otherwise (task-df3c4c5abc668611).

  It reads live document content, not the `content_edges` table: edges are
  projected by a background job and can lag a write, which would let a delete
  through right after a reference was added.

  Both spellings of the target (`<id>` and `drafts.<id>`) are excluded, so a
  document never blocks its own delete.
  """

  import Ecto.Query

  alias Barkpark.Content
  alias Barkpark.Content.{Document, DraftId}
  alias Barkpark.Repo

  import Barkpark.Content.Scope, only: [scope_to_workspace: 3]
  import Barkpark.Content.WriteScope, only: [filter_dataset: 3]

  # Every reference object to $id at any depth, skipping `_weak: true`. Bound
  # as a parameter: Ecto reads each `?` in a fragment as a placeholder, and
  # jsonpath filters are written with `?`.
  @strong_ref_path "$.** ? (@._ref == $id && !exists(@._weak ? (@ == true)))"

  # Every strong `_ref` VALUE in a document, at any depth. The batched scan
  # below reads these once per document and matches them against the whole id
  # set, instead of walking the document once per id.
  @strong_ref_values_path "$.** ? (exists(@._ref) && !exists(@._weak ? (@ == true)))._ref"

  @default_limit 50

  # Publishers can share a target. Removals exclude all publishers until
  # commit. Keep these locks separate from destination locks: two documents
  # may publish references to each other while holding their own destinations.
  # Sort the actual lock keys in one round trip, independent of content order.
  defp lock_targets!([], _, _, _), do: :ok

  defp lock_targets!(ids, dataset, workspace, :publish) do
    Repo.query!(
      """
      SELECT pg_advisory_xact_lock_shared(key)
      FROM (SELECT DISTINCT hashtextextended(value, 0) AS key
            FROM unnest($1::text[]) AS ids(value) ORDER BY key) ordered
      """,
      [lock_keys(ids, dataset, workspace)]
    )

    :ok
  end

  defp lock_targets!(ids, dataset, workspace, :remove) do
    Repo.query!(
      """
      SELECT pg_advisory_xact_lock(key)
      FROM (SELECT DISTINCT hashtextextended(value, 0) AS key
            FROM unnest($1::text[]) AS ids(value) ORDER BY key) ordered
      """,
      [lock_keys(ids, dataset, workspace)]
    )

    :ok
  end

  defp lock_keys(ids, dataset, workspace) do
    workspace = Repo.uuid_or_nil(workspace) || workspace
    Enum.map(ids, &Jason.encode!(["reference", workspace, dataset, &1]))
  end

  @doc "Lock the whole removal run before computing its shared referrer snapshot."
  def locked_referrers_for_ids(ids, dataset, opts) do
    lock_targets!(Enum.map(ids, &DraftId.published_id/1), dataset, opts[:workspace_id], :remove)
    referrers_for_ids(ids, dataset, opts)
  end

  @doc "Remember live targets without rejecting legacy references already missing at the door."
  def publish_targets(original, content, schema, dataset, scope) do
    ids = targets(content, schema)
    # Strengthening already saw a live target even if removal has committed
    # since that lookup. Recheck it alongside the other live targets.
    added = if original == content, do: [], else: ids -- targets(original, schema)
    {ids, Enum.uniq(added ++ live_targets(ids, dataset, scope))}
  end

  # Match the nested objects and declared bare ids of the inbound scan.
  defp targets(content, schema) do
    bare =
      for %{"type" => "reference", "name" => name} <- (schema && schema.fields) || [],
          id = content[name],
          is_binary(id),
          do: id

    content |> collect_targets(bare) |> Enum.uniq()
  end

  defp collect_targets(%{} = node, acc) do
    id = node["_ref"]
    acc = if is_binary(id) and node["_weak"] != true, do: [id | acc], else: acc
    Enum.reduce(node, acc, fn {_, child}, ids -> collect_targets(child, ids) end)
  end

  defp collect_targets(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_targets/2)

  defp collect_targets(_, acc), do: acc

  defp live_targets([], _, _), do: []

  defp live_targets(ids, dataset, scope) do
    opts = [workspace_id: scope["workspace_id"], project_id: scope["project_id"]]

    from(d in Document, where: d.doc_id in ^ids, select: d.doc_id, distinct: true)
    |> filter_dataset(dataset, opts)
    |> scope_to_workspace(opts[:workspace_id], opts[:project_id])
    |> Repo.all()
  end

  @doc "If removal won, refuse to publish a reference whose target disappeared."
  def lock_publish!({ids, live}, dataset, scope) do
    lock_targets!(ids, dataset, scope["workspace_id"], :publish)
    if live -- live_targets(live, dataset, scope) != [], do: Repo.rollback(:not_found)
    :ok
  end

  @doc "Checks for a removal conflict using the same referrers for delete and unpublish."
  def check_removal(doc_id, dataset, opts, phase \\ :locked) do
    id = DraftId.published_id(doc_id)

    referrers =
      case Keyword.get(opts, :precomputed_referrers) do
        %{^id => found} ->
          found

        _ ->
          # The batch took every lock before its scan. Single removals take
          # theirs here, then read a fresh READ COMMITTED snapshot.
          if phase == :locked, do: lock_targets!([id], dataset, opts[:workspace_id], :remove)
          referrers(id, dataset, opts)
      end

    case referrers do
      [] -> :ok
      found -> {:error, {:document_referenced, id, found}}
    end
  end

  @doc "Records an override in the removal transaction when strong referrers exist."
  def audit_override(_operation, _doc, _dataset, [], _opts), do: :ok

  def audit_override(operation, %Document{} = doc, dataset, referrers, opts) do
    user_id = Keyword.get(opts, :user_id)

    with {:ok, _event} <-
           Barkpark.Audit.emit(%{
             category: "content_mutation",
             action: "document.#{operation}_forced",
             subject: DraftId.published_id(doc.doc_id),
             actor_type: if(user_id, do: "user"),
             actor_id: user_id,
             workspace_id: doc.workspace_id,
             project_id: doc.project_id,
             metadata: %{
               "type" => doc.type,
               "dataset" => dataset,
               "referrer_count" => length(referrers),
               "referrers" => Enum.map(referrers, &"#{&1.type}:#{&1.id}")
             }
           }),
         do: :ok
  end

  @doc """
  Documents that hold a strong reference to `doc_id`, as
  `[%{id: doc_id, type: type}]`, at most `:limit` (default #{@default_limit}).
  `opts` carries the request scope (`:workspace_id`, `:project_id`).
  """
  @spec referrers(String.t(), String.t(), keyword()) :: [%{id: String.t(), type: String.t()}]
  def referrers(doc_id, dataset, opts \\ []) when is_binary(doc_id) do
    # Fail CLOSED on tenancy (task-f758cabf3a936e5e): a caller with no
    # workspace reads no referrers at all, rather than every tenant's. Both
    # halves below take the same scope, so they can never disagree about
    # whose documents count. The /mutate door always resolves a workspace.
    if is_nil(Keyword.get(opts, :workspace_id)),
      do: [],
      else: scoped_referrers(doc_id, dataset, opts)
  end

  defp scoped_referrers(doc_id, dataset, opts) do
    pub_id = DraftId.published_id(doc_id)
    self_ids = [pub_id, DraftId.draft_id(pub_id)]
    limit = Keyword.get(opts, :limit, @default_limit)

    ref_objects =
      from(d in Document,
        where: d.doc_id not in ^self_ids,
        where:
          fragment(
            "jsonb_path_exists(?, (?::text)::jsonpath, jsonb_build_object('id', ?::text))",
            d.content,
            ^@strong_ref_path,
            ^pub_id
          ),
        order_by: [asc: d.doc_id],
        limit: ^limit,
        select: %{id: d.doc_id, type: d.type}
      )
      |> filter_dataset(dataset, opts)
      |> scope_to_workspace(
        Keyword.get(opts, :workspace_id),
        Keyword.get(opts, :project_id)
      )
      |> Repo.all()

    bare_ids =
      pub_id
      |> Content.find_referencing_docs(dataset, Keyword.put(opts, :bare_only, true))
      |> Enum.reject(&(&1.doc_id in self_ids))
      |> Enum.map(&%{id: &1.doc_id, type: &1.type})

    (ref_objects ++ bare_ids)
    |> Enum.uniq_by(& &1.id)
    |> Enum.sort_by(& &1.id)
    |> Enum.take(limit)
  end

  @doc """
  Batched sibling of `referrers/3` (task-6b5e4b3e572d38c9): referrers for the
  WHOLE `doc_ids` set in one pass, bounded query count independent of
  `length(doc_ids)`, instead of `length(doc_ids)` × this module's own query
  count. `Content.Mutations` uses this for consecutive removals. One call per
  id turns a batch of N removals into
  O(N × reference fields) queries inside one transaction.

  Returns `%{published_id => [%{id:, type:}]}`.

  THE ONE DELIBERATE BEHAVIOUR DIFFERENCE from calling `referrers/3` once per
  id: every id in `doc_ids` is excluded from EVERY OTHER id's referrer set,
  not only its own. Two documents in the SAME batch that reference each
  other no longer block one another -- the whole batch is one transaction,
  so both vanish together regardless of processing order. The single-id
  path is order-dependent for exactly this case (a referencer already
  deleted earlier in the SAME transaction is invisible to a later
  `referrers/3` call; one that comes later in the list still blocks the
  earlier delete). `Content.Mutations` calls this for consecutive operations
  of the same kind, so each precompute sees the writes before that run.
  """
  @spec referrers_for_ids([String.t()], String.t(), keyword()) :: %{
          optional(String.t()) => [%{id: String.t(), type: String.t()}]
        }
  def referrers_for_ids(doc_ids, dataset, opts \\ []) when is_list(doc_ids) do
    pub_ids = doc_ids |> Enum.map(&DraftId.published_id/1) |> Enum.uniq()

    if is_nil(Keyword.get(opts, :workspace_id)) do
      for id <- pub_ids, into: %{}, do: {id, []}
    else
      scoped_referrers_for_ids(pub_ids, dataset, opts)
    end
  end

  defp scoped_referrers_for_ids(pub_ids, dataset, opts) do
    excluded_all = pub_ids |> Enum.flat_map(&[&1, DraftId.draft_id(&1)]) |> Enum.uniq()
    limit = Keyword.get(opts, :limit, @default_limit)

    ref_objects_by_target = ref_objects_for_ids(pub_ids, excluded_all, dataset, opts)

    bare_by_target =
      Content.Edges.find_referencing_docs_for_ids(
        pub_ids,
        dataset,
        Keyword.put(opts, :bare_only, true)
      )

    for pub_id <- pub_ids, into: %{} do
      bare =
        bare_by_target
        |> Map.get(pub_id, [])
        |> Enum.reject(&(&1.doc_id in excluded_all))
        |> Enum.map(&%{id: &1.doc_id, type: &1.type})

      merged =
        (Map.get(ref_objects_by_target, pub_id, []) ++ bare)
        |> Enum.uniq_by(& &1.id)
        |> Enum.sort_by(& &1.id)
        |> Enum.take(limit)

      {pub_id, merged}
    end
  end

  # The `$.**` structural-reference arm, batched: ONE query that walks each
  # document's content ONCE, collects its strong `_ref` values, and keeps the
  # row when any of them is in `pub_ids`. That WHERE only proves "matches AT
  # LEAST ONE id", never which, so each candidate row's own `content` (already
  # fetched) is walked in Elixir to attribute it to the right target(s). The
  # candidate set is already narrowed by SQL, so this walk runs over the
  # (small) match set, never the whole corpus.
  #
  # task-d374f21e76ea166f: this WHERE used to OR one `jsonb_path_exists(content,
  # @strong_ref_path, id)` per id. Postgres evaluated each one against every
  # document in the tenant's dataset, so a run of N deletes walked the whole
  # corpus N times inside one statement. Measured locally on 28,044 synthetic
  # documents averaging 10 KB of JSON text (the document count of the gyl
  # import that hit the 500): one walk took 2.6 s, two OR-ed walks 6.3 s and
  # fourteen 30.7 s, and Ecto's default query timeout is 15 s. This form took
  # 2.1 s for 2 ids, 3.9 s for 14 and 4.7 s for 500 on the same corpus. A
  # jsonpath `$ids[*]` comparison is no better: it compares every node against
  # every id (500 ids: 231 s).
  defp ref_objects_for_ids(pub_ids, excluded_all, dataset, opts) do
    from(d in Document,
      where: d.doc_id not in ^excluded_all,
      where:
        fragment(
          "EXISTS (SELECT 1 FROM jsonb_path_query(?, (?::text)::jsonpath) AS r(v) WHERE jsonb_typeof(r.v) = 'string' AND r.v #>> '{}' = ANY(?))",
          d.content,
          ^@strong_ref_values_path,
          type(^pub_ids, {:array, :string})
        ),
      select: %{id: d.doc_id, type: d.type, content: d.content}
    )
    |> filter_dataset(dataset, opts)
    |> scope_to_workspace(Keyword.get(opts, :workspace_id), Keyword.get(opts, :project_id))
    |> Repo.all()
    |> Enum.reduce(%{}, fn row, acc ->
      matches = targets(row.content, nil) |> Enum.filter(&(&1 in pub_ids))

      Enum.reduce(matches, acc, fn target, acc2 ->
        Map.update(
          acc2,
          target,
          [%{id: row.id, type: row.type}],
          &[%{id: row.id, type: row.type} | &1]
        )
      end)
    end)
  end
end
