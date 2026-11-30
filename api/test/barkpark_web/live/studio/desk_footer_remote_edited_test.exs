defmodule BarkparkWeb.Studio.DeskFooterRemoteEditedTest do
  @moduledoc """
  The desk footer's time words, as TanStack's DocFooter says them.

  - task-762917dbb9ef6000: after another editor's save of the open
    document, "Edited …" counts from that save. It read
    `editor_doc.updated_at`, and `editor_doc` stays this tab's own row, so
    the footer kept counting from when this page opened the document
    ("Edited 10m ago" right after B's save).
  - task-6b336810643b1a70: "Saved" for about 3 s after this tab's own save
    lands, then "Edited …" (TanStack's `justSaved`, J04; live-edit.spec.ts
    :68 and :103 wait for it). The desk said "Edited just now" at once.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, Repo}

  @dataset "production"
  @status ~s([data-pane-editing] .dk-edit-footer [data-desk-footer-status])

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "ft_remote_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Footer #{type}",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    id = "ft-remote-#{n}"
    {:ok, _} = Content.create_document(type, %{"doc_id" => id, "title" => "Here"}, @dataset)
    {:ok, _} = Content.publish_document(id, type, @dataset)

    {:ok, _} =
      Content.upsert_document(
        type,
        %{"doc_id" => "drafts." <> id, "title" => "A draft"},
        @dataset
      )

    # Both rows were stored 10 minutes ago.
    ago = DateTime.add(DateTime.utc_now(), -600, :second)

    {2, _} =
      Repo.update_all(
        from(d in Content.Document,
          where: d.type == ^type and d.doc_id in ^[id, "drafts." <> id]
        ),
        set: [updated_at: ago]
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "desk-footer-remote-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "desk-footer-remote", @dataset, ~w(read write admin), ws.id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    path = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk/#{type};#{id}"

    {:ok, conn: conn, path: path, type: type, id: id}
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp status(view),
    do: view |> element(@status) |> render() |> String.replace(~r/<[^>]+>/, "") |> String.trim()

  defp title(view), do: :sys.get_state(view.pid).socket.assigns.editor_form["title"]

  defp open(c) do
    {:ok, a, _html} = live(c.conn, c.path)
    render_async(a, 5_000)
    assert eventually(fn -> has_element?(a, "[data-pane-editing] #editor-form") end)
    assert status(a) == "Edited 10m ago", "the open draft's footer before B saves: no test"
    a
  end

  defp b_saves(c, title) do
    {:ok, _} =
      Task.async(fn ->
        Content.upsert_document(
          c.type,
          %{"doc_id" => "drafts." <> c.id, "title" => title},
          @dataset
        )
      end)
      |> Task.await(5_000)
  end

  test "B saves the open draft: A's footer says Edited just now", c do
    a = open(c)

    b_saves(c, "B words")
    assert eventually(fn -> render(a) && title(a) == "B words" end), "B's save never reached A"

    assert status(a) == "Edited just now",
           "the footer counts from A's open, not B's save: #{inspect(status(a))}"
  end

  defp a_saves(a, title) do
    BarkparkWeb.EditorPost.hook(a, "autosave", %{
      "doc" => %{"title" => title},
      "_target" => ["doc", "title"]
    })

    render(a)
  end

  defp until(fun, ms) do
    stop = System.monotonic_time(:millisecond) + ms

    Stream.repeatedly(fn -> fun.() or (Process.sleep(50) && false) end)
    |> Enum.find(fn ok -> ok or System.monotonic_time(:millisecond) > stop end)
  end

  test "A's own save: Saved for about 3 s, then Edited just now", c do
    a = open(c)
    t0 = System.monotonic_time(:millisecond)
    a_saves(a, "A typed")

    {:ok, d} = Content.get_document("drafts." <> c.id, c.type, @dataset)
    assert d.title == "A typed", "A's save did not land: no test"
    assert status(a) == "Saved"

    assert until(fn -> render(a) && status(a) == "Edited just now" end, 5_000),
           "the footer still says #{inspect(status(a))} after 5 s"

    waited = System.monotonic_time(:millisecond) - t0
    assert waited >= 2_900, "Saved held only #{waited} ms"
  end

  test "a second save inside the window keeps Saved for its own 3 s", c do
    a = open(c)
    a_saves(a, "A one")
    assert status(a) == "Saved"
    first = :sys.get_state(a.pid).socket.assigns.desk_just_saved

    a_saves(a, "A two")
    assert status(a) == "Saved"

    # The first save's timer ends nothing: the window is the second save's.
    send(a.pid, {:desk_saved_over, first})
    render(a)
    assert status(a) == "Saved"
  end

  test "another editor's save in the window: A's footer still says Saved, as TanStack's", c do
    a = open(c)
    a_saves(a, "A typed")
    assert status(a) == "Saved"

    b_saves(c, "B words")
    assert eventually(fn -> render(a) && title(a) == "B words" end), "B's save never reached A"

    # TanStack holds `justSaved` over a frame; so does the desk: the row A
    # wrote is still the one its editor names.
    assert status(a) == "Saved"
  end
end
