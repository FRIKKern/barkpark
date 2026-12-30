defmodule Barkpark.BoardFixtures do
  @moduledoc false

  import Ecto.Query, only: [from: 2]

  alias Barkpark.Auth
  alias Barkpark.Content.Document
  alias Barkpark.Repo
  alias BarkparkWeb.ConnCase

  def setup_board do
    admin_token = "board-admin-" <> Ecto.UUID.generate()

    # HERMETIC GUARD (tlv-bl-board-live-connected-mount-regression): the board
    # mount projects the WHOLE `type:task` corpus of the production dataset, so
    # every exact-corpus assertion below (momentum pct, done counts, empty
    # banner, filter facets) is poisoned by any task document that survives in
    # the shared test database. Such rows are real: `cycle_fleet_test`'s
    # `Sandbox.unboxed_run` COMMITS its fixtures, and a killed run strands them
    # forever (`mix test` migrates, never resets). Deleting strays here runs
    # inside this test's sandbox transaction — it rolls back, the database
    # keeps its rows, and THIS test sees a clean corpus.
    Repo.delete_all(from(d in Document, where: d.type == "task"))

    {:ok, _} =
      Auth.create_token(admin_token, "projects board admin", "production", [
        "read",
        "write",
        "admin"
      ])

    conn = ConnCase.scoped_conn() |> Plug.Test.init_test_session(%{"api_token" => admin_token})
    {:ok, conn: conn, admin_token: admin_token}
  end

  def task(doc_id, title, opts) do
    content =
      %{"lifecycle_status" => Keyword.fetch!(opts, :lifecycle)}
      |> put_some("priority", opts[:priority])
      |> put_some("parent_id", opts[:parent_id])
      |> put_some("labels", opts[:labels])
      |> put_some("assignee", opts[:assignee])
      |> put_some("acceptance_criteria", opts[:criteria])
      |> put_some("github", opts[:github])
      |> put_some("description", opts[:description])
      |> put_some("purpose", opts[:purpose])
      |> put_some("design_doc", opts[:design_doc])
      |> put_some("claim", opts[:claim])

    Repo.insert!(%Document{
      doc_id: doc_id,
      type: "task",
      dataset: "production",
      status: "published",
      title: title,
      rev: opts[:rev] || "rev-#{doc_id}",
      content: content
    })
  end

  defp put_some(map, _key, nil), do: map
  defp put_some(map, key, value), do: Map.put(map, key, value)
end
