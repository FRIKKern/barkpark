defmodule BarkparkWeb.Studio.DeskReadPageClosedTest do
  @moduledoc """
  A page of the desk is closed while a pane reads. The read's task is linked to
  the page and dies with it, and a task that dies while it holds the test's
  shared database connection takes the connection along. The browser tests load
  and close pages all the time, so their reader (`BarkparkWeb.StudioBrowserReads`)
  has to leave the test its connection. No browser is needed to see it.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Repo
  alias Barkpark.Tenancy
  alias BarkparkWeb.Studio.Desk.PaneComponent
  alias BarkparkWeb.StudioBrowserReads

  @dataset "production"
  @type_name "desk_page_closed_note"

  setup %{conn: conn} do
    StudioBrowserReads.install()

    {:ok, _schema} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Closed notes",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    n = System.unique_integer([:positive])

    for {id, title} <- [{"dpc-a-#{n}", "Alpha note"}, {"dpc-b-#{n}", "Beta note"}] do
      {:ok, _doc} =
        Content.create_document(@type_name, %{"doc_id" => id, "title" => title}, @dataset)
    end

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "desk-page-closed-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "desk-page-closed", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"

    {:ok, conn: conn, base: base, a: "dpc-a-#{n}", b: "dpc-b-#{n}"}
  end

  test "a page closed while a pane reads leaves the test its database connection",
       %{conn: conn, base: base, a: a, b: b} do
    test = self()
    # The page's test client is linked to the test and ends as the page does.
    Process.flag(:trap_exit, true)

    # Beta's read holds the connection from before the page is closed until
    # after, and asks the database once more then.
    Application.put_env(:barkpark, PaneComponent,
      reader:
        StudioBrowserReads.wrap(fn
          %{kind: :doc, id: ^b}, _node, _dataset, _scope, _title ->
            Repo.checkout(fn ->
              send(test, {:holding, self()})

              receive do
                :go -> Repo.query!("SELECT pg_sleep(0.1)")
              end
            end)

            %{title: "Beta note"}

          pane, node, dataset, scope, title ->
            PaneComponent.read(pane, node, dataset, scope, title)
        end)
    )

    on_exit(fn -> Application.delete_env(:barkpark, PaneComponent) end)

    {:ok, view, _html} = live(conn, "#{base}/#{@type_name};#{a}")
    render_async(view, 5_000)

    view
    |> element("#desk-panes")
    |> render_hook("warm", %{"href" => "#{base}/#{@type_name};#{b}"})

    assert_receive {:holding, task}, 5_000
    read = Process.monitor(task)

    # As when the browser loads another page: the socket closes, the page ends.
    GenServer.stop(view.pid, {:shutdown, :closed}, 5_000)
    send(task, :go)
    assert_receive {:DOWN, ^read, :process, ^task, _reason}, 5_000

    assert %{rows: [[1]]} = Repo.query!("SELECT 1")
  end

  test "a read still out when a test ends is over before the connection is given back" do
    test = self()

    read =
      StudioBrowserReads.wrap(fn _pane, _node, _dataset, _scope, _title ->
        send(test, :reading)
        Repo.query!("SELECT pg_sleep(0.3)")
        send(test, :read)
      end)

    reader = spawn(fn -> read.(%{kind: :list}, nil, @dataset, [], nil) end)
    assert_receive :reading, 5_000

    StudioBrowserReads.finish_reads()
    refute Process.alive?(reader)
    assert_received :read
  end

  test "a reader a test has put in place is kept, and still called" do
    Application.put_env(:barkpark, PaneComponent,
      reader: fn _pane, _node, _dataset, _scope, _title -> :of_the_test end
    )

    on_exit(fn -> Application.delete_env(:barkpark, PaneComponent) end)

    StudioBrowserReads.install()
    installed = Application.get_env(:barkpark, PaneComponent)[:reader]
    assert installed.(%{kind: :list}, nil, @dataset, [], nil) == :of_the_test
  end
end
