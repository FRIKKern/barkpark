defmodule BarkparkWeb.Studio.StudioBetaBlockFieldOwnSaveTest do
  @moduledoc """
  An ordinary document edited in blocks (Beta). The page keeps one version for all its
  blocks and moves it on when it hears of its own saves. Every way a block that is a
  field saves by itself must therefore be told to the page: a person alone is never told
  that the document changed elsewhere.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Content

  @dataset "production"
  @type_name "beta-own-save"
  @doc_id "fields-and-text"

  setup %{conn: conn} do
    {:ok, _} =
      Content.Codelists.register("onixedit", "onixedit:thema", %{
        issue: "73",
        name: "Subjects",
        values: [
          %{
            code: "F",
            translations: [%{language: "eng", label: "Fiction"}],
            children: [%{code: "FB", translations: [%{language: "eng", label: "General"}]}]
          }
        ]
      })

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Beta own saves",
          "fields" => [%{"name" => "body", "title" => "Body", "type" => "richText"}]
        },
        @dataset
      )

    list = %{
      "type" => "codelist",
      "plugin" => "onixedit",
      "codelistId" => "onixedit:thema",
      "version" => 73,
      "value" => "F"
    }

    blocks = [
      paragraph("p1", "One"),
      Map.merge(list, %{"id" => "tree", "label" => "Tree", "variant" => "tree"}),
      Map.merge(list, %{"id" => "flat", "label" => "Flat", "variant" => "flat"})
    ]

    {:ok, doc} =
      Content.create_document(
        @type_name,
        %{"doc_id" => @doc_id, "content" => %{"body" => %{"blocks" => blocks}}},
        @dataset
      )

    {:ok, view, _} = live(conn, scoped_studio("/d/#{@dataset}/studio/#{@type_name}/#{@doc_id}"))
    view |> element(~s([data-test-id="editor-mode-beta"])) |> render_click()
    assert has_element?(view, ~s([data-test-id="studio-doc-beta-shell"]))
    %{view: view, rev: doc.rev}
  end

  test "a choice in a flat list, then text", %{view: view, rev: rev} do
    request = Ecto.UUID.generate()

    view
    |> element(~s([data-block-id="flat"] form))
    |> render_hook("inner-flush", %{
      "request_id" => request,
      "if_rev" => rev,
      "values" => %{"value" => "FB"}
    })

    assert_push_event(
      view,
      "bp:paper-field-save-result",
      %{saved: true, request_id: ^request, rev: now},
      5_000
    )

    assert stored("flat")["value"] == "FB"
    save(view, now, "One more")
    assert stored("p1") == paragraph("p1", "One more")
  end

  test "a choice in a tree list, then text", %{view: view} do
    choose(view, "FB")
    save(view, told(view), "One more")
    assert stored("p1") == paragraph("p1", "One more")
    assert stored("tree")["value"] == "FB"
  end

  test "text, a choice in a tree list, and text again", %{view: view, rev: rev} do
    now = save(view, rev, "First")
    choose(view, "FB")
    known = told(view)
    assert known != now
    save(view, known, "Second")
    assert stored("p1") == paragraph("p1", "Second")
  end

  test "somebody else writes after my choice: my next words are a conflict", %{view: view} do
    choose(view, "FB")
    known = told(view)
    theirs("Theirs")

    assert %{saved: false, conflict: true} = send_text(view, known, "Mine")
    assert stored("p1") == paragraph("p1", "Theirs")
  end

  # The version comes with the blocks that are in it: the text itself, not only the number.
  test "the page is told the version with the blocks that are in it", %{view: view, rev: rev} do
    save(view, rev, "First")
    choose(view, "FB")
    known = told(view)

    assert sent(view, "p1", known)["content"] == paragraph("p1", "First")["content"]
    assert sent(view, "tree", known)["value"] == "FB"
  end

  test "somebody else saves right after my choice: their words come with the version", %{
    view: view
  } do
    right_after_the_next_save(view, fn -> theirs("Theirs") end)
    choose(view, "FB")
    assert_received :done
    known = told(view)

    {:ok, copy} = Content.get_revision_by_rev(known, @dataset, [])
    in_it = Enum.find(copy.content["blocks"], &(&1["id"] == "p1"))
    assert sent(view, "p1", known)["content"] == in_it["content"]
    assert in_it == paragraph("p1", "Theirs")
  end

  # Typed before the choice, sent after it, from the version before it.
  test "words that were on their way when I chose: a conflict, and nothing is lost", %{
    view: view,
    rev: rev
  } do
    choose(view, "FB")

    assert %{saved: false, conflict: true, current_rev: now} = send_text(view, rev, "On its way")
    assert stored("p1") == paragraph("p1", "One")

    save(view, now, "On its way")
    assert stored("p1") == paragraph("p1", "On its way")
    assert stored("tree")["value"] == "FB"
  end

  defp choose(view, code) do
    row = ~s([data-block-id="tree"] button[phx-click="tree_node_toggle"][phx-value-code="F"])
    view |> element(row) |> render_click()

    view
    |> element(
      ~s([data-block-id="tree"] button[phx-click="tree_node_select"][phx-value-code="#{code}"])
    )
    |> render_click()

    render(view)
    assert stored("tree")["value"] == code
  end

  # The version the page is told of, outside the answers to its own requests.
  defp told(view) do
    assert_push_event(view, "bp:document-revision", %{rev: rev, document_key: key}, 5_000)
    assert key == "#{@dataset}:#{@type_name}:#{@doc_id}"
    rev
  end

  # The block the page was sent with this version.
  defp sent(view, id, rev) do
    {ref, _topic, _pid} = view.proxy
    assert_received {^ref, {:push_event, "bp:block-update", %{block_id: ^id, rev: ^rev} = sent}}
    sent.block
  end

  # Runs `fun` once in the page's process, at its first query after its next save of a
  # document is committed.
  defp right_after_the_next_save(view, fun) do
    {me, page} = {self(), view.pid}
    id = "right-after-#{System.unique_integer([:positive])}"
    on_exit(fn -> :telemetry.detach(id) end)

    :telemetry.attach(
      id,
      [:barkpark, :repo, :query],
      fn _event, _measures, meta, _config ->
        cond do
          self() != page or Process.get(id) == :done ->
            :ok

          Process.get(id) == :saved and not Barkpark.Repo.in_transaction?() ->
            Process.put(id, :done)
            fun.()
            send(me, :done)

          meta[:source] == "documents" and meta.query =~ ~r/^(INSERT|UPDATE)/ ->
            Process.put(id, :saved)

          true ->
            :ok
        end
      end,
      nil
    )
  end

  defp save(view, rev, text) do
    assert %{saved: true, rev: now} = send_text(view, rev, text)
    now
  end

  defp send_text(view, rev, text) do
    request = Ecto.UUID.generate()

    render_hook(view, "paper-op", %{
      "request_id" => request,
      "if_rev" => rev,
      "op" => "patch-block",
      "id" => "p1",
      "patch" => Map.take(paragraph("p1", text), ["content"])
    })

    assert_reply(view, %{request_id: ^request} = reply, 5_000)
    reply
  end

  defp theirs(text) do
    op = %{
      "op" => "patch-block",
      "id" => "p1",
      "patch" => Map.take(paragraph("p1", text), ["content"])
    }

    {:ok, _} =
      Content.apply_document_block_op(Content.draft_id(@doc_id), @type_name, op, @dataset)
  end

  defp stored(id) do
    {:ok, doc} = Content.get_document(Content.draft_id(@doc_id), @type_name, @dataset)
    Enum.find(doc.content["blocks"], &(&1["id"] == id))
  end

  defp paragraph(id, text),
    do: %{"id" => id, "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}
end
