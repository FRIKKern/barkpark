defmodule BarkparkWeb.Studio.OthersSavedTest do
  @moduledoc """
  The line that says that somebody else has saved the open document since it was
  opened (`StudioLive.OthersSaved`): when it comes, when it does not, and that it
  is said once. What the page's script does is in `others_saved_browser_test.exs`.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Content.CallerContext

  @moduletag :studio_live
  @words "Someone else has saved this document since you opened it."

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

    test "#{surface}: another person's save is said, once, below the form", c do
      c = %{c | surface: @surface}
      {raw, _} = other()
      a = open(c)
      refute render(a) =~ @words

      b = open(%{c | conn: Plug.Test.init_test_session(build_conn(), %{"api_token" => raw})})
      type_label(b, "from B")
      label(a, "from B")

      line = ".editor-panel > [data-others-saved].is-on"
      assert has_element?(a, line)
      assert has_element?(a, "[data-others-saved] [role=status]", @words)
      assert has_element?(a, "[data-others-saved-copy]", "Copy my text")
      # The form says nothing, as before.
      refute render(a) =~ "Updated by another user"
      # B's own save is not another's on B's page.
      refute render(b) =~ @words

      # OK is the page's own and the line keeps its place in the page, so what it
      # hid stays hidden when B saves again.
      ok = a |> element("[data-others-saved-ok]") |> render()
      assert ok =~ "set_attr"
      at = a |> element("[data-others-saved]") |> render()
      type_label(b, "from B again")
      label(a, "from B again")
      assert a |> element("[data-others-saved]") |> render() == at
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
      assert has_element?(a, "[data-others-saved] [role=status]", @words)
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

    test "#{surface}: where the conflict box has been up, the line does not come after it", c do
      c = %{c | surface: @surface}
      {_, api} = other()

      # The other saves quietly first, or not, before both have changed the title.
      for quiet? <- [false, true] do
        {:ok, _} = title(c, "T0", [])
        a = open(c)

        if quiet? do
          save(c, "quiet", caller_context: api)
          label(a, "quiet")
          assert has_element?(a, "[data-others-saved].is-on")
        end

        unsaved_title(a)
        {:ok, _} = title(c, "B's title", caller_context: api)
        assert eventually(fn -> has_element?(a, "[data-test-id=doc-conflict-banner]") end)
        refute has_element?(a, "[data-others-saved].is-on")

        render_hook(a, "reload-remote-doc", %{})
        refute has_element?(a, "[data-test-id=doc-conflict-banner]")
        refute has_element?(a, "[data-others-saved].is-on")

        save(c, "after #{quiet?}", caller_context: api)
        label(a, "after #{quiet?}")
        refute has_element?(a, "[data-others-saved].is-on")
      end
    end
  end

  test "studio: a document closed to its list and opened again says nothing of before", c do
    c = %{c | surface: :studio}
    a = open(c)
    {_, api} = other()
    save(c, "while it is open", caller_context: api)
    label(a, "while it is open")
    assert has_element?(a, "[data-others-saved].is-on")

    render_patch(a, "#{c.root}/#{c.type}")
    assert eventually(fn -> not has_element?(a, "#editor-form") end)
    render_patch(a, "#{c.root}/#{c.type}/#{c.id}")
    assert eventually(fn -> has_element?(a, "#editor-form") end)
    refute has_element?(a, "[data-others-saved].is-on")
  end

  test "desk: a document closed to its list and opened again says nothing of before", c do
    a = open(c)
    {_, api} = other()
    list = "#{c.root}/_desk/#{c.type}"
    save(c, "while it is open", caller_context: api)
    label(a, "while it is open")
    assert has_element?(a, "[data-others-saved].is-on")

    render_patch(a, list)
    assert eventually(fn -> not has_element?(a, "#editor-form") end)
    # The desk still hears of the document.
    save(c, "while it is closed", caller_context: api)

    assert eventually(fn -> form(a)["meta"]["label"] == "while it is closed" end)

    render_patch(a, "#{list};#{c.id}")
    assert eventually(fn -> has_element?(a, "#editor-form") end)
    refute has_element?(a, "[data-others-saved].is-on")

    save(c, "after it is opened", caller_context: api)
    label(a, "after it is opened")
    assert has_element?(a, "[data-others-saved].is-on")
  end

  defp title(c, title, opts) do
    attrs = %{"doc_id" => "drafts." <> c.id, "title" => title, "content" => stored(c)}
    Content.upsert_document(c.type, attrs, "production", opts)
  end

  # A word of this page's that is not stored yet.
  defp unsaved_title(view) do
    :sys.replace_state(view.pid, fn state ->
      assigns = state.socket.assigns

      assigns = %{
        assigns
        | editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["title"]),
          editor_form: Map.put(assigns.editor_form, "title", "A's title"),
          __changed__: %{}
      }

      put_in(state.socket.assigns, assigns)
    end)
  end
end
