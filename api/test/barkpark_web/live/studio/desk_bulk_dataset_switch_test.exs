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

    {:ok, view: view, note: note, other: other, a: a, b: b, base: base}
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

  test "a run that ends after a dataset switch leaves the new dataset's selection alone", c do
    view = c.view
    pane = pane_id(view)

    render_click(view, "bulk-select", %{"pane" => pane, "on" => "true"})
    tick(view, c.a)
    view |> element(~s(#{@bar} button.publish), "Publish selected") |> render_click()
    assert_receive {:held, run}, 5_000

    # Mid-run: to the other dataset, the same list, and a row ticked there.
    render_patch(
      view,
      String.replace(c.base, "/d/#{@dataset}/", "/d/#{c.other}/") <> "/#{c.note}"
    )

    # `render_async/2` would wait on the held run too: wait for the rows.
    assert eventually(fn -> has_element?(view, ~s(#{@list} input[phx-value-id="#{c.b}"])) end)
    assert pane_id(view) == pane
    refute has_element?(view, @bar)

    render_click(view, "bulk-select", %{"pane" => pane, "on" => "true"})
    tick(view, c.b)
    assert has_element?(view, ~s(#{@bar} [role="status"]), "1 selected")

    # The old run ends.
    send(run, :go)
    render_async(view, 5_000)

    assert has_element?(view, ~s(#{@bar} [role="status"]), "1 selected")

    assert has_element?(
             view,
             ~s(#{@list} .bulk-row[data-picked] input[phx-value-id="#{c.b}"][checked])
           )

    refute_push_event(view, "desk:bulk-toast", %{title: "Published 1 of 1"}, 300)

    # It did its work in its own dataset.
    assert {_doc, false, true} = Content.fetch_doc_with_draft(c.note, c.a, @dataset)
  end
end
