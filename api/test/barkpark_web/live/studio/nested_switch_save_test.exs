defmodule BarkparkWeb.Studio.NestedSwitchSaveTest do
  # Studio saves and autosaves reach these row handlers through LiveView (#37195).
  # @impacted-by lib/barkpark/content/forms.ex
  # @impacted-by lib/barkpark_web/live/studio/studio_live/handlers/fields.ex
  # @impacted-by lib/barkpark_web/live/studio/studio_live/handlers/keyless_row_draw.ex
  # @impacted-by lib/barkpark_web/live/studio/studio_live/handlers/row_drew.ex
  # @impacted-by lib/barkpark_web/live/studio/studio_live/posted_rows.ex
  # @impacted-by lib/barkpark_web/live/studio/studio_live/kept_rows.ex
  # @impacted-by lib/barkpark_web/live/studio/studio_live/key_once.ex
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  @dataset "production"
  @flag %{"name" => "flag", "type" => "boolean"}

  setup %{conn: conn} = context do
    n = System.unique_integer([:positive])
    type = "nested_switch_#{n}"
    id = "nested-switch-#{n}"

    row = %{"name" => "row", "type" => "composite", "fields" => [@flag]}

    of =
      if context[:typed] do
        settings = %{"name" => "settings", "type" => "composite", "fields" => [@flag]}
        [Map.put(row, "fields", [settings])]
      else
        row
      end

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
              "of" => of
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
            "rows" =>
              Map.get(context, :rows, [
                %{"_key" => "first", "flag" => false},
                %{"_key" => "second", "flag" => true}
              ])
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

  @tag typed: true,
       rows: [
         %{"_key" => "first", "_type" => "row", "settings" => %{"flag" => false}},
         %{"_key" => "target", "_type" => "row", "settings" => %{"flag" => false}}
       ]
  test "a switch inside a typed row's keyless object keeps its id when B removes a preceding row",
       c do
    a = open(c)
    b = open(c)
    old_name = "doc[rows][1].settings.flag"
    new_name = "doc[rows][0].settings.flag"
    [id] = switch_attribute(a, checkbox_named(old_name), "id")
    marks = EditorPost.marks(a)

    EditorPost.press(b, "array_op", %{
      "action" => "remove_row",
      "field" => "rows",
      "path" => "doc[rows]",
      "index" => "0",
      "key" => "first"
    })

    assert eventually(fn -> not has_element?(a, checkbox_named(old_name)) end)
    assert has_element?(a, checkbox_named(new_name) <> ~s([data-switch-value="false"]))
    moved_id = switch_attribute(a, checkbox_named(new_name), "id")

    EditorPost.hook(
      a,
      "autosave",
      %{
        "doc[rows][1]._key" => "target",
        old_name => "true",
        "_target" => [old_name]
      },
      marks
    )

    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    assert [%{"_key" => "target", "settings" => %{"flag" => true}}] = doc.content["rows"]
    assert [id] == moved_id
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

  for {kind, keys, action, index, row_identity} <- [
        {"keyed", ["first", "target", "third"], "move_up", 1, ~s(["rows",["target"],"flag"])},
        {"keyless", [nil, nil, nil], "remove_row", 0, ""},
        {"duplicate keys", ["first", "shared", "shared"], "remove_row", 0, ""}
      ] do
    @tag rows:
           Enum.zip_with(keys, [false, true, false], fn
             nil, flag -> %{"flag" => flag}
             key, flag -> %{"_key" => key, "flag" => flag}
           end)
    test "#{kind}: B's #{action} redraws the row A clicked and its former slot", c do
      a = open(c)
      b = open(c)
      target = "doc[rows][1].flag"
      old_slot = switch_selector(1)
      moved = switch_selector(0)
      marks = EditorPost.marks(a)
      assert has_element?(a, old_slot <> ~s([data-switch-value="true"]))
      before_move = switch_identity(a, old_slot)

      EditorPost.press(b, "array_op", %{
        "action" => unquote(action),
        "field" => "rows",
        "path" => "doc[rows]",
        "index" => to_string(unquote(index))
      })

      assert eventually(fn -> has_element?(a, old_slot <> ~s([data-switch-value="false"])) end)
      assert has_element?(a, moved <> ~s([data-switch-value="true"]))
      after_move = switch_identity(a, moved)

      {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)

      assert Enum.map(doc.content["rows"], & &1["flag"]) ==
               if(unquote(action) == "move_up", do: [true, false, false], else: [true, false])

      if unquote(kind) == "keyed" do
        # Deliver A's in-flight change with the name and key from before the move.
        EditorPost.hook(
          a,
          "autosave",
          %{
            "doc[rows][1]._key" => "target",
            target => "false",
            "_target" => [target]
          },
          marks
        )

        {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)

        assert Enum.map(doc.content["rows"], &{&1["_key"], &1["flag"]}) ==
                 [{"target", false}, {"first", false}, {"third", false}]
      end

      assert {before_move, after_move} == {[unquote(row_identity)], [unquote(row_identity)]}
    end
  end

  defp switch_selector(index),
    do: checkbox_named("doc[rows][#{index}].flag")

  defp checkbox_named(name), do: ~s(#editor-form input[type="checkbox"][name="#{name}"])

  defp switch_identity(view, selector), do: switch_attribute(view, selector, "data-switch-row")

  defp switch_attribute(view, selector, attribute) do
    view
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.attribute(attribute)
  end

  defp open(c) do
    {:ok, view, _html} = live(c.conn, c.path)
    render_async(view, 5_000)
    assert has_element?(view, "#editor-form")
    view
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)
end
