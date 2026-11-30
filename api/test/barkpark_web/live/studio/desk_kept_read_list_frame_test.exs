defmodule BarkparkWeb.Studio.DeskKeptReadListFrameTest do
  @moduledoc """
  task-fee0a5e4a53d4eb2: the desk's editor opens on a read it kept (a hover's,
  `HoverRead`; a re-open's, `KeptOpens`), taken before the click subscribed
  to the document's topic. B's save that lands after the click but before
  the page runs the editor load sends its `{:doc_updated}` to no one: the
  page is not subscribed yet. Only its `{:document_changed}` arrives, after
  the load, and it re-read every stale pane but the one being edited. The
  editor stayed on the read from before B's save.

  B's save is put in that window: once A's page has handled the click's
  params (the editor load is queued, `{:desk_edit, target}`), B writes the
  document from another process before A goes on.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias Barkpark.Auth
  alias Barkpark.Content

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "kept_frame_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Kept frame posts",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    ids = for i <- 1..2, do: "kept-frame-#{i}-#{n}"

    for {id, i} <- Enum.with_index(ids, 1),
        do:
          {:ok, _} =
            Content.create_document(type, %{"doc_id" => id, "title" => "Fixture #{i}"}, @dataset)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "desk-kept-frame-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "desk-kept-frame", @dataset, ~w(read write admin), ws.id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"
    {:ok, conn: conn, base: base, type: type, ids: ids, ws_id: ws.id}
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  defp href(c, id), do: "#{c.base}/#{c.type};#{id}"

  defp open_list(c) do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.type}")

    assert eventually(fn ->
             has_element?(view, ~s([data-pane-index="1"] a[data-desk-row]))
           end)

    view
  end

  defp click(view, c, id) do
    view
    |> element(~s([data-pane-index="1"] a[data-desk-row][href="#{href(c, id)}"]))
    |> render_click()

    render(view)
  end

  defp hover(view, c, id) do
    view |> element("#desk-panes") |> render_hook("warm", %{"href" => href(c, id)})
    render_async(view, 5_000)
  end

  # When A's page has handled the params of the click on `id` (its editor
  # load queued), B saves `id` (each title in `titles`, one save each) from
  # another process before A goes on.
  defp b_saves_after_the_click(c, a_pid, id, titles) do
    test = self()
    handler = {__MODULE__, make_ref()}

    :telemetry.attach(
      handler,
      [:phoenix, :live_view, :handle_params, :stop],
      fn _, _, meta, _ ->
        if self() == a_pid and String.ends_with?(meta[:uri] || "", ";" <> id) and
             Process.get(:b_saved) == nil do
          Process.put(:b_saved, true)

          for title <- titles do
            {:ok, _} =
              Task.async(fn ->
                Content.upsert_document(c.type, %{"doc_id" => id, "title" => title}, @dataset)
              end)
              |> Task.await(5_000)
          end

          send(test, :b_saved)
        end
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)
    handler
  end

  defp opens_on_b_save(c, a, id, titles \\ ["From B"]) do
    handler = b_saves_after_the_click(c, a.pid, id, titles)
    last = List.last(titles)
    click(a, c, id)
    assert_receive :b_saved, 5_000, "B's save never ran after A's click: no test"
    :telemetry.detach(handler)

    assert eventually(fn -> assigns(a)[:editor_doc] != nil end)

    assert eventually(fn -> render(a) && assigns(a).editor_form["title"] == last end),
           "the open editor kept #{inspect(assigns(a).editor_form["title"])}: B's save was missed"
  end

  test "a hover's kept read: B saves after the click, the open editor shows B's save", c do
    [one, two] = c.ids
    a = open_list(c)
    click(a, c, one)
    hover(a, c, two)
    opens_on_b_save(c, a, two)
  end

  test "a re-open's kept read: B saves after the click, the open editor shows B's save", c do
    [one, two] = c.ids
    a = open_list(c)
    click(a, c, one)
    click(a, c, two)
    opens_on_b_save(c, a, one)
  end

  test "control: no kept read, B saves after the click: the editor takes it", c do
    [_one, two] = c.ids
    a = open_list(c)
    opens_on_b_save(c, a, two)
  end

  # The editor takes each save once: the `{:doc_updated}` that follows its
  # list frame is dropped. Two saves' frames can cross (each writer sends
  # its own), and an older save's `{:doc_updated}` that came late would put
  # the older text back over the newer.
  test "an older save's late {:doc_updated} leaves the newer save in the open editor", c do
    [one, _two] = c.ids
    {:ok, a, _} = live(c.conn, href(c, one))
    render_async(a, 5_000)
    assert eventually(fn -> assigns(a)[:editor_form]["title"] == "Fixture 1" end)

    :ok =
      Phoenix.PubSub.subscribe(
        Barkpark.PubSub,
        Barkpark.Content.Broadcast.workspace_list_topic(@dataset, c.ws_id)
      )

    save = fn title ->
      {:ok, _} =
        Task.async(fn ->
          Content.upsert_document(c.type, %{"doc_id" => one, "title" => title}, @dataset)
        end)
        |> Task.await(5_000)

      assert_receive {:document_changed, %{doc: %{title: ^title}} = msg}, 5_000
      msg
    end

    first = save.("From B1")
    _second = save.("From B2")
    assert eventually(fn -> render(a) && assigns(a).editor_form["title"] == "From B2" end)

    send(a.pid, {:doc_updated, first})
    render(a)

    assert assigns(a).editor_form["title"] == "From B2",
           "the late frame put #{inspect(assigns(a).editor_form["title"])} back"
  end

  # Both of B's saves land in the window: both {:doc_updated} go to no one,
  # both list frames come after the load, in the order B saved.
  test "two of B's saves heard only as list frames: the editor shows the later", c do
    [one, two] = c.ids
    a = open_list(c)
    click(a, c, one)
    hover(a, c, two)
    opens_on_b_save(c, a, two, ["From B1", "From B2"])
  end

  # The writer sends the list frame first, and one process's messages to
  # another keep their order; across nodes the two topics may not. Then the
  # {:doc_updated} is taken first, and its list frame after it is dropped:
  # here an older save's late list frame would put its text back.
  test "a {:doc_updated} taken before its list frame: the late list frame is dropped", c do
    [one, _two] = c.ids
    {:ok, a, _} = live(c.conn, href(c, one))
    render_async(a, 5_000)
    assert eventually(fn -> assigns(a)[:editor_form]["title"] == "Fixture 1" end)

    :ok =
      Phoenix.PubSub.subscribe(
        Barkpark.PubSub,
        Barkpark.Content.Broadcast.workspace_list_topic(@dataset, c.ws_id)
      )

    {:ok, _} =
      Task.async(fn ->
        Content.upsert_document(c.type, %{"doc_id" => one, "title" => "From B0"}, @dataset)
      end)
      |> Task.await(5_000)

    assert_receive {:document_changed, %{doc: %{title: "From B0"}} = base}, 5_000
    assert eventually(fn -> render(a) && assigns(a).editor_form["title"] == "From B0" end)

    # Two later saves of B's, as their frames would carry them.
    frame = fn n, title ->
      at = DateTime.add(base.doc.updated_at, n, :second)

      %{
        base
        | rev: "#{base.rev}-#{n}",
          event_id: nil,
          doc: %{base.doc | title: title, updated_at: at}
      }
    end

    first = frame.(1, "From B1")
    second = frame.(2, "From B2")

    send(a.pid, {:doc_updated, first})
    send(a.pid, {:doc_updated, second})
    assert eventually(fn -> render(a) && assigns(a).editor_form["title"] == "From B2" end)

    send(a.pid, {:document_changed, first})
    render(a)

    assert assigns(a).editor_form["title"] == "From B2",
           "the late list frame put #{inspect(assigns(a).editor_form["title"])} back"
  end

  # Documents are unique on (doc_id, type, dataset), and the list topic
  # carries every type: B's save of another type's document with the same
  # id is not the open document's (review of #30017, probe P1).
  test "B saves another type's document with the same id: the open editor keeps its own", c do
    [one, _two] = c.ids
    other = "other_" <> c.type

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => other,
          "title" => "Other type",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    {:ok, _} =
      Content.create_document(other, %{"doc_id" => one, "title" => "Other's own"}, @dataset)

    {:ok, a, _} = live(c.conn, href(c, one))
    render_async(a, 5_000)
    assert eventually(fn -> assigns(a)[:editor_form]["title"] == "Fixture 1" end)

    :ok =
      Phoenix.PubSub.subscribe(
        Barkpark.PubSub,
        Barkpark.Content.Broadcast.workspace_list_topic(@dataset, c.ws_id)
      )

    {:ok, _} =
      Task.async(fn ->
        Content.upsert_document(other, %{"doc_id" => one, "title" => "OTHER TYPE B"}, @dataset)
      end)
      |> Task.await(5_000)

    assert_receive {:document_changed, %{type: ^other, doc: %{title: "OTHER TYPE B"}}},
                   5_000,
                   "the other type's save sent no list frame: no test"

    render(a)
    s = assigns(a)

    assert s.editor_form["title"] == "Fixture 1",
           "another type's save went into the open editor: #{inspect(s.editor_form["title"])}"

    assert s.editor_doc.type == c.type
    assert s[:desk_list_took] == nil
  end
end
