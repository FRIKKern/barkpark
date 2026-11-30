defmodule BarkparkWeb.Studio.DocUpdatedOpenDocTest do
  @moduledoc """
  task-fbca0f0b3a10ba35: `Lifecycle.doc_updated/2` took any frame that
  reached the page into the open form. Only the topic said whose it was, and
  a frame of document Y can reach the editor of X: one already in the
  mailbox when the editor moved to X, or one from Y's topic, held for a read
  of Y that failed (#29518 goes back to X's topic then, after Y's frame is
  in). On main X's form took Y's title.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Repo
  alias Barkpark.Tenancy

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "open_doc_post_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Open doc posts",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    [x, y] = for k <- ~w(x y), do: "open-doc-#{k}-#{n}"

    for id <- [x, y],
        do:
          {:ok, _} =
            Content.create_document(type, %{"doc_id" => id, "title" => "T " <> id}, @dataset)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "open-doc-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "open-doc", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk/#{type}"
    [path] = Repo.query!("SHOW search_path").rows |> List.flatten()

    {:ok, conn: conn, base: base, type: type, x: x, y: y, ws_id: ws_id, path: path}
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)
  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns
  defp title(view), do: (assigns(view)[:editor_form] || %{})["title"]

  defp open(c, id) do
    {:ok, a, _} = live(c.conn, "#{c.base};#{id}")
    render_async(a, 5_000)
    assert eventually(fn -> title(a) == "T " <> id end)
    a
  end

  # B's save of `id`, as the frame its doc topic carries.
  defp b_frame(c, id, title) do
    :ok =
      Phoenix.PubSub.subscribe(Barkpark.PubSub, Content.doc_topic(id, c.type, c.ws_id, @dataset))

    {:ok, _} =
      Task.async(fn ->
        Content.upsert_document(c.type, %{"doc_id" => id, "title" => title}, @dataset)
      end)
      |> Task.await(5_000)

    assert_receive {:doc_updated, _msg} = frame, 5_000

    :ok =
      Phoenix.PubSub.unsubscribe(
        Barkpark.PubSub,
        Content.doc_topic(id, c.type, c.ws_id, @dataset)
      )

    frame
  end

  test "a frame of another document in the open editor's mailbox leaves its form", c do
    a = open(c, c.x)

    send(a.pid, b_frame(c, c.y, "Y by B"))
    render(a)

    assert title(a) == "T " <> c.x, "X's form took #{inspect(title(a))}"

    # The open document's own frame is still taken, its draft id or not.
    send(a.pid, b_frame(c, c.x, "X by B"))
    assert eventually(fn -> title(a) == "X by B" end)
  end

  # The first read of `id` in A's process runs `fun` once (B's save, then a
  # break of A's next query), before A goes on.
  defp on_a_read(a_pid, id, fun) do
    test = self()
    handler = {__MODULE__, make_ref()}

    :telemetry.attach(
      handler,
      [:barkpark, :repo, :query],
      fn _, _, meta, _ ->
        if self() == a_pid and meta[:source] == "documents" and names?(meta[:params], id) and
             Process.get(:open_doc_fired) == nil do
          Process.put(:open_doc_fired, true)
          fun.()
          send(test, :fired)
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

  test "B saves Y inside A's failed read of Y: X's form keeps X's content", c do
    a = open(c, c.x)

    handler =
      on_a_read(a.pid, c.y, fn ->
        {:ok, _} =
          Task.async(fn ->
            Content.upsert_document(c.type, %{"doc_id" => c.y, "title" => "Y by B"}, @dataset)
          end)
          |> Task.await(5_000)

        Repo.query!("SET LOCAL search_path TO nowhere_open_doc")
      end)

    render_patch(a, "#{c.base};#{c.y}")
    assert_receive :fired, 5_000, "B's save never ran inside A's read of Y: no test"
    :telemetry.detach(handler)
    failed = assigns(a)[:edit_failed]
    Repo.query!("SET LOCAL search_path TO #{c.path}")
    assert failed == true, "A's read of Y did not fail: no test"

    render(a)
    assert Content.published_id(assigns(a).editor_doc.doc_id) == c.x, "the editor holds X"
    assert title(a) == "T " <> c.x, "X's form took #{inspect(title(a))}"
  end

  # Rich text inside an object: a remote save of it is sent to the open
  # editor in place and logged (`RichTextRemote`); a top-level one remounts.
  defp rich(text), do: %{"meta" => %{"rt" => [BarkparkWeb.ObjectRichText.block("k1", text)]}}

  # task-cf41ae313bed0ef8: the rich text log too. A frame of the document
  # the editor left (X, after a switch to Y) changes neither Y's form nor
  # the change log its rich text editors read (`RichTextRemote`,
  # `editor_rt_log`).
  test "after a switch from X to Y, X's frame leaves Y's form and rich text log", c do
    type = c.type <> "_rt"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Open doc rich posts",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "meta",
              "title" => "Meta",
              "type" => "composite",
              "fields" => [%{"name" => "rt", "title" => "Rt", "type" => "richText"}]
            }
          ]
        },
        @dataset
      )

    for id <- [c.x, c.y],
        do:
          {:ok, _} =
            Content.create_document(
              type,
              %{"doc_id" => id, "title" => "T " <> id, "content" => rich("body " <> id)},
              @dataset
            )

    c = %{c | type: type, base: String.replace_suffix(c.base, c.type, type)}
    a = open(c, c.x)
    render_patch(a, "#{c.base};#{c.y}")
    assert eventually(fn -> title(a) == "T " <> c.y end), "A never opened Y: no test"

    form = assigns(a).editor_form
    log = assigns(a)[:editor_rt_log] || %{}

    send(a.pid, b_rich_frame(c, c.x, "X by B"))
    render(a)

    assert (assigns(a)[:editor_rt_log] || %{}) == log, "Y's rich text log took X's frame"
    assert assigns(a).editor_form == form, "Y's form took X's frame"

    # Control: Y's own frame is taken, its rich text logged.
    send(a.pid, b_rich_frame(c, c.y, "Y by B"))
    assert eventually(fn -> title(a) == "Y by B" end)

    assert (assigns(a)[:editor_rt_log] || %{}) != log,
           "Y's own rich text frame logged nothing: the check above proves nothing"
  end

  defp b_rich_frame(c, id, title) do
    topic = Content.doc_topic(id, c.type, c.ws_id, @dataset)
    :ok = Phoenix.PubSub.subscribe(Barkpark.PubSub, topic)

    {:ok, _} =
      Task.async(fn ->
        Content.upsert_document(
          c.type,
          %{"doc_id" => id, "title" => title, "content" => rich(title <> " body")},
          @dataset
        )
      end)
      |> Task.await(5_000)

    assert_receive {:doc_updated, _msg} = frame, 5_000
    :ok = Phoenix.PubSub.unsubscribe(Barkpark.PubSub, topic)
    frame
  end
end
