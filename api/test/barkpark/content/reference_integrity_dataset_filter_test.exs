defmodule Barkpark.Content.ReferenceIntegrityDatasetFilterTest do
  @moduledoc """
  task-df3c4c5abc668611 — the strong-reference scan picks candidate documents
  by the same dataset rule as `Content.list_documents/3`, which feeds the
  bare-id scan. That rule matches `dataset_id` when the dataset resolves, and
  falls back to the `dataset` name only for rows with no `dataset_id`.

  Each referrer below has a `dataset_id` and a `dataset` name that point at
  different datasets, so a scan that reads the name alone disagrees with
  `list_documents`.
  """
  use Barkpark.DataCase, async: true

  import Barkpark.TenancyFixtures
  import Ecto.Query

  alias Barkpark.Content
  alias Barkpark.Content.{Document, ReferenceIntegrity}
  alias Barkpark.Repo
  alias Barkpark.Tenancy

  @ds "production"
  @other "staging"

  setup do
    ws = create_workspace!()
    proj = create_project!(ws)
    opts = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} = create_document_in!(ws, proj, "author", %{"_id" => "ann", "title" => "Ann"}, @ds)
    # Makes sure the second dataset exists before its referrer is written.
    {:ok, _} = create_document_in!(ws, proj, "author", %{"_id" => "bo", "title" => "Bo"}, @other)

    # dataset_id says production, the name says staging: list_documents
    # counts it in production.
    {:ok, _} = post!(ws, proj, "in-by-id", @ds)
    relabel!("in-by-id", @other)

    # dataset_id says staging, the name says production: list_documents
    # leaves it out of production.
    {:ok, _} = post!(ws, proj, "out-by-id", @other)
    relabel!("out-by-id", @ds)

    # A legacy row with no dataset_id: both rules fall back to the name.
    {:ok, _} = post!(ws, proj, "legacy", @ds)
    Repo.update_all(where(Document, [d], like(d.doc_id, "%legacy")), set: [dataset_id: nil])

    prod_id = Tenancy.get_dataset(proj.id, @ds).id
    other_id = Tenancy.get_dataset(proj.id, @other).id
    assert prod_id != other_id

    {:ok, ws: ws, proj: proj, opts: opts}
  end

  defp post!(ws, proj, id, dataset),
    do:
      create_document_in!(
        ws,
        proj,
        "post",
        %{"_id" => id, "title" => id, "author" => %{"_ref" => "ann"}},
        dataset
      )

  defp relabel!(id, dataset),
    do: Repo.update_all(where(Document, [d], like(d.doc_id, ^"%#{id}")), set: [dataset: dataset])

  defp ids(rows), do: rows |> Enum.map(& &1.id) |> Enum.sort()

  defp listed(opts) do
    "post"
    |> Content.list_documents(@ds, Keyword.put(opts, :perspective, :raw))
    |> Enum.map(& &1.doc_id)
    |> Enum.sort()
  end

  test "list_documents itself sees the split rows by dataset_id", ctx do
    assert listed(ctx.opts) == ["drafts.in-by-id", "drafts.legacy"]
  end

  test "referrers/3 picks the same documents as list_documents", ctx do
    assert ids(ReferenceIntegrity.referrers("ann", @ds, ctx.opts)) == listed(ctx.opts)
  end

  test "referrers_for_ids/3 picks the same documents as list_documents", ctx do
    assert %{"ann" => found} = ReferenceIntegrity.referrers_for_ids(["ann"], @ds, ctx.opts)
    assert ids(found) == listed(ctx.opts)
  end

  test "another workspace's same-named dataset is never read", ctx do
    other_ws = create_workspace!()
    other_proj = create_project!(other_ws)
    {:ok, _} = post!(other_ws, other_proj, "foreign", @ds)

    assert ids(ReferenceIntegrity.referrers("ann", @ds, ctx.opts)) ==
             ["drafts.in-by-id", "drafts.legacy"]

    assert ReferenceIntegrity.referrers("ann", @ds,
             workspace_id: other_ws.id,
             project_id: other_proj.id
           )
           |> ids() == ["drafts.foreign"]
  end

  test "an unknown dataset reads nothing", ctx do
    assert ReferenceIntegrity.referrers("ann", "nosuch", ctx.opts) == []
    assert ReferenceIntegrity.referrers_for_ids(["ann"], "nosuch", ctx.opts) == %{"ann" => []}
  end
end
