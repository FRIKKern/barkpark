defmodule BarkparkWeb.Studio.StudioEditorSubscribeWindowTest do
  @moduledoc """
  task-cce8ac0a55288621: the plain Studio (not the desk) reads the open
  document (`Shared.rebuild_panes/1`) and only then subscribes to its topic
  (`Shared.subscribe_to_doc/1`, `Lifecycle.finish_handle_params/6`). B's
  save between the two sends its `{:doc_updated}` to no one.

  It still reaches A's form: the page holds the dataset's list topic before
  the read (`Shared.ensure_list_subscription/2`), the list topic hears the
  save first (`Content.Broadcast`), and `Lifecycle.document_changed/2` reads
  the open document again. This pins that path: with that rebuild taken
  out, A's editor keeps "Fixture".

  B's save is put in the window: when A's process has read the document for
  the editor, B writes it (another process) before A goes on.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "window_post_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Window posts",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    id = "window-post-#{n}"
    {:ok, _} = Content.create_document(type, %{"doc_id" => id, "title" => "Fixture"}, @dataset)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "studio-window-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "studio-window", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/#{type}"

    {:ok, conn: conn, base: base, type: type, id: id}
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  # The first read of document `id` in A's process (the editor's) is
  # followed at once by B's save, from another process, before A goes on.
  defp b_saves_after_as_read(c, a_pid) do
    test = self()
    handler = {__MODULE__, make_ref()}

    :telemetry.attach(
      handler,
      [:barkpark, :repo, :query],
      fn _, _, meta, _ ->
        if self() == a_pid and meta[:source] == "documents" and names?(meta[:params], c.id) and
             Process.get(:b_saved) == nil do
          Process.put(:b_saved, true)

          {:ok, _} =
            Task.async(fn ->
              Content.upsert_document(c.type, %{"doc_id" => c.id, "title" => "From B"}, @dataset)
            end)
            |> Task.await(5_000)

          send(test, :b_saved)
        end
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)
    handler
  end

  defp names?(params, id) when is_list(params),
    do: Enum.any?(List.flatten(params), &(&1 in [id, "drafts." <> id]))

  defp names?(_params, _id), do: false

  test "B saves between the editor's read and its subscribe: the open editor shows B's save", c do
    {:ok, a, _} = live(c.conn, c.base)
    render_async(a, 5_000)

    handler = b_saves_after_as_read(c, a.pid)
    render_patch(a, "#{c.base}/#{c.id}")
    assert_receive :b_saved, 5_000, "B's save never ran inside A's read: no test"
    :telemetry.detach(handler)

    assert eventually(fn -> assigns(a)[:editor_doc] != nil end)

    assert eventually(fn -> assigns(a).editor_form["title"] == "From B" end),
           "the open editor kept #{inspect(assigns(a).editor_form["title"])}: B's save was missed"
  end

  test "control: B saves after the editor opened: the editor takes it", c do
    {:ok, a, _} = live(c.conn, "#{c.base}/#{c.id}")
    render_async(a, 5_000)
    assert eventually(fn -> assigns(a).editor_form["title"] == "Fixture" end)

    {:ok, _} = Content.upsert_document(c.type, %{"doc_id" => c.id, "title" => "From B"}, @dataset)

    assert eventually(fn -> assigns(a).editor_form["title"] == "From B" end)
  end
end
