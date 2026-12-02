defmodule BarkparkWeb.Studio.DeskRefBirthTest do
  @moduledoc """
  J22 on the desk, its second half (`Desk.RefBirth`): the parent follows the
  birth. A reference field's Create opens a new document that is stored at
  its first edit; that first store sets the field to it. Each check reads
  the parent back from the database.

    1. The field changed between Create and the birth: nothing is written.
    2. Another page has the parent open with unsaved words: the reference
       comes in through its fold of another user's save, and its words stay.
    3. A forged Create (a type the field does not take, a field that is no
       reference, a pane that is no document) or a birth in another scope
       never writes the parent.
    4. A refused birth stores nothing and writes no parent.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy
  alias BarkparkWeb.EditorPost

  @dataset "production"
  @uuid "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    author = "rb_author_#{n}"
    person = "rb_person_#{n}"
    post = "rb_post_#{n}"

    for {name, title} <- [{author, "Birth authors"}, {person, "Birth people"}] do
      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => name,
            "title" => title,
            "visibility" => "public",
            "fields" => [%{"name" => "name", "title" => "Name", "type" => "string"}]
          },
          @dataset
        )
    end

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => post,
          "title" => "Birth post",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "excerpt", "title" => "Excerpt", "type" => "string"},
            %{"name" => "author", "title" => "Author", "type" => "reference", "to" => [author]}
          ]
        },
        @dataset
      )

    alan = "rb-alan-#{n}"

    {:ok, _} =
      Content.create_document(
        author,
        %{"doc_id" => alan, "content" => %{"name" => "Alan"}},
        @dataset
      )

    post_id = "rb-post-#{n}"

    {:ok, _} =
      Content.create_document(
        post,
        %{"doc_id" => post_id, "title" => "Fixture post", "content" => %{"excerpt" => "First"}},
        @dataset
      )

    raw = "rb-token-" <> Ecto.UUID.generate()
    ws = Tenancy.get_default_workspace()
    {:ok, _} = Auth.create_token(raw, "rb", @dataset, ["read", "write", "admin"], ws.id)
    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     base: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk",
     ws: ws,
     author: author,
     person: person,
     post: post,
     post_id: post_id,
     alan: alan}
  end

  defp settle(view), do: render_async(view, 5_000)

  defp poll(view, fun, tries \\ 50) do
    settle(view)

    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(50) && poll(view, fun, tries - 1)
    end
  end

  defp open(c) do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.post};#{c.post_id}")
    assert poll(view, fn -> has_element?(view, "[data-pane-editing] #editor-form") end)
    view
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  # The picker's Create from the post's pane (2), as `bp-reference-picker` sends it.
  defp create(view, type, overrides \\ %{}, at \\ "3") do
    params =
      Map.merge(
        %{
          "type" => type,
          "template" => type,
          "desk-pane" => "2",
          "ref-path" => "author",
          "ref-title" => "Barbara Liskov"
        },
        overrides
      )

    render_click(view, "new-document", params)
    landed = assert_patch(view, 2_000)
    assert poll(view, fn -> has_element?(view, ~s([data-pane-index="#{at}"] #editor-form)) end)
    landed |> then(&Regex.run(~r/;(#{@uuid}),/, &1, capture: :all_but_first)) |> hd()
  end

  # The first edit: it stores the new document.
  defp birth(view, type, id) do
    EditorPost.change(view, %{"doc" => %{"name" => "Barbara Liskov II"}})

    {child, _, _} = Content.fetch_doc_with_draft(type, id, @dataset)
    assert child != nil, "the child was not born"
  end

  # The parent as the store holds it now: its draft, else its published row.
  defp parent(c) do
    {%{} = doc, _, _} = Content.fetch_doc_with_draft(c.post, c.post_id, @dataset)
    Map.put(doc.content || %{}, "title", doc.title)
  end

  defp ref(id), do: %{"_ref" => id, "_type" => "reference"}

  # Someone else's pick in the parent, through the same save.
  defp pick(c, id) do
    {%{} = doc, _, _} = Content.fetch_doc_with_draft(c.post, c.post_id, @dataset)
    {:ok, schema} = Content.resolve_schema(c.post, @dataset)
    {:ok, _, _} = Content.upsert_draft(doc, c.post, schema, %{"author" => id}, @dataset)
  end

  test "the first edit stores the new document, and the field that asked for it follows", c do
    view = open(c)
    id = create(view, c.author)
    # Control: before the birth the parent is as it was.
    assert parent(c)["author"] == nil

    birth(view, c.author, id)
    assert parent(c)["author"] == ref(id)
    assert parent(c)["title"] == "Fixture post", "only the field is written"
    assert parent(c)["excerpt"] == "First"

    # The note is spent: a second edit writes the parent no more.
    pick(c, c.alan)

    EditorPost.change(view, %{"doc" => %{"name" => "Barbara Liskov III"}})
    assert parent(c)["author"] == ref(c.alan)
  end

  test "(1) the field changed between Create and the birth: nothing is written", c do
    view = open(c)
    id = create(view, c.author)

    # Someone else picks Alan meanwhile.
    pick(c, c.alan)
    assert parent(c)["author"] == ref(c.alan)

    birth(view, c.author, id)
    assert parent(c)["author"] == ref(c.alan)
  end

  test "(2) a page with the parent open and unsaved words takes the reference in and keeps them",
       c do
    a = open(c)
    b = open(c)

    # A has typed a title it has not sent.
    :sys.replace_state(a.pid, fn state ->
      socket = state.socket
      form = Map.put(socket.assigns.editor_form, "title", "Mine, unsent")

      assigns =
        Map.merge(socket.assigns, %{
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["title"]),
          editor_form: form
        })

      %{state | socket: %{socket | assigns: assigns}}
    end)

    id = create(b, c.author)
    birth(b, c.author, id)

    assert poll(a, fn -> assigns(a).editor_form["author"] in [id, ref(id)] end),
           "A's form never took the reference in: #{inspect(assigns(a).editor_form["author"])}"

    assert assigns(a).editor_form["title"] == "Mine, unsent", "A's words are kept"
    assert assigns(a).doc_conflict == false

    # A's own save then lands its words over the reference, not instead of it.
    EditorPost.change(a, %{"doc" => %{"title" => "Mine, sent"}})
    assert parent(c)["title"] == "Mine, sent"
    assert parent(c)["author"] == ref(id)
  end

  describe "(3) a forged Create never writes the parent" do
    test "a type the field does not take", c do
      view = open(c)
      id = create(view, c.person)
      birth(view, c.person, id)
      assert parent(c)["author"] == nil
    end

    test "a field that is no reference", c do
      view = open(c)
      id = create(view, c.author, %{"ref-path" => "excerpt"})
      birth(view, c.author, id)
      assert parent(c)["excerpt"] == "First"
      assert parent(c)["author"] == nil
    end

    test "a pane that is no document", c do
      view = open(c)
      id = create(view, c.author, %{"desk-pane" => "1"}, "2")
      birth(view, c.author, id)
      assert parent(c)["author"] == nil
    end

    test "a birth in another scope than the Create's", c do
      view = open(c)
      id = create(view, c.author)

      # The page's scope moves (another project) before the birth.
      other = Barkpark.TenancyFixtures.create_project!(c.ws)

      :sys.replace_state(view.pid, fn state ->
        socket = state.socket
        assigns = Map.put(socket.assigns, :current_project, other)
        %{state | socket: %{socket | assigns: assigns}}
      end)

      EditorPost.change(view, %{"doc" => %{"name" => "Barbara Liskov II"}})

      # Born, there: so it is the scope, not a refused birth, that holds.
      assert {%{project_id: project}, _, _} =
               Content.fetch_doc_with_draft(c.author, id, @dataset, project_id: other.id)

      assert project == other.id
      assert parent(c)["author"] == nil
    end
  end

  test "(4) a refused birth stores nothing and writes no parent; the next edit that stores it does",
       c do
    view = open(c)
    id = create(view, c.author)

    {:ok, _} = Tenancy.Quota.set_quota(c.ws, Tenancy.Quota.usage(c.ws.id))
    html = EditorPost.change(view, %{"doc" => %{"name" => "Over quota"}})
    assert html =~ "reached its document quota"
    assert {nil, _, _} = Content.fetch_doc_with_draft(c.author, id, @dataset)
    assert parent(c)["author"] == nil

    {:ok, _} = Tenancy.Quota.set_quota(c.ws, Tenancy.Quota.usage(c.ws.id) + 10)
    birth(view, c.author, id)
    assert parent(c)["author"] == ref(id)
  end
end
