defmodule BarkparkWeb.Studio.TreeCodelistRemoveRaceTest.Halt do
  @moduledoc false
  # A store that refuses a save while the flag is up (a `before_save` halt).
  def lifecycle_hooks, do: %{before_save: [&__MODULE__.halt/1]}

  def halt(_doc),
    do: if(:persistent_term.get(__MODULE__, false), do: {:halt, "held"}, else: :ok)
end

defmodule BarkparkWeb.Studio.TreeCodelistRemoveRaceTest do
  @moduledoc """
  task-39426106a2913be5 (review of #27740): editor A presses Remove on a
  tree codelist while editor B's pick of a new code is on its way. A's
  Remove was handled from A's stale copy and unset the field, so B's new
  code was lost and no one was told. That held in the desk and in the old
  Studio, for a code and for a stored value that is no code.

  A Remove now reads the field from the store first. When the value at its
  path is no longer the one A's editor holds, nothing is written: B's code
  stays, and A's page draws it when B's save reaches it, as the TanStack
  Studio keeps another editor's newer value. A change elsewhere in the
  same object (a sibling key) does not stop the Remove.

  Rebuilt from #28006 (never merged) on today's main.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.Codelists
  alias Barkpark.Tenancy
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.PostIdentity
  alias BarkparkWeb.Studio.TreeCodelistRemoveRaceTest.Halt

  @dataset "production"
  @notice "Remove made no changes. Check the current code and try again."

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    list_id = "onixedit:tree-race-#{n}"

    {:ok, _} =
      Codelists.register("onixedit", list_id, %{
        issue: "1",
        name: "Tree race",
        values: [
          %{
            code: "FB",
            translations: [%{language: "eng", label: "Fiction"}],
            children:
              for(
                i <- 1..101,
                do: %{code: "FB#{i}", translations: [%{language: "eng", label: "F#{i}"}]}
              )
          }
        ]
      })

    type = "tr_book_#{n}"
    tree = %{"type" => "codelist", "codelistId" => list_id}

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Tree race",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            Map.merge(tree, %{"name" => "subject", "title" => "Subject"}),
            %{
              "name" => "meta",
              "title" => "Meta",
              "type" => "composite",
              "fields" => [
                Map.merge(tree, %{"name" => "code", "title" => "Code"}),
                %{"name" => "label", "title" => "Label", "type" => "string"}
              ]
            }
          ]
        },
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    ws_id = Tenancy.get_default_workspace().id

    conns =
      for who <- ["a", "b"] do
        raw = "tree-race-#{who}-" <> Ecto.UUID.generate()

        {:ok, _} =
          Auth.create_token(raw, "tree-race-#{who}", @dataset, ~w(read write admin), ws_id)

        Plug.Test.init_test_session(Phoenix.ConnTest.build_conn(), %{"api_token" => raw})
      end

    _ = conn

    {:ok, conns: conns, root: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio", type: type}
  end

  defp doc!(c, content) do
    id = "tr-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.create_document(
        c.type,
        %{"doc_id" => id, "title" => "Book", "content" => content},
        @dataset
      )

    id
  end

  defp open(conn, c, :desk, id) do
    {:ok, view, _} = live(conn, "#{c.root}/_desk/#{c.type};#{id}")
    render_async(view, 5_000)
    assert has_element?(view, "[data-pane-editing] #editor-form")
    view
  end

  defp open(conn, c, :studio, id) do
    {:ok, view, _} = live(conn, "#{c.root}/#{c.type}/#{id}")
    assert has_element?(view, "#editor-form")
    view
  end

  defp stored(c, id) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, id, @dataset)
    doc.content || %{}
  end

  defp mark(c, id), do: %{PostIdentity.key() => PostIdentity.value(@dataset, c.type, id)}

  # The tree's pick (and its Remove, "") reaches the page as this message.
  defp pick_msg(c, id, name, code),
    do: {:tree_codelist_pick, %{name: name, value: code, press: mark(c, id)}}

  # A's Remove is queued in A's process before B's pick lands; A handles it
  # after, from a copy that has not seen B's code.
  defp race(c, id, surface, name, b_write) do
    [ca, cb] = c.conns
    a = open(ca, c, surface, id)
    b = open(cb, c, surface, id)

    :sys.suspend(a.pid)
    send(a.pid, pick_msg(c, id, name, ""))
    b_write.(b)
    render(b)
    :sys.resume(a.pid)
    render(a)
    a
  end

  defp b_pick(c, id, name, code), do: fn b -> send(b.pid, pick_msg(c, id, name, code)) end

  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: A's Remove that has not seen B's new code leaves B's code", c do
      id = doc!(c, %{"subject" => "FB2"})
      a = race(c, id, @surface, "doc[subject]", b_pick(c, id, "doc[subject]", "FB1"))
      assert stored(c, id)["subject"] == "FB1"
      assert has_element?(a, ".flash-info, #dk-flash [data-kind=info]", @notice)
    end

    test "#{surface}: Remove on an already empty field reports that nothing changed", c do
      id = doc!(c, %{})
      [ca, _] = c.conns
      a = open(ca, c, @surface, id)
      {before, _, _} = Content.fetch_doc_with_draft(c.type, id, @dataset)
      send(a.pid, pick_msg(c, id, "doc[subject]", ""))
      render(a)

      assert {^before, _, _} = Content.fetch_doc_with_draft(c.type, id, @dataset)
      assert has_element?(a, ".flash-info, #dk-flash [data-kind=info]", @notice)
    end

    test "#{surface}: the same over a stored value that is no code", c do
      id = doc!(c, %{"subject" => 7})
      race(c, id, @surface, "doc[subject]", b_pick(c, id, "doc[subject]", "FB1"))
      assert stored(c, id)["subject"] == "FB1"
    end

    test "#{surface}: nested, A's Remove of meta.code leaves B's new code", c do
      id = doc!(c, %{"meta" => %{"code" => "FB2", "label" => "x"}})
      race(c, id, @surface, "doc[meta].code", b_pick(c, id, "doc[meta].code", "FB3"))
      assert stored(c, id)["meta"] == %{"code" => "FB3", "label" => "x"}
    end

    # A's own pick the store refused stays in A's buffer ("Not saved"). It is
    # A's, not another editor's change, so A's Remove still clears the field
    # (#32833 review): the check compares the store with the newest row A's
    # tab has seen, not with A's unsaved buffer.
    test "#{surface}: after A's own refused pick, A's Remove still clears the field", c do
      prior = Barkpark.PluginEnv.capture()
      Barkpark.PluginEnv.put!([Halt])

      on_exit(fn ->
        Barkpark.PluginEnv.restore(prior)
        :persistent_term.erase(Halt)
      end)

      id = doc!(c, %{"subject" => "FB2"})
      [ca, _] = c.conns
      a = open(ca, c, @surface, id)

      :persistent_term.put(Halt, true)
      send(a.pid, pick_msg(c, id, "doc[subject]", "FB5"))
      render(a)
      assert stored(c, id)["subject"] == "FB2"
      :persistent_term.erase(Halt)

      form = if @surface == :desk, do: "[data-pane-editing] #editor-form", else: "#editor-form"
      remove = form <> ~s( [data-field-name="subject"] [data-test-id="tree-codelist-remove"])
      EditorPost.press_on(a, element(a, remove))
      render(a)
      assert stored(c, id)["subject"] in [nil, ""]
    end
  end

  for {surface, form, left} <- [
        {:desk, "[data-pane-editing] #editor-form", %{"label" => "fromB"}},
        # The old Studio stores "" at a nested path, as it did.
        {:studio, "#editor-form", %{"code" => "", "label" => "fromB"}}
      ] do
    @surface surface
    @form_sel form
    @left left

    test "#{surface}: B's edit of a sibling key does not stop A's Remove, and stays", c do
      id = doc!(c, %{"meta" => %{"code" => "FB2", "label" => "x"}})

      # A nested input's name is dotted and arrives whole.
      race(c, id, @surface, "doc[meta].code", fn b ->
        b
        |> element(@form_sel)
        |> render_change(%{"doc[meta].label" => "fromB", "_target" => ["doc[meta].label"]})

        assert stored(c, id)["meta"] == %{"code" => "FB2", "label" => "fromB"}
      end)

      assert stored(c, id)["meta"] == @left
    end
  end

  # task-ddc9b1c2092da1cf: B's broadcast has reached A's process but not
  # A's browser, which still draws FB2. A's Remove press carries the code
  # the page drew (`was`), and the store is compared with that: FB1 stays.
  # A fresh press, from a page that drew FB1, removes it.
  for {surface, form} <- [desk: "[data-pane-editing] #editor-form", studio: "#editor-form"] do
    @surface surface
    @remove form <> ~s( [data-field-name="subject"] [data-test-id="tree-codelist-remove"])

    test "#{surface}: a Remove pressed on a page still drawing FB2 leaves B's FB1", c do
      id = doc!(c, %{"subject" => "FB2"})
      [ca, cb] = c.conns
      a = open(ca, c, @surface, id)
      b = open(cb, c, @surface, id)

      send(b.pid, pick_msg(c, id, "doc[subject]", "FB1"))
      render(b)
      assert stored(c, id)["subject"] == "FB1"
      # A's process takes B's broadcast; A's browser has not drawn it.
      render(a)

      render_click(element(a, @remove), Map.put(mark(c, id), "was", "FB2"))
      render(a)
      assert stored(c, id)["subject"] == "FB1"
      assert has_element?(a, ".flash-info, #dk-flash [data-kind=info]", @notice)
      refute has_element?(b, ".flash-info, #dk-flash [data-kind=info]", @notice)
    end

    test "#{surface}: a Remove pressed on a page drawing FB1 removes it", c do
      id = doc!(c, %{"subject" => "FB2"})
      [ca, cb] = c.conns
      a = open(ca, c, @surface, id)
      b = open(cb, c, @surface, id)

      send(b.pid, pick_msg(c, id, "doc[subject]", "FB1"))
      render(b)
      # The Remove A's page draws now carries FB1.
      assert render(element(a, @remove)) =~ ~s(&quot;was&quot;:&quot;FB1&quot;)

      EditorPost.press_on(a, element(a, @remove))
      render(a)
      assert stored(c, id)["subject"] in [nil, ""]
      refute has_element?(a, ".flash-info, #dk-flash [data-kind=info]", @notice)
    end

    test "#{surface}: a Remove pressed on a page still drawing a kept 7 leaves B's FB1", c do
      id = doc!(c, %{"subject" => 7})
      [ca, cb] = c.conns
      a = open(ca, c, @surface, id)
      b = open(cb, c, @surface, id)

      send(b.pid, pick_msg(c, id, "doc[subject]", "FB1"))
      render(b)
      render(a)

      render_click(element(a, @remove), Map.put(mark(c, id), "was", nil))
      render(a)
      assert stored(c, id)["subject"] == "FB1"
    end

    test "#{surface}: a Remove pressed over a stored value that is no code removes it", c do
      id = doc!(c, %{"subject" => 7})
      [ca, _] = c.conns
      a = open(ca, c, @surface, id)

      EditorPost.press_on(a, element(a, @remove))
      render(a)
      assert stored(c, id)["subject"] in [nil, ""]
    end
  end

  test "desk: A has seen B's pick, then Removes it: it goes", c do
    id = doc!(c, %{"subject" => "FB2"})
    [ca, cb] = c.conns
    a = open(ca, c, :desk, id)
    b = open(cb, c, :desk, id)

    send(b.pid, pick_msg(c, id, "doc[subject]", "FB1"))
    render(b)
    render(a)
    assert stored(c, id)["subject"] == "FB1"

    send(a.pid, pick_msg(c, id, "doc[subject]", ""))
    render(a)
    refute Map.has_key?(stored(c, id), "subject")
  end

  test "desk: with no race, Remove still clears the code", c do
    id = doc!(c, %{"subject" => "FB2"})
    [ca, _] = c.conns
    a = open(ca, c, :desk, id)
    send(a.pid, pick_msg(c, id, "doc[subject]", ""))
    render(a)
    refute Map.has_key?(stored(c, id), "subject")
  end
end
