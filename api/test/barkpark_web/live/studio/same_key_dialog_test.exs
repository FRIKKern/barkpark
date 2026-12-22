defmodule BarkparkWeb.Studio.SameKeyDialogTest do
  @moduledoc """
  task-0d92fbfe339e82d6: two paragraphs can use one `_key` for their annotations.
  The dialog of the second one showed the first one's fields, and Save wrote both.
  Each paragraph now opens and saves its own, and when it cannot be known which one
  is meant, the person is told and nothing is stored.

  With `:canonical_shape_writes` off, as Barkpark is delivered, and on.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Content.PortableText
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "production"

  defp block(n) do
    %{
      "_key" => "p#{n}",
      "_type" => "block",
      "style" => "normal",
      "markDefs" => [
        %{"_type" => "link", "_key" => "m", "href" => "https://#{n}.example/", "why" => "w#{n}"}
      ],
      "children" => [
        %{"_key" => "a", "_type" => "span", "text" => "før#{n} ", "marks" => []},
        %{"_key" => "b", "_type" => "span", "text" => "words#{n}", "marks" => ["m"]}
      ]
    }
  end

  setup %{conn: conn} do
    before = Application.get_env(:barkpark, :canonical_shape_writes)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, before) end)

    default_ws = Tenancy.get_default_workspace()
    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "samekey-#{n}", name: "Same key"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default Project"})
    {:ok, _ds} = Tenancy.create_dataset(proj, %{slug: @dataset, name: "production"})
    raw = "samekey-token-" <> Ecto.UUID.generate()

    {:ok, token} =
      Auth.create_token(raw, "samekey", @dataset, ~w(read write admin), default_ws.id)

    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, "owner")
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "samekeypic",
          "kind" => "object",
          "title" => "Picture",
          "fields" => [%{"name" => "caption", "type" => "string"}]
        },
        @dataset,
        scope
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "samekey",
          "title" => "Same key",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{
              "name" => "body",
              "type" => "array",
              "of" => [
                %{"type" => "samekeypic"},
                %{
                  "type" => "block",
                  "styles" => [%{"title" => "normal", "value" => "normal"}],
                  "lists" => [],
                  "marks" => %{
                    "decorators" => [],
                    "annotations" => [
                      %{
                        "name" => "link",
                        "type" => "object",
                        "fields" => [
                          %{"name" => "href", "type" => "url"},
                          %{"name" => "why", "type" => "string"}
                        ]
                      }
                    ]
                  }
                }
              ]
            }
          ]
        },
        @dataset,
        scope
      )

    c = %{scope: scope}
    store(c, Enum.map(1..3, &block/1))

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     path: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/samekey/sk-1",
     scope: scope}
  end

  # The API, or another editor's save.
  defp store(c, blocks) do
    {:ok, _} =
      Content.upsert_document(
        "samekey",
        %{"doc_id" => "drafts.sk-1", "title" => "T", "content" => %{"body" => blocks}},
        @dataset,
        Keyword.put(c.scope, :source, :api)
      )
  end

  defp stored(c) do
    {:ok, doc} = Content.get_document("drafts.sk-1", "samekey", @dataset, c.scope)
    doc.content["body"]
  end

  # A press on link `n`, as the page sends it.
  defp press(view, c, n) do
    html = PortableText.to_html(stored(c))
    {here, _} = html |> :binary.matches("<a href=") |> Enum.at(n - 1)

    BarkparkWeb.EditorPost.push(view, "pt-def-open", %{
      "field" => "body",
      "key" => "m",
      "html" => html,
      "here" => here
    })
  end

  defp save(view, why) do
    view
    |> form("#bp-object-dialog-form-m", %{"doc[__object].why" => why})
    |> render_submit()
  end

  defp open(c, shapes) do
    Application.put_env(:barkpark, :canonical_shape_writes, shapes)
    {:ok, view, _html} = live(c.conn, c.path)
    view
  end

  for shapes <- [false, true] do
    @shapes shapes

    for n <- 1..3 do
      @n n
      test "canonical shapes #{shapes}: number #{n} of three opens and saves its own", c do
        view = open(c, @shapes)
        press(view, c, @n)
        assert has_element?(view, ~s(#bp-object-dialog input[value="w#{@n}"]))

        save(view, "changed")
        assert_push_event(view, "bp:pt-def-update", %{key: "m", text: _text})
        refute has_element?(view, "#bp-object-dialog")

        assert stored(c) ==
                 List.update_at(
                   Enum.map(1..3, &block/1),
                   @n - 1,
                   &put_in(&1, ["markDefs", Access.at(0), "why"], "changed")
                 )
      end
    end

    test "canonical shapes #{shapes}: moved by somebody else while the dialog is open", c do
      view = open(c, @shapes)
      press(view, c, 2)
      store(c, [block(2), block(1), block(3)])
      _ = :sys.get_state(view.pid)
      save(view, "changed")

      assert [first, second, third] = stored(c)
      assert first == put_in(block(2), ["markDefs", Access.at(0), "why"], "changed")
      assert [second, third] == [block(1), block(3)]
    end

    test "canonical shapes #{shapes}: taken out by somebody else: told, and nothing stored", c do
      view = open(c, @shapes)
      press(view, c, 2)
      store(c, [block(1), block(3)])
      _ = :sys.get_state(view.pid)
      save(view, "my words")

      assert has_element?(view, "[data-object-dialog-notice]", "Not saved")
      assert has_element?(view, ~s(#bp-object-dialog input[value="my words"]))
      assert stored(c) == [block(1), block(3)]
    end

    # Backspace between the two first paragraphs. The save gives the second link a key
    # of its own; the page still has "m" on both, and says -1.
    test "canonical shapes #{shapes}: two links brought together: told, and neither is touched",
         c do
      view = open(c, @shapes)
      [one, two, three] = String.split(PortableText.to_html(stored(c)), ~r"(?<=</p>)", trim: true)
      joined = String.trim_trailing(one, "</p>") <> " " <> String.trim_leading(two, "<p>")

      for _before_and_after_the_save <- 1..2 do
        kept = stored(c)

        BarkparkWeb.EditorPost.push(view, "pt-def-open", %{
          "field" => "body",
          "key" => "m",
          "html" => joined <> three,
          "here" => -1
        })

        refute has_element?(view, "#bp-object-dialog")
        assert render(view) =~ "Not opened"
        assert stored(c) == kept

        store(c, PortableText.from_html(joined <> three, kept, []))
        _ = :sys.get_state(view.pid)
      end

      whys = for block <- stored(c), do: Enum.map(block["markDefs"], & &1["why"])
      assert whys == [["w1", "w2"], ["w3"]]
    end

    test "canonical shapes #{shapes}: a page that does not say where is told, and opens none",
         c do
      view = open(c, @shapes)
      BarkparkWeb.EditorPost.push(view, "pt-def-open", %{"field" => "body", "key" => "m"})
      refute has_element?(view, "#bp-object-dialog")
      assert render(view) =~ "Not opened"
      assert stored(c) == Enum.map(1..3, &block/1)
    end
  end

  for shapes <- [false, true] do
    @shapes shapes

    # A browser posts the space at the end of the words as a no-break space.
    test "canonical shapes #{shapes}: opening the second of two boxes stores nothing, and Save changes that one",
         c do
      box = fn n -> %{"_type" => "samekeypic", "_key" => "m", "caption" => "Picture #{n}"} end
      words = fn n -> %{block(n) | "markDefs" => [], "children" => [hd(block(n)["children"])]} end
      text = [words.(1), box.(1), words.(2), box.(2)]
      store(c, text)
      view = open(c, @shapes)
      html = text |> PortableText.to_html() |> String.replace(" </p>", "&nbsp;</p>")
      assert html =~ "&nbsp;"
      {here, _} = html |> :binary.matches("<div data-pt-block=") |> List.last()

      BarkparkWeb.EditorPost.push(view, "pt-block-open", %{
        "field" => "body",
        "key" => "m",
        "html" => html,
        "here" => here
      })

      assert has_element?(view, ~s(#bp-object-dialog input[value="Picture 2"]))
      assert stored(c) == text

      view
      |> form("#bp-object-dialog-form-m", %{"doc[__object].caption" => "changed"})
      |> render_submit()

      refute has_element?(view, "#bp-object-dialog")

      captions = for %{"caption" => caption} <- stored(c), do: caption
      assert captions == ["Picture 1", "changed"]
    end
  end

  test "a refused press stores nothing of what the page posted", c do
    view = open(c, false)
    html = c |> stored() |> PortableText.to_html() |> String.replace("før1", "før1 og mer")

    for {field, key} <- [{"body", "m"}, {"body", "gone"}, {"title", "m"}] do
      BarkparkWeb.EditorPost.push(view, "pt-def-open", %{
        "field" => field,
        "key" => key,
        "html" => html,
        "here" => -1
      })

      refute has_element?(view, "#bp-object-dialog")
    end

    assert stored(c) == Enum.map(1..3, &block/1)
    {:ok, doc} = Content.get_document("drafts.sk-1", "samekey", @dataset, c.scope)
    assert doc.title == "T"
  end

  test "a link with its own key opens after Enter at its end", c do
    store(c, [block(1)])
    view = open(c, false)
    empty = ~s(<p><a href="https://1.example/" data-pt-def="m"><br></a></p>)
    html = (c |> stored() |> PortableText.to_html()) <> empty

    BarkparkWeb.EditorPost.push(view, "pt-def-open", %{
      "field" => "body",
      "key" => "m",
      "html" => html,
      "here" => html |> :binary.match("<a ") |> elem(0)
    })

    assert has_element?(view, ~s(#bp-object-dialog input[value="w1"]))
  end

  test "Remove takes off its own alone", c do
    view = open(c, false)
    press(view, c, 2)
    view |> element("[data-object-dialog-remove]") |> render_click()
    assert_push_event(view, "bp:pt-def-remove", %{key: "m", text: _text})

    assert [first, second, third] = stored(c)
    assert [first, third] == [block(1), block(3)]
    assert second["markDefs"] == []
    assert Enum.all?(second["children"], &(&1["marks"] == []))
  end
end
