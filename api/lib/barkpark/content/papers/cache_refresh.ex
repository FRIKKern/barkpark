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

  Two conditions, each load-bearing. The paper must be a persisted row (a bare
  in-memory `%Document{}` has no id, and the pure unit seam must never touch
  the Repo). And the STORED blocks must be byte-identical to the blocks the
  read rendered from: those arrive from the Envelope, i.e. post-redaction, so
  a difference means the caller's view is not the row (redacted, or older than
  a write since). Then nothing is written.

  Best-effort by construction: this runs inside a READ. A concurrent write, a
  stale rev, or no database at all must never turn a servable paper into an
  error, so every failure is swallowed and the caller serves its blocks
  regardless.
  """

  import Ecto.Query, only: [where: 3]

  alias Barkpark.Content.{Document, Labels, Scope}
  alias Barkpark.PortableDoc.{Projection, Render}
  alias Barkpark.Repo

  @doc "Refresh `paper`'s stored cache from the stored row. Always `:ok`."
  @spec refresh(term(), list(), String.t()) :: :ok
  def refresh(%Document{id: id} = paper, blocks, dataset) when not is_nil(id) do
    try do
      with %Document{} = stored <- stored_row(paper),
           content = stored.content || %{},
           true <- Projection.read_blocks(content) == blocks do
        write(stored, content, blocks, dataset)
      end
    rescue
      _ -> :error
    catch
      _, _ -> :error
    end

    :ok
  end

  def refresh(_paper, _blocks, _dataset), do: :ok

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
    |> Repo.update()
  end
end
