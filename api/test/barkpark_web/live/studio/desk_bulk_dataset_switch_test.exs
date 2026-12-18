defmodule BarkparkWeb.Studio.DeskBulkDatasetSwitchTest do
  @moduledoc """
  A bulk run belongs to the dataset it started in (#26760). A patch to
  another dataset ends that selection; a row then ticked in the new dataset,
  in the same pane, is a new selection. When the old run ends, it says
  nothing there and leaves that selection alone.

  The run is held mid-way by a `before_publish` hook, which runs in the run's
  own task before its transaction, so the page stays free to patch and tick.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy
  alias BarkparkWeb.Studio.Desk.Bulk
  alias BarkparkWeb.Studio.Desk.PaneComponent

  @dataset "production"
  @list ~s([data-pane-index="1"])
  @bar ~s(#{@list} [role="region"][aria-label="Bulk actions"])

  # Holds a publish of the test's own type until the test says go.
  defmodule Hold do
    @moduledoc false
    def lifecycle_hooks, do: %{before_publish: [&__MODULE__.run/1]}

    def run(%{doc: doc}) do
      type = Map.get(doc, :type) || Map.get(doc, "type")

      with {test, ^type} <- :persistent_term.get(__MODULE__, nil) do
        send(test, {:held, self()})

        receive do
          :go -> :ok
        after
          10_000 -> :ok
        end
      end

      :ok
    end

    def run(_payload), do: :ok
  end

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    note = "bds_note_#{n}"
    other = "bdsother#{n}"
    a = "bds-#{n}-a"
    a2 = "bds-#{n}-a2"
    b = "bds-#{n}-b"

    for dataset <- [@dataset, other] do
      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => note,
            "title" => "Switch notes",
            "visibility" => "public",
            "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
          },
          dataset
        )
    end

    # A draft to publish here, and a document in the other dataset.
    {:ok, _} = Content.create_document(note, %{"doc_id" => a, "title" => "Here"}, @dataset)
    {:ok, _} = Content.create_document(note, %{"doc_id" => a2, "title" => "Also"}, @dataset)
    {:ok, _} = Content.create_document(note, %{"doc_id" => b, "title" => "There"}, other)

    previous = Barkpark.PluginEnv.capture()
    Barkpark.PluginEnv.put!(Enum.map(Barkpark.Plugins.Registry.all(), & &1.module) ++ [Hold])
    :persistent_term.put(Hold, {self(), note})

    on_exit(fn ->
      :persistent_term.erase(Hold)
      Barkpark.PluginEnv.restore(previous)
    end)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "bds-token-" <> Ecto.UUID.generate()

    {:ok, _} =
      Auth.create_token(
        raw,
        "bds",
        @dataset,
        ~w(read write admin),
        Tenancy.get_default_workspace().id
      )

    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"
    {:ok, view, _html} = live(conn, "#{base}/#{note}")
    render_async(view, 5_000)

    {:ok, view: view, note: note, other: other, a: a, a2: a2, b: b, base: base}
  end

  defp pane_id(view) do
    [_, id] = Regex.run(~r/<section[^>]* id="(desk-pane-1-[^"]+)"/, render(view))
    id
  end

  defp eventually(fun), do: Enum.any?(1..300, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp tick(view, id) do
    view
    |> element(~s(#{@list} .bulk-check input[phx-value-id="#{id}"]))
    |> render_click(%{"id" => id})

    render(view)
  end

  # Publish `a`, held mid-run, in the first dataset's list.
  defp start_held_run(view, a) do
    pane = pane_id(view)
    render_click(view, "bulk-select", %{"pane" => pane, "on" => "true"})
    tick(view, a)
    view |> element(~s(#{@bar} button.publish), "Publish selected") |> render_click()
    BarkparkWeb.PublishReviewTestHelpers.confirm(view)
    assert_receive {:held, run}, 5_000
    {pane, run}
  end

  defp switch_dataset(c, dataset) do
    render_patch(
      c.view,
      String.replace(c.base, "/d/#{@dataset}/", "/d/#{dataset}/") <> "/#{c.note}"
    )
  end

  # To `dataset`'s list, the same pane, once it shows `row`.
  # (`render_async/2` would wait on the held run too.)
  defp go_to(c, dataset, pane, row) do
    switch_dataset(c, dataset)
    assert eventually(fn -> has_element?(c.view, ~s(#{@list} input[phx-value-id="#{row}"])) end)
    assert pane_id(c.view) == pane
  end

  # A fresh selection: `row` ticked, and nothing else.
  defp tick_fresh(view, pane, row) do
    refute has_element?(view, @bar)
    render_click(view, "bulk-select", %{"pane" => pane, "on" => "true"})
    tick(view, row)
    assert has_element?(view, ~s(#{@bar} [role="status"]), "1 selected")
  end

  # The held run ends; the fresh selection is still there, and no word of it.
  defp end_run_and_keep(view, run, row) do
    send(run, :go)
    render_async(view, 5_000)

    assert has_element?(view, ~s(#{@bar} [role="status"]), "1 selected")

    assert has_element?(
             view,
             ~s(#{@list} .bulk-row[data-picked] input[phx-value-id="#{row}"][checked])
           )

    refute_push_event(view, "desk:bulk-toast", %{title: "Published 1 of 1"}, 300)
  end

  # Exercise a completion that passed the run-ref check. A normal patch
  # drops the selection first and would hide a missing editor identity check.
  defp complete_publish(c, dataset, type) do
    base = String.replace(c.base, "/d/#{@dataset}/", "/d/#{dataset}/")
    render_patch(c.view, "#{base}/#{c.note};#{c.a}")
    render_async(c.view, 5_000)
    socket = :sys.get_state(c.view.pid).socket
    assert socket.assigns.editing == {dataset, c.note, c.a}
    assert socket.assigns.editor_form["title"] == "Here"

    pane = pane_id(c.view)
    ref = make_ref()
    {_, tenant} = socket.assigns.desk_bulk_scope
    scope = {@dataset, tenant}
    run = %{scope: scope, type: type, running: %{ref: ref}}

    socket =
      Phoenix.Component.assign(socket,
        desk_bulk_scope: scope,
        desk_bulk: %{pane => run},
        editor_form: Map.put(socket.assigns.editor_form, "title", "Before reload")
      )

    result = {:ok, {:publish, [:done], [c.a]}}
    {:noreply, socket} = Bulk.handle_async({:run, pane, ref}, result, socket)
    assert socket.assigns.desk_bulk == %{}
    socket.assigns.editor_form["title"]
  end

  test "a publish leaves the same id open in another dataset untouched", c do
    {:ok, _} = Content.create_document(c.note, %{"doc_id" => c.a, "title" => "Here"}, c.other)
    assert complete_publish(c, c.other, c.note) == "Before reload"
  end

  test "a publish leaves the same id open under another type untouched", c do
    assert complete_publish(c, @dataset, "other_type") == "Before reload"
  end

  test "a publish reloads the matching clean editor", c do
    assert complete_publish(c, @dataset, c.note) == "Here"
  end

  test "a tick while the next dataset loads cannot select an old row", c do
    test = self()
    other = c.other
    note = c.note

    on_exit(fn -> Application.delete_env(:barkpark, PaneComponent) end)

    Application.put_env(:barkpark, PaneComponent,
      reader: fn pane, node, dataset, scope, title ->
        if dataset == other and match?(%{kind: :list, type: ^note}, pane) do
          send(test, {:reading, self()})

          receive do
            :release -> :ok
          after
            5_000 -> raise "list read was never released"
          end
        end

        PaneComponent.read(pane, node, dataset, scope, title)
      end
    )

    switch_dataset(c, other)
    assert_receive {:reading, reader}, 5_000

    try do
      tick(c.view, c.a)
      refute has_element?(c.view, @bar)
    after
      send(reader, :release)
    end

    render_async(c.view, 5_000)
    tick_fresh(c.view, pane_id(c.view), c.b)
  end

  test "a run that ends after a dataset switch leaves the new dataset's selection alone", c do
    {pane, run} = start_held_run(c.view, c.a)

    go_to(c, c.other, pane, c.b)
    tick_fresh(c.view, pane, c.b)
    end_run_and_keep(c.view, run, c.b)

    # It did its work in its own dataset.
    assert {_doc, false, true} = Content.fetch_doc_with_draft(c.note, c.a, @dataset)
  end

  test "a run that ends after a switch away and back leaves the fresh selection alone", c do
    {pane, run} = start_held_run(c.view, c.a)

    # Away and back: the old selection ended; a fresh one in the same dataset.
    go_to(c, c.other, pane, c.b)
    go_to(c, @dataset, pane, c.a2)
    tick_fresh(c.view, pane, c.a2)
    end_run_and_keep(c.view, run, c.a2)

    assert {_doc, false, true} = Content.fetch_doc_with_draft(c.note, c.a, @dataset)
  end
end
