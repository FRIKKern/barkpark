defmodule BarkparkWeb.Studio.DeskRefCreateTest do
  @moduledoc """
  J22 on the desk (`Desk.RefCreate`): a reference field's Create opens a new
  document of its type in the pane after the field's, at
  `;<uuid>,type=<type>,parentRefPath=<field>,template=<id>`, as TanStack's
  URL; its title starts as the search text; nothing is stored until its
  first edit. The panes carry the ways to start each type
  (`data-new-choices`) for the picker's Create.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Repo
  alias Barkpark.Tenancy

  @dataset "production"
  @uuid "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    author = "rc_author_#{n}"
    person = "rc_person_#{n}"
    post = "rc_post_#{n}"

    # Named by `name`: the text goes there (TanStack's fallback).
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => author,
          "title" => "Ref create authors",
          "visibility" => "public",
          "fields" => [%{"name" => "name", "title" => "Name", "type" => "string"}]
        },
        @dataset
      )

    # A title field, but the list preview names `name`: the preview wins.
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => person,
          "title" => "Ref create people",
          "visibility" => "public",
          "list_preview" => %{"title" => "name"},
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "name", "title" => "Name", "type" => "string"}
          ]
        },
        @dataset
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => post,
          "title" => "Ref create post",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "author", "title" => "Author", "type" => "reference", "to" => [author]},
            %{"name" => "editor", "title" => "Editor", "type" => "reference", "to" => [person]}
          ]
        },
        @dataset
      )

    post_id = "rc-post-#{n}"

    {:ok, _} =
      Content.create_document(post, %{"doc_id" => post_id, "title" => "Fixture post"}, @dataset)

    raw = "rc-token-" <> Ecto.UUID.generate()
    ws = Tenancy.get_default_workspace()
    {:ok, _} = Auth.create_token(raw, "rc", @dataset, ["read", "write", "admin"], ws.id)
    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     base: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk",
     author: author,
     person: person,
     post: post,
     post_id: post_id}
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
    settle(view)
    assert poll(view, fn -> has_element?(view, "[data-pane-editing] #editor-form") end)
    view
  end

  # The picker's Create, as `bp-reference-picker` sends it from pane 2.
  defp create(view, type, path, title) do
    params = %{
      "type" => type,
      "template" => type,
      "desk-pane" => "2",
      "ref-path" => path,
      "ref-title" => title
    }

    render_click(view, "new-document", params)
    landed = assert_patch(view, 2_000)

    assert poll(view, fn -> has_element?(view, ~s([data-pane-index="3"] #editor-form)) end),
           "the new document never opened in the pane after the field's"

    landed
  end

  defp id_of(landed), do: Regex.run(~r/;(#{@uuid}),/, landed, capture: :all_but_first) |> hd()

  defp rows(type),
    do: Repo.all(from d in Content.Document, where: d.type == ^type, select: d.doc_id)

  defp value(view, field) do
    view
    |> element(~s(#editor-form input[name="doc[#{field}]"]))
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.attribute("value")
    |> List.first()
  end

  test "the panes carry each type's ways to start for the picker's Create", c do
    view = open(c)

    [stamp] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#desk-panes")
      |> LazyHTML.attribute("data-new-choices")

    choices = Jason.decode!(stamp)
    assert choices[c.author] == [%{"id" => c.author, "title" => "Ref create authors"}]
    assert choices[c.person] == [%{"id" => c.person, "title" => "Ref create people"}]
  end

  test "Create opens the new document after the field's pane, named for the field, titled by the search",
       c do
    view = open(c)
    before = rows(c.author)

    landed = create(view, c.author, "author", "  Barbara Liskov ")

    assert landed =~
             ~r"^#{Regex.escape(c.base)}/#{c.post};#{c.post_id};#{@uuid},type=#{c.author},parentRefPath=author,template=#{c.author}$"

    assert value(view, "name") == "Barbara Liskov"
    # Nothing is stored until the first edit, as Create new.
    assert rows(c.author) == before
    assert {nil, _, _} = Content.fetch_doc_with_draft(c.author, id_of(landed), @dataset)
  end

  test "the text goes to the field the list preview names", c do
    view = open(c)
    create(view, c.person, "editor", "Grace Hopper")
    assert value(view, "name") == "Grace Hopper"
    assert value(view, "title") in [nil, ""]
  end

  test "with no text the new document starts empty, still named for the field", c do
    view = open(c)
    landed = create(view, c.author, "author", "")
    assert landed =~ ~r",parentRefPath=author,template=#{c.author}$"
    assert value(view, "name") in [nil, ""]
  end

  test "the text is for the one new document Create opened", c do
    view = open(c)
    create(view, c.author, "author", "Barbara Liskov")

    # Create new from the list: no text.
    render_click(view, "new-document", %{
      "type" => c.author,
      "template" => c.author,
      "at" => "root"
    })

    assert_patch(view, 2_000)
    assert poll(view, fn -> has_element?(view, "[data-pane-editing] #editor-form") end)
    assert value(view, "name") in [nil, ""]
  end

  test "a path that is no field name is left out of the URL", c do
    view = open(c)
    landed = create(view, c.author, "../author;x", "Barbara Liskov")
    refute landed =~ "parentRefPath"

    assert landed =~
             ~r";#{@uuid},type=#{c.author},template=#{c.author}$|;#{@uuid},template=#{c.author}$"
  end
end
