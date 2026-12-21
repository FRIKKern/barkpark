defmodule Barkpark.Content.Papers.StaleTitleAudit do
  @moduledoc """
  Read-only census of Paper titles that may hold once-hidden text.

  Before #37319, removing a first heading kept the stored title. If that
  heading held a hidden bound value, the column kept the value after the
  last binding was gone. A reader rule is **proposed**, not applied: show
  readers of a Paper without bindings the save-rule title
  (`Barkpark.Content.Papers.ReaderTitle.save_title/2`) when the stored title
  differs. This census measures what that rule and a later repair would
  reach (`docs/ops/paper-stale-title-repair.md`). It changes nothing.

  It reports counts and row ids only, never titles, slugs or content. All
  reads run in one `READ ONLY` transaction that is always rolled back.

    * `unbound` - Paper rows without bindings.
    * `unbound_mismatched` - those with a non-NULL stored title that differs
      from the save rule: everything the proposed rule would change for
      readers, column-only renames included.
    * `bound_mismatched` - rows with bindings whose title differs from the
      save rule. The proposed rule leaves these to the binding checks:
      renamed bound Papers, and possibly a stale copy next to a binding
      that is still visible.
    * `candidates` and `candidate_ids` - unbound rows where the title column,
      `preview.title` or `preview.image.alt` differs from the save rule and
      equals the title, or the save-rule title, of a revision of the same
      Paper that had bindings. A lower bound: a stale copy with no such
      revision on record is not found. A match is evidence, not proof that
      the text was private, and it does not authorize a repair.
  """

  import Ecto.Query

  alias Barkpark.Content.{Document, DraftId, Revision}
  alias Barkpark.Content.Papers.ReaderTitle
  alias Barkpark.Repo

  @batch_size 200

  @doc "Run the census. Returns counts and candidate row ids."
  def run do
    read_only(fn -> census() end)
  end

  @doc """
  The operator entry point for the mix task and `bin/barkpark eval`. Starts
  only the repo (`Ecto.Migrator.with_repo/3`, as `Barkpark.Release.migrate/0`
  does), never the application tree: its schema bootstrap can write before
  the read-only transaction begins. On a node whose repo already runs, it
  uses that repo. One connection serves the whole scan. Each statement keeps
  the repo's timeout, and there is no overall deadline.
  """
  def report do
    if Process.whereis(Repo) do
      run()
    else
      Application.load(:barkpark)
      {:ok, result, _apps} = Ecto.Migrator.with_repo(Repo, fn _repo -> run() end, pool_size: 1)
      result
    end
  end

  @doc """
  Run `fun` in a transaction that refuses writes and is always rolled back.
  A write inside `fun` raises.
  """
  def read_only(fun) when is_function(fun, 0) do
    result =
      Repo.transaction(
        fn ->
          Repo.query!("SET TRANSACTION READ ONLY")
          Repo.rollback({:read_only, fun.()})
        end,
        timeout: :infinity
      )

    {:error, {:read_only, value}} = result
    value
  end

  defp census do
    query =
      from(d in Document,
        where: d.type == "paper",
        order_by: [asc: d.id],
        limit: @batch_size,
        select: %{
          id: d.id,
          rev: d.rev,
          doc_id: d.doc_id,
          title: d.title,
          dataset: d.dataset,
          workspace_id: d.workspace_id,
          project_id: d.project_id,
          bound: fragment("bp_document_has_portable_doc_bindings(?)", d.content),
          preview_title: fragment("?->'preview'->>'title'", d.content),
          preview_alt: fragment("?->'preview'->'image'->>'alt'", d.content),
          content:
            fragment(
              "jsonb_build_object('title', ?->'title', 'blocks', ?->'blocks')",
              d.content,
              d.content
            )
        }
      )

    acc = %{unbound: 0, unbound_mismatched: 0, bound_mismatched: 0, candidate_ids: []}
    acc = scan(query, nil, acc)
    ids = Enum.sort(acc.candidate_ids)
    Map.merge(acc, %{candidate_ids: ids, candidates: length(ids)})
  end

  defp scan(query, cursor, acc) do
    page = if cursor, do: where(query, [d], d.id > ^cursor), else: query
    rows = Repo.all(page)
    {bound, unbound} = Enum.split_with(rows, & &1.bound)
    mismatched = Enum.filter(unbound, &mismatched?/1)
    copies = Enum.filter(unbound, &(stale_values(&1) != []))

    acc = %{
      acc
      | unbound: acc.unbound + length(unbound),
        unbound_mismatched: acc.unbound_mismatched + length(mismatched),
        bound_mismatched: acc.bound_mismatched + Enum.count(bound, &mismatched?/1),
        candidate_ids: candidates(copies) ++ acc.candidate_ids
    }

    if length(rows) == @batch_size,
      do: scan(query, List.last(rows).id, acc),
      else: acc
  end

  defp mismatched?(%{title: title}) when not is_binary(title), do: false
  defp mismatched?(row), do: not ReaderTitle.saved_title?(row)

  # The column and the preview copies that differ from the save-rule title.
  defp stale_values(row) do
    saved = ReaderTitle.save_title(row.content, row.doc_id)

    for value <- [row.title, row.preview_title, row.preview_alt],
        is_binary(value),
        value != saved,
        uniq: true,
        do: value
  end

  defp candidates([]), do: []

  defp candidates(rows) do
    slugs = rows |> Enum.map(&DraftId.published_id(&1.doc_id)) |> Enum.uniq()

    titles =
      from(r in Revision,
        where: r.type == "paper" and r.doc_id in ^slugs,
        where: fragment("bp_document_has_portable_doc_bindings(?)", r.content),
        select: %{
          doc_id: r.doc_id,
          dataset: r.dataset,
          workspace_id: r.workspace_id,
          project_id: r.project_id,
          title: r.title,
          content:
            fragment(
              "jsonb_build_object('title', ?->'title', 'blocks', ?->'blocks')",
              r.content,
              r.content
            )
        }
      )
      |> Repo.all()
      |> Enum.flat_map(fn r ->
        key = {r.doc_id, r.dataset, r.workspace_id, r.project_id}

        for title <- [r.title, ReaderTitle.save_title(r.content, r.doc_id)],
            is_binary(title),
            do: {key, title}
      end)
      |> MapSet.new()

    for row <- rows,
        key =
          {DraftId.published_id(row.doc_id), row.dataset, row.workspace_id, row.project_id},
        Enum.any?(stale_values(row), &MapSet.member?(titles, {key, &1})),
        do: row.id
  end
end
