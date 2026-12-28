defmodule BarkparkWeb.Studio.StudioBetaSelectOptionsTest do
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Content

  @dataset "production"
  @type_name "publication"
  @doc_id "pub-category"
  @options ["News", %{"value" => "essay", "title" => "Long read"}]
  @select ~s([data-field-name="category"] select)

  test "Beta shows the same choices as Classic and selects the stored value", %{conn: conn} do
    create(@options)
    {:ok, view, classic} = live(conn, path())
    choices = choices_in(classic, ~s(select[name="doc[category]"]))
    assert choices == [{"News", "News"}, {"essay", "Long read"}]

    beta = open_beta(view)
    assert choices_in(beta, @select) == choices
    assert has_element?(view, @select <> ~s( option[value="essay"][selected]))
  end

  test "Beta renders an existing options.list with its title selected", %{conn: conn} do
    create(%{"list" => @options})
    {:ok, view, _} = live(conn, path())
    assert choices_in(open_beta(view), @select) == [{"News", "News"}, {"essay", "Long read"}]
    assert has_element?(view, @select <> ~s( option[value="essay"][selected]), "Long read")
  end

  test "a retired value stays selected alongside the current choices", %{conn: conn} do
    create(@options)
    schema(%{"list" => ["News"]})
    {:ok, view, _} = live(conn, path())
    open_beta(view)

    assert has_element?(view, @select <> ~s( option[value="essay"][selected]), "essay")
    assert has_element?(view, @select <> ~s( option[value="News"]), "News")

    title = Enum.find(stored().content["blocks"], &(&1["fieldName"] == "title"))
    patch_value(view, title["id"], "Updated title")
    assert stored().content["title"] == "Updated title"
    assert stored().content["category"] == "essay"
  end

  test "an invalid choice is left out and a stored list is kept", %{conn: conn} do
    invalid = [
      %{"value" => "essay", "title" => %{"nb" => "Essay"}},
      %{"value" => %{"nb" => "essay"}, "title" => "Essay"},
      %{"value" => "essay", "title" => ["Essay"]},
      %{"value" => ["essay"], "title" => "Essay"}
    ]

    create(%{"list" => invalid ++ ["News"]}, ["essay"])
    {:ok, view, _} = live(conn, path())
    assert has_element?(view, ~s([data-readonly-field="category"][data-structured-value]))

    assert choices_in(open_beta(view), @select) == [{"", "Select…"}, {"News", "News"}]

    title = Enum.find(stored().content["blocks"], &(&1["fieldName"] == "title"))
    patch_value(view, title["id"], "Updated title")
    assert stored().content["title"] == "Updated title"
    assert stored().content["category"] == ["essay"]
  end

  test "Add property uses options.list and saves the value behind the title", %{conn: conn} do
    create(%{"list" => @options})

    {:ok, _} =
      Content.apply_document_block_op(
        "drafts." <> @doc_id,
        @type_name,
        %{"op" => "remove-block", "id" => category()["id"]},
        @dataset
      )

    {:ok, view, _} = live(conn, path())
    open_beta(view)

    html =
      view
      |> element(~s([data-test-id="paper-add-property"]))
      |> render_submit(%{"fieldName" => "category", "if_rev" => stored().rev})

    assert choices_in(html, @select) == [
             {"", "Select…"},
             {"News", "News"},
             {"essay", "Long read"}
           ]

    assert has_element?(view, @select <> ~s( option[value=""][selected]))
    block = category()
    refute Map.has_key?(block, "options")

    patch_value(view, block["id"], "essay")
    assert stored().content["category"] == "essay"
    assert category()["value"] == "essay"
  end

  defp patch_value(view, id, value) do
    render_hook(view, "paper-op", %{
      "request_id" => Ecto.UUID.generate(),
      "if_rev" => stored().rev,
      "op" => "patch-block",
      "id" => id,
      "patch" => %{"value" => value}
    })
  end

  defp path, do: scoped_studio("/d/#{@dataset}/studio/#{@type_name}/#{@doc_id}")

  defp open_beta(view),
    do: view |> element(~s([data-test-id="editor-mode-beta"])) |> render_click()

  defp choices_in(html, selector) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query(selector <> " option")
    |> Enum.map(fn option ->
      [value] = LazyHTML.attribute(option, "value")
      {value, String.trim(LazyHTML.text(option))}
    end)
  end

  defp stored do
    {:ok, doc} = Content.get_document("drafts." <> @doc_id, @type_name, @dataset)
    doc
  end

  defp category, do: Enum.find(stored().content["blocks"], &(&1["fieldName"] == "category"))

  defp create(options, category \\ "essay") do
    schema(options)

    {:ok, _} =
      Content.create_document(
        @type_name,
        %{
          "doc_id" => @doc_id,
          "title" => "Reading",
          "content" => %{"title" => "Reading", "category" => category}
        },
        @dataset
      )
  end

  defp schema(options) do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Publication",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{
              "name" => "category",
              "type" => "select",
              "title" => "Category",
              "options" => options
            },
            %{"name" => "body", "type" => "richText"}
          ],
          "layout" => [
            %{"kind" => "field", "name" => "title"},
            %{"kind" => "field", "name" => "category"},
            %{"kind" => "region", "name" => "body"}
          ]
        },
        @dataset
      )
  end
end
