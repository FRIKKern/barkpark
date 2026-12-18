defmodule BarkparkWeb.Studio.DeskBulkSelectTest do
  @moduledoc """
  B03 and B07 on the desk, as the TanStack Studio's (barkpark-studio
  `e2e/journeys/bulk.spec.ts`, `unpublish-guard.spec.ts:43`,
  `big-list.spec.ts:128`): a list's "List options" starts selecting, each row
  has a tick, the `region` "Bulk actions" says how many are ticked and
  publishes or unpublishes them, an unpublish asks first, and one summary
  says what happened.

  What is written is the point: only the ticked documents, of the list's own
  type, in the socket's dataset, and an unpublish only after its dialog.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy
  alias BarkparkWeb.Studio.Desk.Bulk

  @dataset "production"
  @list ~s([data-pane-index="1"])
  @bar ~s(#{@list} [role="region"][aria-label="Bulk actions"])
  @dialog ~s(#{@list} [role="dialog"][aria-modal="true"][data-desk-dialog="bulk-unpublish"])

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    note = "bs_note_#{n}"
    post = "bs_post_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => note,
          "title" => "Bulk notes",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => post,
          "title" => "Bulk posts",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "note", "title" => "Note", "type" => "reference", "to" => [note]}
          ]
        },
        @dataset
      )

    ids = for k <- 1..4, do: "bs-#{n}-#{k}"

    # All four published; the second and the third then get a draft over them,
    # the fourth too (it is never ticked).
    for {id, k} <- Enum.with_index(ids, 1) do
      {:ok, _} =
        Content.create_document(note, %{"doc_id" => id, "title" => "Note #{k}"}, @dataset)

      {:ok, _} = Content.publish_document(id, note, @dataset)
      Process.sleep(5)
    end

    for {id, k} <- Enum.with_index(ids, 1), k > 1 do
      {:ok, _} =
        Content.create_document(note, %{"doc_id" => id, "title" => "Note #{k} edited"}, @dataset)
    end

    # A post refers to the second note.
    {:ok, _} =
      Content.create_document(
        post,
        %{
          "doc_id" => "bs-post-#{n}",
          "title" => "Refers",
          "content" => %{"note" => %{"_ref" => Enum.at(ids, 1), "_type" => "reference"}}
        },
        @dataset
      )

    {:ok, _} = Content.publish_document("bs-post-#{n}", post, @dataset)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "bs-token-" <> Ecto.UUID.generate()

    {:ok, _} =
      Auth.create_token(
        raw,
        "bs",
        @dataset,
        ~w(read write admin),
        Tenancy.get_default_workspace().id
      )

    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"
    {:ok, view, _html} = live(conn, "#{base}/#{note}")
    render_async(view, 5_000)

    {:ok, view: view, note: note, ids: ids, pane: pane_id(view), conn: conn, base: base}
  end

  defp pane_id(view) do
    [_, id] = Regex.run(~r/<section[^>]* id="(desk-pane-1-[^"]+)"/, render(view))
    id
  end

  defp state(c, id) do
    {_doc, draft?, published?} = Content.fetch_doc_with_draft(c.note, id, @dataset)
    {draft?, published?}
  end

  defp select(c), do: render_click(c.view, "bulk-select", %{"pane" => c.pane, "on" => "true"})

  defp tick(c, id, range \\ false) do
    params = if range, do: %{"id" => id, "range" => "true"}, else: %{"id" => id}

    c.view
    |> element(~s(#{@list} .bulk-check input[phx-value-id="#{id}"]))
    |> render_click(params)

    render(c.view)
  end

  # Calls waiting in `pid`'s mailbox, not yet handled, whose request matches.
  defp waiting(pid, request?) do
    {:messages, queue} = Process.info(pid, :messages)

    Enum.count(queue, fn
      {:"$gen_call", _from, request} -> request?.(request)
      _other -> false
    end)
  end

  defp eventually(fun), do: Enum.any?(1..300, fn _ -> fun.() or (Process.sleep(10) && false) end)

  test "List options offers Select documents; the ticks are out of reach until it is picked", c do
    item = ~s(#{@list} .dk-list-menu [role="menuitemradio"][phx-click="bulk-select"])
    assert has_element?(c.view, ~s(#{item}[aria-checked="false"]), "Select documents")
    assert has_element?(c.view, ~s(#{@list} label.bulk-check[inert] input[type="checkbox"]))
    assert has_element?(c.view, ~s(#{@list} .bulk-check input[aria-label="Select Note 1"]))
    refute has_element?(c.view, ~s(#{@list} .list-rows[data-selecting]))
    refute has_element?(c.view, @bar)

    # "Create new" sits before "List options" from the first render (hidden
    # until the read allows it), so the read never moves the menu's button.
    assert render(c.view) =~
             ~r/class="dk-create-new[^>]*>.*?<\/button>\s*<button[^>]*class="dk-list-options/s

    c.view |> element(item) |> render_click()

    assert has_element?(c.view, ~s(#{item}[aria-checked="true"]), "Stop selecting")
    assert has_element?(c.view, ~s(#{@list} .list-rows[data-selecting]))
    refute has_element?(c.view, ~s(#{@list} label.bulk-check[inert]))
    # Nothing ticked yet: no bar.
    refute has_element?(c.view, @bar)

    c.view |> element(item) |> render_click()
    refute has_element?(c.view, ~s(#{@list} .list-rows[data-selecting]))
  end

  test "a tick counts; a Shift-click adds the rows between; Clear ends selecting", c do
    [a, _b, _c, d] = c.ids
    select(c)
    tick(c, a)

    assert has_element?(c.view, ~s(#{@bar} [role="status"]), "1 selected")

    assert has_element?(
             c.view,
             ~s(#{@list} .bulk-row[data-picked] input[phx-value-id="#{a}"][checked])
           )

    # The list reads newest first: the first note is its last row. A range
    # from it to the fourth is all four rows.
    tick(c, d, true)
    assert has_element?(c.view, ~s(#{@bar} [role="status"]), "4 selected")

    # A tick on a ticked row takes it out.
    tick(c, d)
    assert has_element?(c.view, ~s(#{@bar} [role="status"]), "3 selected")

    c.view |> element(~s(#{@bar} button), "Clear") |> render_click()
    refute has_element?(c.view, @bar)
    refute has_element?(c.view, ~s(#{@list} .list-rows[data-selecting]))
    refute has_element?(c.view, ~s(#{@list} .bulk-check input[checked]))
  end

  test "Publish selected publishes the ticked documents only, and says what it did", c do
    [a, b, c3, d] = c.ids
    select(c)
    for id <- [a, b, c3], do: tick(c, id)

    c.view |> element(~s(#{@bar} button.publish), "Publish selected") |> render_click()
    BarkparkWeb.PublishReviewTestHelpers.confirm(c.view)

    assert_push_event(
      c.view,
      "desk:bulk-toast",
      %{
        tone: "positive",
        title: "Published 2 of 3",
        description: "1 had no changes to publish."
      },
      5_000
    )

    for id <- [a, b, c3], do: assert(state(c, id) == {false, true})
    # Not ticked: its draft is still a draft.
    assert state(c, d) == {true, true}
    # A bulk action ends selecting.
    assert eventually(fn -> not has_element?(c.view, @bar) end)
    refute has_element?(c.view, ~s(#{@list} .list-rows[data-selecting]))
  end

  test "Unpublish selected asks first: the dialog names who refers; only its confirm unpublishes",
       c do
    [a, b, _c3, d] = c.ids
    select(c)
    for id <- [a, b], do: tick(c, id)

    # Who refers is read in a task; a confirm sent before it lands does nothing.
    # Sent after the click returned, the confirm raced that task, and lost
    # wherever the read is quick (every plugin off). So the page is held while
    # the click waits on it and the confirm queues behind the click: on release
    # the test client sends both back to back, before the task's first read.
    :ok = :sys.suspend(c.view.pid)

    ask =
      Task.async(fn ->
        c.view |> element(~s(#{@bar} button), "Unpublish selected") |> render_click()
      end)

    assert eventually(fn -> waiting(c.view.pid, &match?({_, :ping}, &1)) == 1 end)

    early =
      Task.async(fn ->
        render_click(c.view, "bulk-unpublish", %{"pane" => c.pane, "confirm" => "true"})
      end)

    {_ref, _topic, client} = c.view.proxy
    assert eventually(fn -> waiting(client, &match?({:render_event, _, _, _}, &1)) == 1 end)
    :ok = :sys.resume(c.view.pid)
    Task.await_many([ask, early])

    assert has_element?(c.view, ~s(#{@dialog} h2), "Unpublish 2 documents?")
    assert has_element?(c.view, ~s(#{@dialog} button[data-modal-focus]), "Cancel")
    assert state(c, a) == {false, true}
    render_async(c.view, 5_000)
    refute has_element?(c.view, ~s(#{@dialog} button[disabled]))
    # One section for the note a post refers to.
    assert has_element?(c.view, ~s(#{@dialog} section[aria-label="Referring to Note 2 edited"]))
    assert has_element?(c.view, ~s(#{@dialog} section [role="status"]), "1 document refers to")
    assert has_element?(c.view, ~s(#{@dialog} .used-in li), "Refers")
    assert has_element?(c.view, ~s(#{@dialog} button), "Disconnect references and unpublish")
    assert has_element?(c.view, ~s(#{@dialog} button.danger), "Unpublish anyway")
    # Asked, not done.
    assert state(c, a) == {false, true}

    c.view |> element(~s(#{@dialog} button[data-modal-focus])) |> render_click()
    refute has_element?(c.view, @dialog)
    assert state(c, a) == {false, true}
    assert has_element?(c.view, ~s(#{@bar} [role="status"]), "2 selected")

    c.view |> element(~s(#{@bar} button), "Unpublish selected") |> render_click()
    render_async(c.view, 5_000)
    c.view |> element(~s(#{@dialog} button.danger)) |> render_click()

    assert_push_event(c.view, "desk:bulk-toast", %{title: "Unpublished 2 of 2"}, 5_000)
    assert {_, false} = state(c, a)
    assert {_, false} = state(c, b)
    assert state(c, d) == {true, true}
    assert eventually(fn -> not has_element?(c.view, @bar) end)
  end

  test "events sent by hand write nothing they were not asked for", c do
    [a, b, _c3, d] = c.ids

    # A tick for a document the list does not hold is no tick.
    select(c)
    render_click(c.view, "bulk-publish", %{"pane" => c.pane})

    c.view
    |> element(~s(#{@list} .bulk-check input[phx-value-id="#{a}"]))
    |> render_click(%{"id" => "not-in-this-list"})

    render(c.view)
    refute has_element?(c.view, @bar)

    # A confirm with no dialog open only opens the dialog.
    tick(c, b)
    render_click(c.view, "bulk-unpublish", %{"pane" => c.pane, "confirm" => "true"})
    assert has_element?(c.view, ~s(#{@dialog} h2), "Unpublish document?")
    assert state(c, b) == {true, true}
    render_click(c.view, "bulk-unpublish-close", %{})

    # Another pane's id, or none: nothing.
    render_click(c.view, "bulk-publish", %{"pane" => "desk-pane-0-types"})
    render_click(c.view, "bulk-publish", %{})
    assert state(c, b) == {true, true}
    assert state(c, d) == {true, true}
  end

  test "a selection ends with its dataset: nothing ticked in one is written in another", c do
    [a | _] = c.ids
    other = "bsother#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => c.note,
          "title" => "Bulk notes",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        other
      )

    # The same id in the other dataset, as a draft there.
    {:ok, _} = Content.create_document(c.note, %{"doc_id" => a, "title" => "Other"}, other)

    select(c)
    tick(c, a)
    assert has_element?(c.view, ~s(#{@bar} [role="status"]), "1 selected")

    render_patch(
      c.view,
      String.replace(c.base, "/d/#{@dataset}/", "/d/#{other}/") <> "/#{c.note}"
    )

    render_async(c.view, 5_000)

    refute has_element?(c.view, @bar)
    refute has_element?(c.view, ~s(#{@list} .list-rows[data-selecting]))
    render_click(c.view, "bulk-publish", %{"pane" => c.pane})
    refute_push_event(c.view, "desk:bulk-toast", %{}, 300)

    assert {%{}, true, false} = Content.fetch_doc_with_draft(c.note, a, other)
  end

  test "a ticked document deleted meanwhile is said to have failed, not to have had no changes",
       c do
    [_a, b, c3, _d] = c.ids
    select(c)
    for id <- [b, c3], do: tick(c, id)

    {:ok, _} = Content.delete_document(c3, c.note, @dataset)

    c.view |> element(~s(#{@bar} button.publish)) |> render_click()
    BarkparkWeb.PublishReviewTestHelpers.confirm(c.view)

    assert_push_event(
      c.view,
      "desk:bulk-toast",
      %{
        tone: "critical",
        title: "Published 1 of 2",
        description: "1 failed: The document is no longer there"
      },
      5_000
    )
  end

  test "an unpublish run keeps its dialog, buttons greyed out and Cancel to hold the focus", c do
    [_a, b | _] = c.ids
    select(c)
    tick(c, b)
    c.view |> element(~s(#{@bar} button), "Unpublish selected") |> render_click()
    render_async(c.view, 5_000)

    # The answer to the confirm: the dialog is still there (the button that
    # was pressed is greyed out, Cancel is not), and the bar says it runs.
    html = c.view |> element(~s(#{@dialog} button.danger)) |> render_click()
    dialog = html |> LazyHTML.from_fragment() |> LazyHTML.query(@dialog)
    assert Enum.count(dialog) == 1
    assert Enum.count(LazyHTML.query(dialog, "button.danger[disabled]")) == 1
    assert Enum.count(LazyHTML.query(dialog, "button[data-modal-focus]:not([disabled])")) == 1

    pane = c.pane
    assert_push_event(c.view, "desk:bulk", %{pane: ^pane, active: true, running: true}, 2_000)
    assert_push_event(c.view, "desk:bulk", %{pane: ^pane, active: false, running: false}, 5_000)
    assert_push_event(c.view, "desk:bulk-toast", %{title: "Unpublished 1 of 1"}, 5_000)
    refute has_element?(c.view, @dialog)
  end

  test "the editor of a bulk-published document follows it: published, nothing left to publish",
       c do
    [_a, b | _] = c.ids
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.note};#{b}")
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)
    c = %{c | view: view, pane: pane_id(view)}
    refute has_element?(view, "[data-pane-editing] button[data-desk-publish][disabled]")

    select(c)
    tick(c, b)
    view |> element(~s(#{@bar} button.publish)) |> render_click()
    BarkparkWeb.PublishReviewTestHelpers.confirm(view)
    assert_push_event(view, "desk:bulk-toast", %{title: "Published 1 of 1"}, 5_000)

    assert eventually(fn ->
             has_element?(view, "[data-pane-editing] button[data-desk-publish][disabled]")
           end)

    refute render(view) =~ "Updated by another user"
  end

  test "the summary, in the TanStack Studio's words" do
    assert Bulk.summary(:publish, [:done, :done, :skipped]) == %{
             tone: "positive",
             title: "Published 2 of 3",
             description: "1 had no changes to publish."
           }

    assert Bulk.summary(:unpublish, [:done, :skipped]).description == "1 was not published."

    assert Bulk.summary(:unpublish, [:skipped, :skipped]) == %{
             tone: "positive",
             title: "Unpublished 0 of 2",
             description: "2 were not published."
           }

    assert Bulk.summary(:publish, [:done, {:walled, "a rule"}, {:failed, "no"}]) == %{
             tone: "critical",
             title: "Published 1 of 3",
             description: "1 blocked by the publish wall — a rule 1 failed: no"
           }

    assert Bulk.summary(:publish, [:done]).description == nil
  end
end
