defmodule Barkpark.Content.Papers.CacheRefresh do
  @moduledoc """
  Rewrites a paper's derived `body_html` cache after a read found it stale
  (`Papers.reader_html/3`), so the next read takes the `:coherent` path
  instead of rendering again.

  THE ROW IS READ HERE, NEVER TAKEN FROM THE CALLER (task-4b46da22ae81bc7e).
  The doc a caller hands `reader_html/3` can be a view of the row, not the
  row: the Studio hands a write-denied viewer's editor doc, which is already
  redacted for that viewer (`ViewerClamp`). Writing THAT doc's content back
  deleted every private field from the stored row on a viewer's read. So the
  stored row is loaded by id, inside the handed doc's own workspace and
  project, and the cache is rendered from it and written into it. Only
  `body_html` and `body_html_sv` change, every other key stays as stored, and
  the optimistic lock is on the stored row's own `rev`.

  A paper without an id skips the database entirely. For a persisted
  paper, the stored blocks must match the blocks the reader saw after
  redaction. If a viewer saw only part of the source or another writer
  changed it, the refresh skips the write.

  The cache and its stamp must also match the stored values. A viewer may
  see the blocks but lack the stamp. That makes even divergent HTML look
  stale, so a refresh based on that view could erase prose.

  Byte-identical means `===`, not `==`: `1 == 1.0`, yet the renderer emits
  different text for each, so a loose match let an older struct (`1`) stamp
  its HTML onto a newer row (`1.0`), whose next read then saw a divergent
  cache and refused (`:ambiguous_source`). For the same reason the reloaded
  row must still be the revision the read classified as stale (its `rev`
  equals the handed doc's), the HTML is rendered from the STORED blocks, and
  the optimistic lock on that `rev` still catches a write after the reload.

  Best-effort by construction: this runs inside a READ. A concurrent write, a
  stale rev, or no database at all must never turn a servable paper into an
  error, so `refresh/3` catches them and returns the honest write outcome
  (`{:ok, %Document{}}`, `:skipped`, or `{:error, reason}`) rather than a
  sentinel `:ok`; the read caller (`Papers.reader_html/3`) serves its blocks
  regardless.
  """

  import Ecto.Query, only: [where: 3]

  alias Barkpark.Content.{Document, Labels, Scope}
  alias Barkpark.PortableDoc.{Projection, Render}
  alias Barkpark.Repo

  @doc """
  Refresh `paper`'s stored cache from the stored row.

  Returns the write outcome — `{:ok, %Document{}}` when updated, `:skipped`
  when `paper` is not persisted, absent in its scope, no longer at `paper`'s
  `rev`, or its blocks or cache differ from the read. A failed write or
  database error returns `{:error, reason}`, never a bare `:ok`
  (pds-bl-sentinel-ok-returner-population).
  """
  @spec refresh(term(), list(), String.t()) ::
          {:ok, %Document{}} | :skipped | {:error, term()}
  def refresh(%Document{id: id} = paper, blocks, dataset) when not is_nil(id) do
    try do
      with %Document{} = stored <- stored_row(paper),
           true <- stored.rev === paper.rev,
           content = stored.content || %{},
           true <- cache_fields(content) === cache_fields(paper.content || %{}),
           stored_blocks = Projection.read_blocks(content),
           true <- stored_blocks === blocks do
        write(stored, content, stored_blocks, dataset)
      else
        _ -> :skipped
      end
    rescue
      e -> {:error, e}
    catch
      kind, reason -> {:error, {kind, reason}}
    end
  end

  def refresh(_paper, _blocks, _dataset), do: :skipped

  defp cache_fields(content), do: Map.take(content, ~w(body_html body_html_sv))

  # The row by id, in the handed doc's own tenancy. A paper with no workspace
  # is a shared-layer row, and `:shared_only` reads exactly that layer.
  defp stored_row(%Document{id: id, workspace_id: ws, project_id: proj}) do
    Document
    |> where([d], d.id == ^id)
    |> Scope.scope_to_workspace(ws || :shared_only, proj)
    |> Repo.one()
  end

  defp write(stored, content, blocks, dataset) do
    style = get_in(content, ["style"])
    scope = [workspace_id: stored.workspace_id, project_id: stored.project_id]
    rendered = Render.render_blocks(blocks, Labels.paper_render_opts(dataset, style, scope))

    new_content =
      content
      |> Map.put("body_html", rendered)
      |> Map.put("body_html_sv", Render.body_html_render_version())

    stored
    |> Document.changeset(%{"content" => new_content})
    |> Ecto.Changeset.optimistic_lock(:rev, fn _ ->
      :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)
    end)
    # optimistic_lock assigns rev inside the Repo, after the changeset.
    |> Ecto.Changeset.prepare_changes(&Document.attest_paper_title/1)
    |> Repo.update()
  end
end
