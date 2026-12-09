defmodule BarkparkWeb.Studio.NestedSwitchSaveTest do
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  @dataset "production"
  @flag %{"name" => "flag", "type" => "boolean"}

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "nested_switch_#{n}"
    id = "nested-switch-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Nested switches",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "settings", "type" => "composite", "fields" => [@flag]},
            %{
              "name" => "rows",
              "type" => "arrayOf",
              "of" => %{"name" => "row", "type" => "composite", "fields" => [@flag]}
            }
          ]
        },
        @dataset
      )

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => id,
          "title" => "Before",
          "content" => %{
            "settings" => %{"flag" => false},
            "rows" => [
              %{"_key" => "first", "flag" => false},
              %{"_key" => "second", "flag" => true}
            ]
          }
        },
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "nested-switch-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "nested-switch", @dataset, ~w(read write admin), ws.id)
    path = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk/#{type};#{id}"

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     type: type,
     id: id,
     path: path}
  end

  for {field, name} <- [{"settings", "doc[settings].flag"}, {"rows", "doc[rows][0].flag"}] do
    test "#{field}: A's nested switch saves alongside B's title change", c do
      name = unquote(name)
      a = open(c)
      b = open(c)
      selector = ~s(#editor-form input[type="checkbox"][name="#{name}"])
      doc_mark = PostIdentity.value(@dataset, c.type, c.id)

      for {title, checked} <- [{"Title from B", true}, {"Another title from B", false}] do
        b
        |> form("#editor-form", %{"doc" => %{"title" => title}})
        |> render_change(%{"_target" => ["doc", "title"]})

        assert eventually(fn ->
                 has_element?(a, ~s(#editor-form input[name="doc[title]"][value="#{title}"]))
               end)

        previous = to_string(!checked)
        assert has_element?(a, selector <> ~s([data-switch-value="#{previous}"]))

        html = a |> element(selector) |> render()

        assert [doc_mark] ==
                 html
                 |> LazyHTML.from_fragment()
                 |> LazyHTML.attribute("data-switch-doc")

        a
        |> form("#editor-form")
        |> render_change(%{name => to_string(checked), "_target" => [name]})

        {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
        assert doc.title == title

        case unquote(field) do
          "settings" ->
            assert doc.content["settings"]["flag"] == checked

          "rows" ->
            assert [
                     %{"_key" => "first", "flag" => ^checked},
                     %{"_key" => "second", "flag" => true}
                   ] = doc.content["rows"]
        end
      end
    end
  end

  defp open(c) do
    {:ok, view, _html} = live(c.conn, c.path)
    render_async(view, 5_000)
    assert has_element?(view, "#editor-form")
    view
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)
end
