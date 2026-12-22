defmodule BarkparkWeb.Studio.OthersSavedTest do
  @moduledoc """
  The line that says that somebody else has saved the open document
  (`StudioLive.OthersSaved`): when the server draws it, what it says of this
  page's own words, and that Reload asks before they are lost and then opens the
  page anew. When the page shows it is in `others_saved_browser_test.exs`.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Content.CallerContext

  @moduletag :studio_live
  @words "Someone else has saved this document. Copy your text, then reload before you write on."
  @line "[data-others-saved].is-on"

  setup %{conn: conn}, do: setup_doc(conn)

  # Another person's token, in the same workspace.
  defp other do
    raw = "others-saved-" <> Ecto.UUID.generate()
    workspace = Tenancy.get_default_workspace().id
    {:ok, token} = Auth.create_token(raw, "other", "production", ~w(read write admin), workspace)
    {raw, CallerContext.from_token(token, workspace_id: workspace)}
  end

  defp save(c, label, opts) do
    attrs = %{
      "doc_id" => "drafts." <> c.id,
      "title" => "T0",
      "content" => put_in(stored(c), ["meta", "label"], label)
    }

    {:ok, _} = Content.upsert_document(c.type, attrs, "production", opts)
  end

  defp label(view, label),
    do: assert(eventually(fn -> form(view)["meta"]["label"] == label end), "the save never came")

  defp type_label(view, label),
    do: send_post(view, "doc[meta].label", %{"doc[meta].label" => label})

  for surface <- [:studio, :desk] do
    @surface surface

    test "#{surface}: another person's save is said below the form", c do
      c = %{c | surface: @surface}
      {raw, _} = other()
      a = open(c)
      refute render(a) =~ @words

      b = open(%{c | conn: Plug.Test.init_test_session(build_conn(), %{"api_token" => raw})})
      type_label(b, "from B")
      label(a, "from B")

      assert has_element?(a, ".editor-panel > #{@line}")
      assert has_element?(a, "[data-others-saved-words]", @words)
      # Nothing here is unsaved: the page shows it once a box is in use.
      refute has_element?(a, "#{@line}[data-must]")
      assert has_element?(a, "[data-others-saved-copy]", "Copy my text")
      # The form says nothing, as before.
      refute render(a) =~ "Updated by another user"
      # B's own save is not another's on B's page.
      refute render(b) =~ @words

      # A new save is news to the page, for a line that was closed.
      news = attr(a, "data-news")
      Process.sleep(5)
      type_label(b, "from B again")
      label(a, "from B again")
      assert attr(a, "data-news") != news
    end

    test "#{surface}: a save by the API is said, one by nobody or by this person is not", c do
      c = %{c | surface: @surface}
      a = open(c)

      same = open(c)
      type_label(same, "my other tab")
      label(a, "my other tab")
      refute render(a) =~ @words

      save(c, "a job", [])
      label(a, "a job")
      refute render(a) =~ @words

      {_, api} = other()
      save(c, "an agent", caller_context: api)
      label(a, "an agent")
      assert has_element?(a, "[data-others-saved-words]", @words)
    end

    test "#{surface}: gone when the document is opened again", c do
      c = %{c | surface: @surface}
      a = open(c)
      {_, api} = other()
      save(c, "an agent", caller_context: api)
      label(a, "an agent")
      assert render(a) =~ @words

      path = fn id ->
        if @surface == :desk,
          do: "#{c.root}/_desk/#{c.type};#{id}",
          else: "#{c.root}/#{c.type}/#{id}"
      end

      render_patch(a, path.(c.id <> "-link"))

      assert eventually(fn ->
               :sys.get_state(a.pid).socket.assigns.editor_doc.doc_id =~ "-link"
             end)

      refute render(a) =~ @words

      render_patch(a, path.(c.id))
      assert eventually(fn -> form(a)["meta"]["label"] == "an agent" end)
      refute render(a) =~ @words
    end

    test "#{surface}: the conflict box says it, and the line is quiet for five minutes after",
         c do
      c = %{c | surface: @surface}
      {_, api} = other()

      # The other saves quietly first, or not, before both have changed the title.
      for quiet? <- [false, true] do
        {:ok, _} = title(c, "T0", [])
        a = open(c)

        if quiet? do
          save(c, "quiet", caller_context: api)
          label(a, "quiet")
          assert has_element?(a, @line)
        end

        unsaved_title(a)
        {:ok, _} = title(c, "B's title", caller_context: api)
        assert eventually(fn -> has_element?(a, "[data-test-id=doc-conflict-banner]") end)
        refute has_element?(a, @line)

        render_hook(a, "reload-remote-doc", %{})
        refute has_element?(a, "[data-test-id=doc-conflict-banner]")
        refute has_element?(a, @line)

        save(c, "after #{quiet?}", caller_context: api)
        label(a, "after #{quiet?}")
        refute has_element?(a, @line)

        change(a, fn assigns ->
          update_in(assigns.editor_others_saved.told, &(&1 - 5 * 60_000))
        end)

        refute has_element?(a, @line)
        save(c, "later #{quiet?}", caller_context: api)
        label(a, "later #{quiet?}")
        assert has_element?(a, @line)
      end
    end

    test "#{surface}: Reload opens the same address anew", c do
      c = %{c | surface: @surface}
      a = open(c)
      {_, api} = other()
      save(c, "an agent", caller_context: api)
      label(a, "an agent")

      {:error, {:live_redirect, %{to: to}}} = reload(a)
      assert to == address(c)

      {:ok, again, _} = live(c.conn, to)
      render_async(again, 5_000)
      assert eventually(fn -> has_element?(again, "#editor-form") end)
      assert form(again)["meta"]["label"] == "an agent"
      refute has_element?(again, @line)
    end

    test "#{surface}: Reload asks once when something here is not saved", c do
      c = %{c | surface: @surface}
      a = open(c)
      {_, api} = other()
      save(c, "an agent", caller_context: api)
      label(a, "an agent")

      # The store refuses a title this long.
      long = String.duplicate("x", 300)
      send_post(a, "doc[title]", %{"doc" => %{"title" => long}})
      assert form(a)["title"] == long
      assert has_element?(a, ~s(#{@line}[data-must*="title"]))
      assert has_element?(a, "[data-others-saved-words]", @words)

      # Not with the second press of a double click, nor with a forged answer.
      render_hook(a, "others-saved-reload", %{"sure" => true})
      reload(a)
      reload(a)
      assert has_element?(a, "[data-others-saved-words]", "is not saved")
      assert has_element?(a, "[data-others-saved-reload]", "Reload anyway")
      assert form(a)["title"] == long

      # The cross takes the question back.
      a |> element("[data-others-saved-close]") |> render_click()
      assert has_element?(a, "[data-others-saved-words]", @words)

      reload(a)
      Process.sleep(750)
      assert {:error, {:live_redirect, %{to: to}}} = reload(a)
      assert to == address(c)
    end
  end

  test "studio: a document closed to its list and opened again says nothing of before", c do
    c = %{c | surface: :studio}
    a = open(c)
    {_, api} = other()
    save(c, "while it is open", caller_context: api)
    label(a, "while it is open")
    assert has_element?(a, @line)

    render_patch(a, "#{c.root}/#{c.type}")
    assert eventually(fn -> not has_element?(a, "#editor-form") end)
    render_patch(a, "#{c.root}/#{c.type}/#{c.id}")
    assert eventually(fn -> has_element?(a, "#editor-form") end)
    refute has_element?(a, @line)
  end

  test "desk: a document closed to its list and opened again says nothing of before", c do
    a = open(c)
    {_, api} = other()
    list = "#{c.root}/_desk/#{c.type}"
    save(c, "while it is open", caller_context: api)
    label(a, "while it is open")
    assert has_element?(a, @line)

    render_patch(a, list)
    assert eventually(fn -> not has_element?(a, "#editor-form") end)
    # The desk still hears of the document.
    save(c, "while it is closed", caller_context: api)

    assert eventually(fn -> form(a)["meta"]["label"] == "while it is closed" end)

    render_patch(a, "#{list};#{c.id}")
    assert eventually(fn -> has_element?(a, "#editor-form") end)
    refute has_element?(a, @line)

    save(c, "after it is opened", caller_context: api)
    label(a, "after it is opened")
    assert has_element?(a, @line)
  end

  defp address(%{surface: :desk} = c), do: "#{c.root}/_desk/#{c.type};#{c.id}"
  defp address(c), do: "#{c.root}/#{c.type}/#{c.id}"

  defp reload(view), do: view |> element("[data-others-saved-reload]") |> render_click()

  defp attr(view, name) do
    [value] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(@line)
      |> LazyHTML.attribute(name)

    value
  end

  defp title(c, title, opts) do
    attrs = %{"doc_id" => "drafts." <> c.id, "title" => title, "content" => stored(c)}
    Content.upsert_document(c.type, attrs, "production", opts)
  end

  # A word of this page's that is not stored yet.
  defp unsaved_title(view) do
    change(view, fn assigns ->
      %{
        assigns
        | editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["title"]),
          editor_form: Map.put(assigns.editor_form, "title", "A's title")
      }
    end)
  end

  defp change(view, fun) do
    :sys.replace_state(view.pid, fn state ->
      assigns = %{fun.(state.socket.assigns) | __changed__: %{}}
      put_in(state.socket.assigns, assigns)
    end)
  end
end
