defmodule BarkparkWeb.Studio.OlderFrameAfterNewerTest do
  @moduledoc """
  task-5c066a1b55cba8bf: two other editors' saves of the open document can
  reach this tab out of order. Each writer broadcasts from its own process,
  so nothing orders writer 1's frame before writer 2's. `fresher/2` held a
  frame against this tab's own last save only, so B1's older frame, coming
  after B2's newer one, put B1's text back in the form while the store held
  B2's.

  B0 is a real save; B1 and B2 are later saves of the same document as their
  frames would carry them, B2 sent first.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.Broadcast

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "older_frame_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Older frame posts",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    id = "older-frame-#{n}"
    {:ok, _} = Content.create_document(type, %{"doc_id" => id, "title" => "Fixture"}, @dataset)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "older-frame-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "older-frame", @dataset, ~w(read write admin), ws.id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok,
     conn: conn,
     type: type,
     id: id,
     ws_id: ws.id,
     paths: %{desk: "#{root}/_desk/#{type};#{id}", studio: "#{root}/#{type}/#{id}"}}
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  # B0, a real save of another process's, and the frame it sent.
  defp b0(c, a) do
    :ok =
      Phoenix.PubSub.subscribe(Barkpark.PubSub, Broadcast.workspace_list_topic(@dataset, c.ws_id))

    {:ok, _} =
      Task.async(fn ->
        Content.upsert_document(c.type, %{"doc_id" => c.id, "title" => "From B0"}, @dataset)
      end)
      |> Task.await(5_000)

    assert_receive {:document_changed, %{doc: %{title: "From B0"}} = base}, 5_000
    assert eventually(fn -> render(a) && assigns(a).editor_form["title"] == "From B0" end)
    base
  end

  # A later save of B's, `n` seconds after B0, as its frame would carry it.
  defp frame(base, n, title) do
    %{
      base
      | rev: "#{base.rev}-#{n}",
        event_id: nil,
        doc: %{base.doc | title: title, updated_at: DateTime.add(base.doc.updated_at, n, :second)}
    }
  end

  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: an older save's frame after a newer one leaves the newer text", c do
      {:ok, a, _} = live(c.conn, c.paths[@surface])
      render_async(a, 5_000)
      assert eventually(fn -> assigns(a)[:editor_form]["title"] == "Fixture" end)

      base = b0(c, a)

      send(a.pid, {:doc_updated, frame(base, 2, "From B2")})
      assert eventually(fn -> render(a) && assigns(a).editor_form["title"] == "From B2" end)

      send(a.pid, {:doc_updated, frame(base, 1, "From B1")})
      render(a)

      assert assigns(a).editor_form["title"] == "From B2",
             "B1's older frame put #{inspect(assigns(a).editor_form["title"])} back"
    end

    test "#{surface}: control: a newer save's frame after an older one is taken", c do
      {:ok, a, _} = live(c.conn, c.paths[@surface])
      render_async(a, 5_000)
      assert eventually(fn -> assigns(a)[:editor_form]["title"] == "Fixture" end)

      base = b0(c, a)

      send(a.pid, {:doc_updated, frame(base, 1, "From B1")})
      assert eventually(fn -> render(a) && assigns(a).editor_form["title"] == "From B1" end)

      send(a.pid, {:doc_updated, frame(base, 2, "From B2")})

      assert eventually(fn -> render(a) && assigns(a).editor_form["title"] == "From B2" end),
             "B2's newer frame was not taken: #{inspect(assigns(a).editor_form["title"])}"
    end
  end
end
