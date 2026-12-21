defmodule BarkparkWeb.Studio.DeskLiveUpdatesUntypedRefreshTest do
  @moduledoc """
  A followed document pane opened from a link with no `type=` (a hand-trimmed
  link) is untyped: its pane's `type` is the list's, and its real type is
  looked up on read. When someone else saves that document, the change
  arrives as `{real_type, id}`; the pane reads again and shows the new title.
  Before, `LiveRefresh.stale?/3` matched it on `{pane.type, id}` and the pane
  kept the old title.

  A typed pane still reads again only on a change of its own `{type, id}`.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    author = "untyped_author_#{n}"
    post = "untyped_post_#{n}"
    other = "untyped_other_#{n}"

    for {name, fields} <- [
          {author, [%{"name" => "title", "title" => "Title", "type" => "string"}]},
          {other, [%{"name" => "title", "title" => "Title", "type" => "string"}]},
          {post,
           [
             %{"name" => "title", "title" => "Title", "type" => "string"},
             %{"name" => "author", "title" => "Author", "type" => "reference", "to" => [author]}
           ]}
        ] do
      {:ok, _} =
        Content.upsert_schema(
          %{"name" => name, "title" => name, "visibility" => "public", "fields" => fields},
          @dataset
        )
    end

    ada = "untyped-ada-#{n}"
    bob = "untyped-bob-#{n}"
    one = "untyped-post-#{n}"

    for {id, title} <- [{ada, "Ada Published"}, {bob, "Bob Published"}] do
      {:ok, _} = Content.create_document(author, %{"doc_id" => id, "title" => title}, @dataset)
    end

    {:ok, _} =
      Content.create_document(
        post,
        %{
          "doc_id" => one,
          "title" => "Post One",
          "content" => %{"author" => %{"_ref" => ada, "_type" => "reference"}}
        },
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"

    raw = "desk-untyped-" <> Ecto.UUID.generate()
    ws = Tenancy.get_default_workspace()
    {:ok, _} = Auth.create_token(raw, "desk-untyped", @dataset, ["read", "write", "admin"], ws.id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    {:ok,
     conn: conn,
     base: base,
     author: author,
     post: post,
     other: other,
     ada: ada,
     bob: bob,
     one: one}
  end

  # Wait for a value the view reaches after a message, never right after a send.
  defp poll(view, fun, tries \\ 50) do
    render_async(view, 5_000)

    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(100) && poll(view, fun, tries - 1)
    end
  end

  # Ada is pane 3, read-only; Bob, after it, is in the editor.
  defp ada_shows?(view, title), do: render(element(view, ~s([data-pane-index="3"]))) =~ title

  defp ada_pane(view),
    do: view |> element(~s([data-pane-index="3"])) |> render() |> String.slice(0, 400)

  defp open(c, ada_seg) do
    {:ok, view, _html} =
      live(c.conn, "#{c.base}/#{c.post};#{c.one};#{ada_seg};#{c.bob},type=#{c.author}")

    assert assigns(view).active == 4, "precondition: ada is a read-only pane"
    assert poll(view, fn -> ada_shows?(view, "Ada Published") end), ada_pane(view)
    view
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  # Renamed in the store behind the app's back (no broadcast of its own).
  defp rename_quietly(id, title) do
    %{num_rows: rows} =
      Barkpark.Repo.query!(
        "UPDATE documents SET title = $3 WHERE doc_id IN ($1, $2)",
        [id, "drafts." <> id, title]
      )

    assert rows > 0
  end

  test "a followed pane with no type= shows the new title after another editor saves", c do
    view = open(c, c.ada)
    assert assigns(view).desk_panes |> Enum.at(3) |> Map.fetch!(:pane) |> Map.get(:untyped)

    {:ok, _} =
      Content.upsert_document(c.author, %{"doc_id" => c.ada, "title" => "Ada Renamed"}, @dataset)

    send(view.pid, {:document_changed, %{type: c.author, doc_id: c.ada}})
    send(view.pid, :desk_refresh)

    assert poll(view, fn -> ada_shows?(view, "Ada Renamed") end),
           "the followed pane still shows: " <> ada_pane(view)
  end

  test "an untyped pane does not read again for another document's change", c do
    view = open(c, c.ada)
    rename_quietly(c.ada, "Ada Quiet")

    send(view.pid, {:document_changed, %{type: c.other, doc_id: "untyped-x"}})
    send(view.pid, :desk_refresh)
    Process.sleep(600)
    render_async(view, 5_000)

    assert ada_shows?(view, "Ada Published"), "the pane read again: " <> ada_pane(view)
  end

  test "a typed pane does not read again for the same id under another type", c do
    view = open(c, "#{c.ada},type=#{c.author}")
    rename_quietly(c.ada, "Ada Quiet")

    send(view.pid, {:document_changed, %{type: c.other, doc_id: c.ada}})
    send(view.pid, :desk_refresh)
    Process.sleep(600)
    render_async(view, 5_000)

    assert ada_shows?(view, "Ada Published"), "the pane read again: " <> ada_pane(view)
  end
end
