defmodule BarkparkWeb.Studio.StudioBlockFieldOwnSaveTest do
  @moduledoc """
  A field edited as blocks (`"editor" => "blocks"`) beside the other fields of its
  document. The canvas sends the version it was opened at, or the one its own last save
  was answered with. One person alone who also writes in another field is not told that
  the document changed elsewhere, as long as a copy of that version is stored. A change
  of the same field by somebody else always is a conflict.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Content.DraftId
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive

  @dataset "production"
  @type_name "article"

  setup %{conn: conn} do
    suffix = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "own-saves-#{suffix}", name: "Own saves"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default Project"})
    {:ok, _} = Tenancy.create_dataset(proj, %{slug: @dataset, name: @dataset})
    raw = "own-saves-" <> Ecto.UUID.generate()
    home = Tenancy.get_default_workspace()
    {:ok, token} = Auth.create_token(raw, "own", @dataset, ["read", "write", "admin"], home.id)
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, "owner")
    scope = [workspace_id: ws.id, project_id: proj.id]

    blocks_field = fn name -> %{"name" => name, "type" => "richText", "editor" => "blocks"} end

    for type <- [@type_name, "letter"] do
      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => type,
            "title" => type,
            "visibility" => "public",
            "fields" => [
              %{"name" => "title", "type" => "string"},
              %{"name" => "note", "type" => "string"},
              blocks_field.("story"),
              blocks_field.("aside")
            ]
          },
          @dataset,
          scope
        )
    end

    doc = create(@type_name, "own-saves", scope)

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     studio: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/",
     id: DraftId.published_id(doc.doc_id),
     row: doc.id,
     scope: scope}
  end

  for view <- [:desk, :classic] do
    @view view

    describe "#{view}: one person alone" do
      test "writes in another field, then in the block field", c do
        page = open(c, @view)
        rev = opened_at(page, "story")
        note(page, "b")

        assert %{saved: true} = write(page, "story", rev, "s1", "one more")
        assert stored(c)["note"] == "b"
        assert text(c, "story") == ["one more", "two"]
      end

      test "writes in the block field, in another field, and in the block field", c do
        page = open(c, @view)
        %{saved: true, rev: rev} = write(page, "story", opened_at(page, "story"), "s1", "first")
        note(page, "b")
        note(page, "c")

        assert %{saved: true} = write(page, "story", rev, "s2", "second")
        assert stored(c)["note"] == "c"
        assert text(c, "story") == ["first", "second"]
      end

      test "writes in two block fields by turns", c do
        page = open(c, @view)
        %{saved: true, rev: story} = write(page, "story", opened_at(page, "story"), "s1", "S1")
        %{saved: true, rev: aside} = write(page, "aside", opened_at(page, "aside"), "a1", "A1")
        %{saved: true} = write(page, "story", story, "s1", "S2")
        %{saved: true} = write(page, "aside", aside, "a1", "A2")

        assert text(c, "story") == ["S2", "two"]
        assert text(c, "aside") == ["A2"]
      end
    end
  end

  test "a batch that was refused, then another field, then the block field again", c do
    page = open(c, :desk)
    rev = opened_at(page, "story")
    refused = %{"op" => "append-block", "block" => %{"id" => "x", "type" => "no-such-block"}}

    assert %{saved: false} = reply = send_ops(page, "story", rev, [refused])
    refute reply[:conflict]
    note(page, "b")

    assert %{saved: true} = write(page, "story", rev, "s1", "one more")
    assert text(c, "story") == ["one more", "two"]
  end

  test "a page that joins again, with the version it had", c do
    page = open(c, :desk)
    rev = opened_at(page, "story")
    note(page, "b")
    again = open(c, :desk)

    assert %{saved: true} = write(again, "story", rev, "s1", "one more")
    assert text(c, "story") == ["one more", "two"]
  end

  test "no copy of the version the canvas knows is stored: a conflict, nothing written", c do
    # As a document written before versions were copied: its version is in no copy.
    {1, _} =
      Repo.update_all(from(d in Content.Document, where: d.id == ^c.row), set: [rev: "no-copy"])

    page = open(c, :desk)
    assert "no-copy" = rev = opened_at(page, "story")
    note(page, "b")

    assert %{saved: false, conflict: true, current_rev: now} =
             write(page, "story", rev, "s1", "mine")

    assert text(c, "story") == ["one", "two"]
    assert %{saved: true} = write(page, "story", now, "s1", "mine")
    assert text(c, "story") == ["mine", "two"]
  end

  # Each of these has the same words in the field, so only whose version it is tells.
  test "a version of another document, or none at all: a conflict, nothing written", c do
    page = open(c, :desk)

    for {what, rev} <- [
          {"another document", create(@type_name, "elsewhere", c.scope).rev},
          {"the same id in another type", create("letter", "own-saves", c.scope).rev},
          {"no version", Ecto.UUID.generate()},
          {"a NUL byte", "a" <> <<0>> <> "b"}
        ] do
      reply = write(page, "story", rev, "s1", "mine")
      assert {what, reply[:saved], reply[:conflict]} == {what, false, true}
      assert text(c, "story") == ["one", "two"]
    end

    assert %{saved: true} = write(page, "story", opened_at(page, "story"), "s1", "mine")
  end

  test "a publish that lands between reading the draft and locking it: the words are saved", c do
    page = open(c, :desk)
    rev = opened_at(page, "story")
    note(page, "b")
    socket = :sys.get_state(page.pid).socket

    once(:first_read, fn ->
      {:ok, _} = Content.publish_document(c.id, @type_name, @dataset, c.scope)
    end)

    assert {:reply, %{saved: true}, _socket} =
             StudioLive.handle_event(
               "field-block-ops",
               batch(page, "story", rev, "s1", "mine"),
               socket
             )

    assert_received :done
    assert text(c, "story") == ["mine", "two"]
    assert stored(c)["note"] == "b"
  end

  # A canvas is drawn anew when the first draft is made, a tab is changed or a page joins
  # again. It gets the version its blocks are in.
  for view <- [:desk, :classic], published? <- [false, true] do
    @view view
    @published published?

    test "#{view}, published #{published?}: they save the block field, and I save another " <>
           "field before the page hears of it",
         c do
      if @published, do: {:ok, _} = Content.publish_document(c.id, @type_name, @dataset, c.scope)
      page = open(c, @view)
      hear_nothing(page)
      theirs(c, "story", "s1", "theirs")
      note(page, "b")

      assert stored(c)["note"] == "b"
      assert text(c, "story") == ["theirs", "two"]
      assert words(drawn(page, "story")) == ["one", "two"]

      assert %{saved: false, conflict: true} =
               write(page, "story", opened_at(page, "story"), "s1", "mine")

      # After the refusal the page has read the document again, with its version.
      assert text(c, "story") == ["theirs", "two"]
      assert words(drawn(page, "story")) == ["theirs", "two"]
      assert %{saved: true} = write(page, "story", opened_at(page, "story"), "s1", "both")
    end
  end

  for view <- [:desk, :classic] do
    @view view

    test "#{view}: a canvas drawn after the page heard of their save writes on from it", c do
      page = open(c, @view)
      theirs(c, "story", "s1", "theirs")

      assert words(drawn(page, "story")) == ["theirs", "two"]
      assert %{saved: true} = write(page, "story", opened_at(page, "story"), "s2", "mine")
      assert text(c, "story") == ["theirs", "mine"]
    end
  end

  # With words in another field that are not stored, the page has their version from what
  # it heard, and does not read the document again.
  test "a page with unsaved words in another field, after their save: writes on from it", c do
    page = open(c, :desk)

    :sys.replace_state(page.pid, fn state ->
      assigns = %{editor_dirty: true, editor_unsaved_keys: MapSet.new(["note"])}
      %{state | socket: Phoenix.Component.assign(state.socket, assigns)}
    end)

    own = :sys.get_state(page.pid).socket.assigns.editor_doc.rev
    theirs(c, "story", "s1", "theirs")

    assert words(drawn(page, "story")) == ["theirs", "two"]
    assert :sys.get_state(page.pid).socket.assigns.editor_doc.rev == own
    assert %{saved: true} = write(page, "story", opened_at(page, "story"), "s2", "mine")
    assert text(c, "story") == ["theirs", "mine"]
  end

  # Text that was never edited as blocks gets a new block id each time it is read.
  test "a field that holds plain text: the words are saved", c do
    plain = create(@type_name, "plain", c.scope, %{"story" => "plain words"})
    c = %{c | id: DraftId.published_id(plain.doc_id)}
    page = open(c, :desk)
    rev = opened_at(page, "story")
    note(page, "b")
    assert stored(c)["story"] == "plain words"

    assert %{saved: true} =
             send_ops(page, "story", rev, [%{"op" => "append-block", "block" => line("n", "new")}])

    assert text(c, "story") == ["plain words", "new"]
  end

  # The draft the page was opened at is gone after a publish.
  for heard? <- [true, false] do
    @heard heard?

    test "a publish before my words, heard of by the page #{heard?}: they are saved", c do
      page = open(c, :desk)
      unless @heard, do: hear_nothing(page)
      rev = opened_at(page, "story")
      {:ok, _} = Content.publish_document(c.id, @type_name, @dataset, c.scope)

      assert %{saved: true} = write(page, "story", rev, "s1", "mine")
      assert text(c, "story") == ["mine", "two"]
      assert words(published(c)["story"]["blocks"]) == ["one", "two"]
    end

    test "their words and a publish before mine, heard of #{heard?}: a conflict", c do
      page = open(c, :desk)
      unless @heard, do: hear_nothing(page)
      rev = opened_at(page, "story")
      theirs(c, "story", "s1", "theirs")
      {:ok, _} = Content.publish_document(c.id, @type_name, @dataset, c.scope)

      assert %{saved: false, conflict: true} = write(page, "story", rev, "s1", "mine")
      assert words(published(c)["story"]["blocks"]) == ["theirs", "two"]

      assert {:error, :not_found} =
               Content.get_document(DraftId.draft_id(c.id), @type_name, @dataset, c.scope)
    end
  end

  describe "somebody else" do
    test "changes the same paragraph: a conflict, and their words stand", c do
      page = open(c, :desk)
      rev = opened_at(page, "story")
      theirs(c, "story", "s1", "theirs")

      assert %{saved: false, conflict: true, current_rev: now} =
               write(page, "story", rev, "s1", "mine")

      assert text(c, "story") == ["theirs", "two"]

      # "Keep mine" sends the same words again, from the version they were shown.
      assert %{saved: true} = write(page, "story", now, "s1", "mine")
      assert text(c, "story") == ["mine", "two"]
    end

    test "changes another paragraph of the same field: a conflict", c do
      page = open(c, :desk)
      rev = opened_at(page, "story")
      theirs(c, "story", "s2", "theirs")

      assert %{saved: false, conflict: true} = write(page, "story", rev, "s1", "mine")
      assert text(c, "story") == ["one", "theirs"]
    end

    test "changes the field between two of my own saves of other fields: a conflict", c do
      page = open(c, :desk)
      rev = opened_at(page, "story")
      note(page, "b")
      theirs(c, "story", "s1", "theirs")
      note(page, "c")

      assert %{saved: false, conflict: true} = write(page, "story", rev, "s1", "mine")
      assert text(c, "story") == ["theirs", "two"]
    end

    test "changes the field between two of my saves of it: a conflict", c do
      page = open(c, :desk)
      %{saved: true, rev: rev} = write(page, "story", opened_at(page, "story"), "s1", "first")
      theirs(c, "story", "s1", "theirs")
      note(page, "b")

      assert %{saved: false, conflict: true} = write(page, "story", rev, "s1", "mine")
      assert text(c, "story") == ["theirs", "two"]
    end

    test "changes another field: both are kept", c do
      page = open(c, :desk)
      rev = opened_at(page, "story")
      theirs(c, "aside", "a1", "theirs")

      assert %{saved: true} = write(page, "story", rev, "s1", "mine")
      assert text(c, "story") == ["mine", "two"]
      assert text(c, "aside") == ["theirs"]
    end

    test "changes the paragraph before my save is answered: my next words are a conflict", c do
      page = open(c, :desk)
      socket = :sys.get_state(page.pid).socket
      rev = socket.assigns.editor_doc.rev
      once(:my_save, fn -> theirs(c, "story", "s1", "theirs") end)

      assert {:reply, %{saved: true, rev: mine}, socket} =
               StudioLive.handle_event(
                 "field-block-ops",
                 batch(page, "story", rev, "s1", "mine"),
                 socket
               )

      assert_received :done
      assert text(c, "story") == ["theirs", "two"]

      # The message to the canvas carries my blocks, so also my version.
      assert [%{blocks: [%{"content" => [%{"value" => "mine"}]} | _], rev: ^mine}] =
               for(
                 ["bp:field-canvas-update", sent] <-
                   Phoenix.LiveView.Utils.get_push_events(socket),
                 do: sent
               )

      assert {:reply, %{saved: false, conflict: true}, _socket} =
               StudioLive.handle_event(
                 "field-block-ops",
                 batch(page, "story", mine, "s1", "more"),
                 socket
               )

      assert text(c, "story") == ["theirs", "two"]
    end

    # "Keep mine" sends the words from this version: the one the banner is about.
    test "saves once more while my save is refused: the answer has the version it lost to", c do
      page = open(c, :desk)
      socket = :sys.get_state(page.pid).socket
      rev = socket.assigns.editor_doc.rev
      {:ok, %{rev: lost_to}} = theirs(c, "story", "s1", "theirs")
      once(:refused, fn -> theirs(c, "story", "s1", "theirs again") end)

      assert {:reply, %{saved: false, conflict: true, current_rev: ^lost_to}, _socket} =
               StudioLive.handle_event(
                 "field-block-ops",
                 batch(page, "story", rev, "s1", "mine"),
                 socket
               )

      assert_received :done
      assert text(c, "story") == ["theirs again", "two"]
    end
  end

  defp open(c, view) do
    path = if view == :desk, do: "_desk/#{@type_name};#{c.id}", else: "#{@type_name}/#{c.id}"
    {:ok, page, _html} = live(c.conn, c.studio <> path)
    page
  end

  # What the page's script holds: the version in the canvas's own mark, read once.
  defp opened_at(page, field), do: mark(page, field, "data-document-rev")
  defp drawn(page, field), do: page |> mark(field, "data-canvas-blocks") |> Jason.decode!()

  defp mark(page, field, name) do
    [value] =
      page
      |> render()
      |> LazyHTML.from_document()
      |> LazyHTML.query(~s([data-test-id="field-canvas"][data-field="#{field}"]))
      |> LazyHTML.attribute(name)

    value
  end

  # The page's process takes no more messages about saves, as when they are still on
  # their way to it.
  defp hear_nothing(page) do
    :sys.replace_state(page.pid, fn state ->
      for topic <- Registry.keys(Barkpark.PubSub, self()),
          do: Phoenix.PubSub.unsubscribe(Barkpark.PubSub, topic)

      state
    end)
  end

  defp note(page, text), do: EditorPost.change(page, %{"doc" => %{"note" => text}})

  defp write(page, field, rev, id, text),
    do: send_ops(page, field, rev, batch(page, field, rev, id, text)["ops"])

  defp send_ops(page, field, rev, ops) do
    EditorPost.push(page, "field-block-ops", payload(field, rev, ops))
    {ref, _topic, _pid} = page.proxy
    assert_receive {^ref, {:reply, %{saved: _} = reply}}, 2_000
    reply
  end

  defp batch(page, field, rev, id, text) do
    content = line(id, text)["content"]
    ops = [%{"op" => "patch-block", "id" => id, "patch" => %{"content" => content}}]
    Map.merge(EditorPost.mark(page), payload(field, rev, ops))
  end

  defp payload(field, rev, ops),
    do: %{"field" => field, "request_id" => Ecto.UUID.generate(), "if_rev" => rev, "ops" => ops}

  defp theirs(c, field, id, text) do
    content = line(id, text)["content"]
    ops = [%{"op" => "patch-block", "id" => id, "patch" => %{"content" => content}}]
    {:ok, _} = Content.apply_field_block_ops(c.id, @type_name, field, ops, @dataset, c.scope)
  end

  # Runs `fun` once, in this process: after the first read of a document (`:first_read`),
  # or at the first query after the next write of one is committed (`:my_save`), or after
  # a row that was locked is let go (`:refused`).
  defp once(moment, fun) do
    me = self()
    id = "once-#{System.unique_integer([:positive])}"
    on_exit(fn -> :telemetry.detach(id) end)

    :telemetry.attach(
      id,
      [:barkpark, :repo, :query],
      fn _event, _measures, meta, _config ->
        document? = meta[:source] == "documents"

        now? =
          case moment do
            :first_read -> document? and meta.query =~ ~r/^SELECT/
            _ -> Process.get(id) == moment and not Repo.in_transaction?()
          end

        cond do
          self() != me or Process.get(id) == :done ->
            :ok

          now? ->
            Process.put(id, :done)
            fun.()
            send(me, :done)

          document? and meta.query =~ ~r/^(INSERT|UPDATE)/ ->
            Process.put(id, :my_save)

          document? and moment == :refused and meta.query =~ "FOR UPDATE" ->
            Process.put(id, :refused)

          true ->
            :ok
        end
      end,
      nil
    )
  end

  defp create(type, id, scope, fields \\ %{}) do
    {:ok, doc} =
      Content.create_document(
        type,
        Map.merge(
          %{
            "doc_id" => id,
            "title" => "One",
            "note" => "a",
            "story" => %{"blocks" => [line("s1", "one"), line("s2", "two")]},
            "aside" => %{"blocks" => [line("a1", "beside")]}
          },
          fields
        ),
        @dataset,
        scope
      )

    doc
  end

  defp stored(c) do
    {:ok, doc} = Content.get_document(DraftId.draft_id(c.id), @type_name, @dataset, c.scope)
    doc.content
  end

  defp published(c) do
    {:ok, doc} = Content.get_document(c.id, @type_name, @dataset, c.scope)
    doc.content
  end

  defp text(c, field), do: words(stored(c)[field]["blocks"])

  defp words(blocks) do
    for block <- blocks, do: Enum.map_join(block["content"], & &1["value"])
  end

  defp line(id, text),
    do: %{"id" => id, "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}
end
