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

  task-15ca503f7a4656a0: "older" is commit order, the saves'
  `mutation_events` ids, not `updated_at`. Ecto stamps `updated_at` in the
  writer before its UPDATE waits for the row's lock, so a save stamped first
  can commit last, on one node. The frames below carry both, and where the
  two orders disagree the editor ends on the save that committed last. A
  frame with no event id falls back to the stamp.

  task-52abb7dd314336e1: the same holds between another editor's frame and
  this tab's own last save. A's save carries its event id
  (`Document.event_id`), so a frame that committed after it is taken though
  it was stamped before it, and one that committed before it is dropped
  though it was stamped after it.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.Broadcast
  alias BarkparkWeb.Studio.StudioLive.Handlers.Lifecycle
  import Ecto.Query, only: [from: 2]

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

  # A later save of B's, as its frame would carry it: committed `n`-th after
  # B0 (its event id) and stamped `at` seconds after B0 (`n` unless given).
  # `event: false` sends no event id.
  defp frame(base, n, title, opts \\ []) do
    at = Keyword.get(opts, :at, n)

    %{
      base
      | rev: "#{base.rev}-#{n}",
        event_id: if(Keyword.get(opts, :event, true), do: base.event_id + n),
        doc: %{
          base.doc
          | title: title,
            updated_at: DateTime.add(base.doc.updated_at, at, :second)
        }
    }
  end

  defp open(c, surface) do
    {:ok, a, _} = live(c.conn, c.paths[surface])
    render_async(a, 5_000)
    assert eventually(fn -> assigns(a)[:editor_form]["title"] == "Fixture" end)
    a
  end

  defp title(a), do: assigns(a).editor_form["title"]

  # A's own save of "From A", and its `mutation_events` id.
  defp own_save(a) do
    BarkparkWeb.EditorPost.hook(a, "autosave", %{
      "doc" => %{"title" => "From A"},
      "_target" => ["doc", "title"]
    })

    render(a)
    own = assigns(a).editor_doc
    assert own.title == "From A"

    ev =
      Barkpark.Repo.one(from(e in "mutation_events", where: e.rev == ^own.rev, select: max(e.id)))

    assert is_integer(ev)
    {own, ev}
  end

  # B's save as its frame would carry it: event id `ev`, stamped `secs`
  # seconds from A's own save.
  defp b_frame(base, own, ev, secs, title) do
    %{
      base
      | rev: "#{base.rev}-b",
        event_id: ev,
        doc: %{
          base.doc
          | title: title,
            updated_at: DateTime.add(own.updated_at, secs, :second)
        }
    }
  end

  defp seen_title(a), do: Lifecycle.seen_doc(assigns(a)).title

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

    # W1 stamped first and committed last (it waited for W2's row lock):
    # W1 has the earlier stamp and the higher event id. The store holds W1's.
    test "#{surface}: stamp order and commit order disagree: W2's frame, then W1's: W1 stays",
         c do
      a = open(c, @surface)
      base = b0(c, a)

      send(a.pid, {:doc_updated, frame(base, 1, "From W2", at: 2)})
      assert eventually(fn -> render(a) && title(a) == "From W2" end)

      send(a.pid, {:doc_updated, frame(base, 2, "From W1", at: 1)})

      assert eventually(fn -> render(a) && title(a) == "From W1" end),
             "W1 committed last but its frame was dropped: #{inspect(title(a))}"
    end

    test "#{surface}: stamp order and commit order disagree: W1's frame, then W2's: W1 stays",
         c do
      a = open(c, @surface)
      base = b0(c, a)

      send(a.pid, {:doc_updated, frame(base, 2, "From W1", at: 1)})
      assert eventually(fn -> render(a) && title(a) == "From W1" end)

      send(a.pid, {:doc_updated, frame(base, 1, "From W2", at: 2)})
      render(a)

      assert title(a) == "From W1",
             "W2 committed first but its later stamp put #{inspect(title(a))} over W1's"
    end

    test "#{surface}: frames with no event id fall back to the stamp", c do
      a = open(c, @surface)
      base = b0(c, a)

      send(a.pid, {:doc_updated, frame(base, 2, "From B2", event: false)})
      assert eventually(fn -> render(a) && title(a) == "From B2" end)

      send(a.pid, {:doc_updated, frame(base, 1, "From B1", event: false)})
      render(a)

      assert title(a) == "From B2", "B1's older stamp put #{inspect(title(a))} back"
    end

    # task-52abb7dd314336e1: the same disagreement between B's frame and this
    # tab's own last save (`fresher/2`). B stamped first and waited for A's
    # row lock, so B committed after A: the store holds B's.
    test "#{surface}: B's frame committed after A's own save but stamped before it: B's text",
         c do
      a = open(c, @surface)
      base = b0(c, a)
      {own, ev} = own_save(a)

      send(a.pid, {:doc_updated, b_frame(base, own, ev + 1, -1, "From B late")})
      render(a)

      assert title(a) == "From B late",
             "B committed last but A's own save put #{inspect(title(a))} over it"

      assert seen_title(a) == "From B late"
    end

    # The mirror: A stamped first and committed last.
    test "#{surface}: B's frame committed before A's own save but stamped after it: A's text",
         c do
      a = open(c, @surface)
      base = b0(c, a)
      {own, ev} = own_save(a)

      send(a.pid, {:doc_updated, b_frame(base, own, ev - 1, 1, "From B early")})
      render(a)

      assert title(a) == "From A",
             "A committed last but B's later stamp put #{inspect(title(a))} over it"

      assert seen_title(a) == "From A"
    end

    test "#{surface}: control: B's frame with no event id, stamped before A's own save: A's text",
         c do
      a = open(c, @surface)
      base = b0(c, a)
      {own, _ev} = own_save(a)

      send(a.pid, {:doc_updated, b_frame(base, own, nil, -1, "From B stale")})
      render(a)

      assert title(a) == "From A", "B's older stamp put #{inspect(title(a))} over A's save"
    end
  end
end
