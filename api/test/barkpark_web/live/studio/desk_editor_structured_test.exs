defmodule BarkparkWeb.Studio.DeskEditorStructuredTest do
  @moduledoc """
  Field journeys J09, J12, J33, J34, J36, B05 and B06 through the Desk pane
  and plain Studio. This covers arrays, image pickers, all three codelist
  controls, localized text, Portable Text and rich text with a canvas.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content}
  alias Barkpark.Content.Codelists
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.{DeskLive, StudioLive}

  @dataset "production"
  @form "#editor-form"

  setup %{conn: conn} do
    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: proj.id]
    n = System.unique_integer([:positive])

    t = %{
      target: "w3t_target_#{n}",
      card: "w3t_card_#{n}",
      quote: "w3t_quote_#{n}",
      struct: "w3t_struct_#{n}",
      roles: "w3t#{n}:roles",
      big: "w3t#{n}:big",
      tree: "w3t#{n}:tree"
    }

    plugin = "w3t#{n}"

    {:ok, _} =
      Codelists.register(plugin, t.roles, %{
        issue: "1",
        name: "roles",
        values:
          for(
            {c, l} <- [{"A01", "Author"}, {"B01", "Editor"}, {"B06", "Translator"}],
            do: %{code: c, translations: [%{language: "eng", label: l}]}
          )
      })

    {:ok, _} =
      Codelists.register(plugin, t.big, %{
        issue: "1",
        name: "big",
        values:
          for(
            i <- 1..120,
            do: %{
              code: "C#{String.pad_leading("#{i}", 3, "0")}",
              translations: [%{language: "eng", label: "Code #{i}"}]
            }
          )
      })

    {:ok, _} =
      Codelists.register(plugin, t.tree, %{
        issue: "1",
        name: "tree",
        values:
          for(
            p <- 1..12,
            do: %{
              code: "P#{p}",
              translations: [%{language: "eng", label: "Parent #{p}"}],
              children:
                for(
                  c <- 1..10,
                  do: %{
                    code: "P#{p}C#{c}",
                    translations: [%{language: "eng", label: "Child #{p}.#{c}"}]
                  }
                )
            }
          )
      })

    str = fn name -> %{"name" => name, "title" => String.capitalize(name), "type" => "string"} end

    for schema <- [
          %{
            "name" => t.target,
            "title" => "Targets",
            "visibility" => "public",
            "fields" => [str.("title")]
          },
          %{
            "name" => t.card,
            "kind" => "object",
            "title" => "Card",
            "fields" => [str.("heading"), %{"name" => "note", "type" => "text"}]
          },
          %{
            "name" => t.quote,
            "kind" => "object",
            "title" => "Quote",
            "fields" => [%{"name" => "quote", "type" => "text"}, str.("author")]
          },
          %{
            "name" => t.struct,
            "title" => "Structured",
            "visibility" => "public",
            "fields" => [
              str.("title"),
              %{
                "name" => "refs",
                "type" => "arrayOf",
                "ordered" => true,
                "of" => %{"type" => "reference", "refType" => t.target}
              },
              %{
                "name" => "cards",
                "type" => "arrayOf",
                "ordered" => true,
                "of" => %{
                  "type" => "composite",
                  "fields" => [str.("heading"), %{"name" => "note", "type" => "text"}]
                }
              },
              %{
                "name" => "sections",
                "type" => "arrayOf",
                "ordered" => true,
                "of" => [
                  %{"name" => t.card, "type" => t.card},
                  %{"name" => t.quote, "type" => t.quote}
                ]
              },
              %{
                "name" => "tags",
                "type" => "arrayOf",
                "ordered" => true,
                "of" => %{"type" => "string"}
              },
              %{
                "name" => "hero",
                "type" => "image",
                "options" => %{"hotspot" => true},
                "fields" => [str.("alt")]
              },
              %{"name" => "gallery", "type" => "arrayOf", "of" => %{"type" => "image"}},
              %{"name" => "role", "type" => "codelist", "codelistId" => t.roles},
              %{"name" => "big", "type" => "codelist", "codelistId" => t.big},
              %{"name" => "subject", "type" => "codelist", "codelistId" => t.tree},
              %{
                "name" => "blurb",
                "type" => "localizedText",
                "languages" => ["eng", "nob"],
                "format" => "plain",
                "fallbackChain" => ["eng"]
              },
              %{
                "name" => "notes",
                "type" => "richText",
                "format" => "portableText",
                "blocks" => %{"of" => [%{"name" => t.quote}]}
              },
              %{"name" => "canvas", "type" => "richText", "editor" => "blocks"}
            ]
          }
        ] do
      {:ok, _} = Content.upsert_schema(schema, @dataset, scope)
    end

    for i <- 1..3, do: publish!(t.target, "#{t.target}-#{i}", "Target #{i}", %{}, scope)

    id = "w3t-doc-#{n}"

    publish!(
      t.struct,
      id,
      "Structured #{n}",
      %{
        "refs" => [
          %{"_ref" => "#{t.target}-1", "_type" => "reference", "_key" => "r00000000001"},
          %{"_ref" => "#{t.target}-2", "_type" => "reference", "_key" => "r00000000002"}
        ],
        "cards" => [
          %{"heading" => "Card one", "note" => "First"},
          %{"heading" => "Card two", "note" => "Second"}
        ],
        "sections" => [
          %{"_type" => t.card, "_key" => "aaaaaaaaaaa1", "heading" => "Sec card", "note" => "n"},
          %{
            "_type" => t.quote,
            "_key" => "aaaaaaaaaaa2",
            "quote" => "To be",
            "author" => "Hamlet"
          }
        ],
        "tags" => ["alpha", "beta", "gamma"],
        "role" => "A01",
        "big" => "C007",
        "subject" => "P2C3",
        "blurb" => %{"eng" => "Hello", "nob" => "Hei"},
        "notes" => [
          %{
            "_type" => "block",
            "_key" => "bbbbbbbbbbb1",
            "style" => "normal",
            "markDefs" => [],
            "children" => [
              %{
                "_type" => "span",
                "_key" => "ccccccccccc1",
                "text" => "Some notes",
                "marks" => []
              }
            ]
          },
          %{
            "_type" => t.quote,
            "_key" => "bbbbbbbbbbb2",
            "quote" => "Block quote",
            "author" => "Ann"
          }
        ]
      },
      scope
    )

    scope_prefix = "/w/#{ws.slug}/p/#{proj.slug}"
    token = "field-journeys-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(token, "field journeys", @dataset, ~w(read write admin), ws.id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => token})

    {:ok,
     conn: conn,
     root: "#{scope_prefix}/d/#{@dataset}/studio",
     upload_path: "#{scope_prefix}/v1/media/#{@dataset}/upload",
     token: token,
     t: t,
     id: id,
     scope: scope}
  end

  defp publish!(type, id, title, content, scope) do
    {:ok, _} =
      Content.upsert_document(
        type,
        %{"doc_id" => id, "title" => title, "status" => "published", "content" => content},
        @dataset,
        scope
      )
  end

  defp upload_image(c) do
    path = Barkpark.TestTmp.path("field-journey.png")
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, Barkpark.SanityImageFixtures.png())
    upload = %Plug.Upload{path: path, filename: "field-journey.png", content_type: "image/png"}

    %{"result" => %{"id" => id, "url" => url}} =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> c.token)
      |> post(c.upload_path, %{"file" => upload})
      |> json_response(201)

    %{"url" => url, "assetId" => id}
  end

  defp open(c) do
    {path, module, form} =
      case c.surface do
        :desk -> {"/_desk/#{c.t.struct};#{c.id}", DeskLive, "[data-pane-editing] #{@form}"}
        :studio -> {"/#{c.t.struct}/#{c.id}", StudioLive, @form}
      end

    {:ok, view, _html} = live(c.conn, c.root <> path)
    render_async(view, 5_000)
    assert view.module == module
    assert has_element?(view, form), "#{c.surface} did not render its editor form"
    view
  end

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.t.struct, c.id, @dataset, c.scope)
    doc.content
  end

  defp attrs(view, selector, name) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(selector)
    |> LazyHTML.attribute(name)
  end

  defp change(view, name, value) do
    view
    |> form(@form, %{name => value})
    |> render_change(%{"_target" => [name]})
  end

  # Web Components write the associated hidden input before sending its
  # change. LiveViewTest only accepts hidden values via render_change params.
  defp bridge(view, name, value) do
    view |> form(@form) |> render_change(%{name => value, "_target" => [name]})
  end

  defp field(name), do: ~s(#{@form} [data-field-name="#{name}"])
  defp press(view, selector), do: EditorPost.press_on(view, element(view, selector))
  defp add(view, name), do: press(view, field(name) <> ~s( > button[phx-value-action="add_row"]))

  defp remove(view, name, index) do
    press(
      view,
      field(name) <> ~s( button[phx-value-action="remove_row"][phx-value-index="#{index}"])
    )
  end

  defp move(view, :desk, "tags" = name, from, to) do
    handle = field(name) <> ~s( [data-desk-item-handle][data-move-index="#{from}"])
    [event] = attrs(view, handle, "data-move-event")
    [path] = attrs(view, handle, "data-move-path")
    [field_name] = attrs(view, handle, "data-move-field")
    key = attrs(view, handle, "data-move-key") |> List.first()

    to_key =
      attrs(view, field(name) <> ~s( li[data-row-index="#{to}"]), "data-row-key") |> List.first()

    # The browser creates a named press from the handle when the row is dropped.
    EditorPost.press(view, event, %{
      "action" => "move_row",
      "field" => field_name,
      "path" => path,
      "index" => Integer.to_string(from),
      "to" => Integer.to_string(to),
      "key" => key,
      "to_key" => to_key
    })
  end

  defp move(view, _surface, name, from, to) do
    action = if to < from, do: "move_up", else: "move_down"

    press(
      view,
      field(name) <> ~s( button[phx-value-action="#{action}"][phx-value-index="#{from}"])
    )
  end

  test "both surfaces register all ten structured field journeys without skip tags" do
    required =
      ~w(reference_array object_arrays string_array image_array flat_codelists tree_codelist localized_text portable_text rich_text_canvas image_upload)a

    tests = __MODULE__.__ex_unit__().tests
    filters = ExUnit.configuration()
    include = Keyword.get(filters, :include, [])
    exclude = Keyword.get(filters, :exclude, [])

    for surface <- [:desk, :studio] do
      journeys = Enum.filter(tests, &(&1.tags[:surface] == surface))

      assert length(journeys) >= 10,
             "#{surface} must exercise at least ten structured field journeys"

      covered = MapSet.new(journeys, & &1.tags[:journey])
      missing = MapSet.difference(MapSet.new(required), covered)

      assert MapSet.size(missing) == 0,
             "#{surface} is missing #{inspect(MapSet.to_list(missing))}"

      for journey <- journeys do
        assert ExUnit.Filters.eval(include, exclude, journey.tags, tests) == :ok,
               "#{journey.name} is filtered out"

        refute Map.has_key?(journey.tags, :skip), "#{journey.name} is tagged skip"

        refute Map.has_key?(journey.tags, :desk_editor_red),
               "#{journey.name} is tagged desk_editor_red"
      end
    end
  end

  for surface <- [:desk, :studio] do
    describe "#{surface} structured field journeys" do
      @describetag surface: surface

      @tag journey: :reference_array
      test "J09 a reference list can reorder, add, pick and remove", c do
        view = open(c)
        refs = fn -> Enum.map(stored(c)["refs"], & &1["_ref"]) end
        [first, second, third] = Enum.map(1..3, &"#{c.t.target}-#{&1}")
        assert refs.() == [first, second]

        move(view, c.surface, "refs", 0, 1)
        assert refs.() == [second, first], "Moving a reference must save the new order"

        add(view, "refs")
        row = field("refs") <> ~s( li[data-row-index="2"])

        assert has_element?(view, row <> " bp-reference-picker"),
               "Add must render a third reference picker"

        [name] = attrs(view, row <> " input[type=hidden]:has(+ bp-reference-picker)", "name")
        bridge(view, name, third)
        assert refs.() == [second, first, third]

        remove(view, "refs", 0)
        assert refs.() == [first, third]
      end

      @tag journey: :object_arrays
      test "J33 an object row edit and a new member of a typed list are saved", c do
        view = open(c)
        cards = field("cards")
        row = cards <> ~s( li[data-row-index="1"])
        assert has_element?(view, row, "Card two")
        [name] = attrs(view, row <> ~s( input[value="Card two"]), "name")
        change(view, name, "Card two edited")
        assert get_in(stored(c), ["cards", Access.at(1), "heading"]) == "Card two edited"
        assert has_element?(view, row, "Card two edited")

        sections = field("sections")
        add_quote = sections <> ~s( button[data-member="#{c.t.quote}"])
        press(view, add_quote)

        assert has_element?(
                 view,
                 sections <> ~s( li[data-member-type="#{c.t.quote}"][data-row-index="2"])
               ),
               "Adding Quote must render a third row of that type"

        assert Enum.map(stored(c)["sections"], & &1["_type"]) == [c.t.card, c.t.quote, c.t.quote]
        refute render(view) =~ "[object Object]"
      end

      @tag journey: :string_array
      test "J34 a string list saves adding, typing, removing and reordering", c do
        view = open(c)
        add(view, "tags")
        name = "doc[tags][3]"

        assert has_element?(view, ~s(#{@form} input[name="#{name}"])),
               "Add must render a fourth string input"

        change(view, name, "delta")
        assert stored(c)["tags"] == ~w(alpha beta gamma delta)
        remove(view, "tags", 0)
        move(view, c.surface, "tags", 2, 1)
        assert stored(c)["tags"] == ~w(beta delta gamma)
      end

      @tag journey: :image_upload
      test "J12 an uploaded image saves its alt and focal point and can be removed", c do
        image = upload_image(c)
        view = open(c)
        assert has_element?(view, ~s(#{@form} bp-media-picker[hotspot]))

        bridge(view, "doc[hero]", Jason.encode!(image))
        assert Map.take(stored(c)["hero"], Map.keys(image)) == image

        framed = Map.merge(image, %{"alt" => "A red box", "focalX" => 0.25, "focalY" => 0.75})
        bridge(view, "doc[hero]", Jason.encode!(framed))
        assert Map.take(stored(c)["hero"], Map.keys(framed)) == framed

        bridge(view, "doc[hero]", "")
        assert stored(c)["hero"] in [nil, "", %{}]
      end

      @tag journey: :image_array
      test "J36 adding a gallery row renders an image picker and saves the selected image", c do
        image = upload_image(c)
        view = open(c)
        add(view, "gallery")
        row = field("gallery") <> ~s( li[data-row-index="0"])

        assert has_element?(view, row <> " bp-media-picker"),
               "Add must render an image picker in the gallery"

        [name] = attrs(view, row <> ~s| input[type="hidden"]:has(+ bp-media-picker)|, "name")
        bridge(view, name, Jason.encode!(image))
        assert get_in(stored(c), ["gallery", Access.at(0), "assetId"]) == image["assetId"]
      end

      @tag journey: :flat_codelists
      test "B05 the flat select and searchable combobox each store their code", c do
        view = open(c)

        assert has_element?(
                 view,
                 field("role") <> ~s( select[name="doc[role]"] option[value="B06"])
               )

        assert has_element?(
                 view,
                 field("big") <> ~s( input[name="doc[big]"][data-codelist-combobox][list])
               )

        change(view, "doc[role]", "B06")
        change(view, "doc[big]", "C042")
        assert Map.take(stored(c), ["role", "big"]) == %{"role" => "B06", "big" => "C042"}
      end

      @tag journey: :tree_codelist
      test "B05 picking a leaf in the tree saves it without a second form edit", c do
        view = open(c)

        tree =
          ~s|#{@form} [data-field-name="subject"]:is(.bp-tree-codelist, .codelist-tree-field)|

        assert has_element?(view, tree <> ~s( input[data-tree-selected][value="P2C3"]))
        assert stored(c)["subject"] == "P2C3"

        pick = tree <> ~s( [phx-click="tree_node_select"][phx-value-code="P2C4"])

        assert has_element?(view, pick),
               "The stored code must open its branch and show its sibling"

        press(view, pick)
        render(view)

        assert stored(c)["subject"] == "P2C4",
               "Picking a tree leaf must save its code immediately"

        assert has_element?(view, tree <> ~s( input[data-tree-selected][value="P2C4"]))
      end

      @tag journey: :localized_text
      test "B06 editing one localized input preserves the other language", c do
        view = open(c)
        assert has_element?(view, ~s(#{@form} [name="doc[blurb].eng"]))
        assert has_element?(view, ~s(#{@form} [name="doc[blurb].nob"]))
        change(view, "doc[blurb].nob", "Hei verden")
        assert stored(c)["blurb"] == %{"eng" => "Hello", "nob" => "Hei verden"}
      end

      @tag journey: :portable_text
      test "Portable Text saves text and the block dialog saves by key and closes on Escape", c do
        view = open(c)
        assert has_element?(view, ~s(#{@form} [phx-hook="BarkparkPtBlocks"]))
        [current] = attrs(view, ~s(#{@form} input[name="doc[notes]"]), "value")
        assert current =~ "Some notes"

        bridge(view, "doc[notes]", String.replace(current, "Some notes", "Some notes plus typed"))
        [paragraph, custom] = stored(c)["notes"]
        assert hd(paragraph["children"])["text"] == "Some notes plus typed"
        assert custom["_key"] == "bbbbbbbbbbb2"

        key = custom["_key"]
        dialog = ~s(#bp-object-dialog[role="dialog"][data-object-key="#{key}"])

        assert_open = fn ->
          render_hook(view, "pt-block-open", %{"field" => "notes", "key" => key})
          assert has_element?(view, dialog), "The Portable Text block must open its own dialog"
        end

        assert_open.()
        view |> element(dialog) |> render_keydown(%{"key" => "Escape"})
        refute has_element?(view, dialog)
        assert_open.()

        name = "doc[__object].author"
        form = "#bp-object-dialog-form-#{key}"
        view |> form(form, %{name => "Ann Edited"}) |> render_change(%{"_target" => [name]})
        view |> form(form) |> render_submit()

        refute has_element?(view, dialog)
        assert stored(c)["notes"] == [paragraph, Map.put(custom, "author", "Ann Edited")]
      end

      @tag journey: :rich_text_canvas
      test "block-canvas rich text mounts and a block operation is stored", c do
        view = open(c)
        canvas = ~s(#{@form} [phx-hook="BarkparkFieldCanvas"])
        [rev] = attrs(view, canvas, "data-document-rev")

        render_hook(view, "field-block-ops", %{
          "field" => "canvas",
          "if_rev" => rev,
          "ops" => [
            %{
              "op" => "append-block",
              "block" => %{
                "id" => "journey-paragraph",
                "type" => "paragraph",
                "content" => [%{"type" => "text", "value" => "Canvas words"}]
              }
            }
          ]
        })

        assert [%{"id" => "journey-paragraph", "content" => [%{"value" => "Canvas words"}]}] =
                 Content.field_blocks(stored(c)["canvas"])
      end
    end
  end
end
