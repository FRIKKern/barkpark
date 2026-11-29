defmodule BarkparkWeb.Studio.DeskDocFrameShapeTest do
  @moduledoc """
  The form a desk document pane loads in, from the schema alone
  (`Desk.DocFrame.shape/1`, task-701530cce0789b8f): the Title row, then each
  field the All fields tab shows, in schema order, with a bone per field kind.
  Read back from a stored schema, so the shape is the one the desk reads
  (`Content.list_schemas/2`), not a map written for the test.
  """
  use Barkpark.DataCase, async: false

  alias Barkpark.Content
  alias BarkparkWeb.Studio.Desk.DocFrame

  @dataset "production"

  defp stored(name, schema) do
    {:ok, _} =
      Content.upsert_schema(
        Map.merge(%{"name" => name, "visibility" => "public"}, schema),
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()

    Content.list_schemas(@dataset, workspace_id: ws.id, project_id: proj.id)
    |> Enum.find(&(&1.name == name))
  end

  defp rows(shape), do: Enum.map(shape.rows, &{&1.label, &1.kind, &1.depth})

  test "the Title row, then each field in schema order with its kind" do
    schema =
      stored("frame_post", %{
        "title" => "Frame posts",
        "groups" => [
          %{"name" => "content", "title" => "Content"},
          %{"name" => "seo", "title" => "SEO"},
          %{"name" => "empty", "title" => "Nothing shown"}
        ],
        "fieldsets" => [%{"name" => "meta", "title" => "Meta"}],
        "fields" => [
          %{"name" => "title", "title" => "Headline", "type" => "string", "group" => "content"},
          %{"name" => "slug", "title" => "Slug", "type" => "slug", "group" => "content"},
          %{"name" => "summary", "title" => "Summary", "type" => "text"},
          %{
            "name" => "body",
            "title" => "Body",
            "type" => "array",
            "of" => [%{"type" => "block"}]
          },
          %{"name" => "cover", "title" => "Cover", "type" => "image"},
          %{
            "name" => "tags",
            "title" => "Tags",
            "type" => "array",
            "of" => [%{"type" => "string"}]
          },
          %{
            "name" => "author",
            "title" => "Author",
            "type" => "reference",
            "to" => [%{"type" => "author"}]
          },
          %{"name" => "featured", "title" => "Featured", "type" => "boolean"},
          %{"name" => "kicker", "title" => "Kicker", "type" => "string", "fieldset" => "meta"},
          %{"name" => "byline", "title" => "Byline", "type" => "string", "fieldset" => "meta"},
          %{
            "name" => "seo",
            "title" => "Search",
            "type" => "object",
            "group" => "seo",
            "fields" => [
              %{"name" => "metaTitle", "title" => "Meta title", "type" => "string"},
              %{"name" => "metaDescription", "title" => "Meta description", "type" => "text"},
              %{"name" => "noindex", "title" => "No index", "type" => "boolean"}
            ]
          },
          %{
            "name" => "secret",
            "title" => "Secret",
            "type" => "string",
            "hidden" => true,
            "group" => "empty"
          },
          %{
            "name" => "reason",
            "title" => "Reason",
            "type" => "string",
            "visibleWhen" => %{"field" => "featured", "operator" => "eq", "value" => true}
          }
        ]
      })

    shape = DocFrame.shape(schema)

    assert rows(shape) == [
             {"Headline", :line, 0},
             {"Slug", :line, 0},
             {"Summary", :text, 0},
             {"Body", :rich, 0},
             {"Cover", :box, 0},
             {"Tags", :rows, 0},
             {"Author", :chip, 0},
             {"Featured", :switch, 0},
             {"Meta", :group, 0},
             {"Kicker", :line, 1},
             {"Byline", :line, 1},
             {"Search", :block, 0}
           ]

    # A group whose only field is hidden has no tab, as the editor draws it.
    assert shape.tabs == ["Content", "SEO"]
  end

  test "a composite's first fields; hidden and conditional fields left out" do
    schema =
      stored("frame_note", %{
        "title" => "Frame notes",
        "fields" => [
          %{
            "name" => "seo",
            "title" => "Search",
            "type" => "composite",
            "fields" => [
              %{"name" => "gone", "title" => "Gone", "type" => "string", "hidden" => true},
              %{"name" => "metaTitle", "title" => "Meta title", "type" => "string"},
              %{"name" => "metaDescription", "title" => "Meta description", "type" => "text"},
              %{"name" => "noindex", "title" => "No index", "type" => "boolean"}
            ]
          },
          %{"name" => "secret", "title" => "Secret", "type" => "string", "hidden" => true},
          %{
            "name" => "reason",
            "title" => "Reason",
            "type" => "string",
            "visibleWhen" => %{"field" => "seo", "operator" => "non_empty"}
          }
        ]
      })

    # No title field and no list preview title: the editor's synthetic Title.
    # The editor draws a v2 composite as a fieldset, one input per sub-field
    # (`CompositeField`), so the frame shows its legend over its first fields.
    assert rows(DocFrame.shape(schema)) == [
             {"Title", :line, 0},
             {"Search", :group, 0},
             {"Meta title", :line, 1},
             {"Meta description", :text, 1}
           ]

    assert DocFrame.shape(schema).tabs == []
  end

  test "a v1 object is one block, and a portableDocument one line, as the editor draws them" do
    schema =
      stored("frame_raw", %{
        "title" => "Frame raws",
        "fields" => [
          %{
            "name" => "claim",
            "title" => "Claim",
            "type" => "object",
            "fields" => [%{"name" => "worker", "title" => "Worker", "type" => "string"}]
          },
          %{"name" => "body", "title" => "Body", "type" => "portableDocument"}
        ]
      })

    # A v1 object is a read-only JSON <pre> with no inputs inside
    # (`FieldInputs.input/1`, the "array"/"object" clause); a portableDocument
    # has no input of its own and takes the plain text input.
    assert rows(DocFrame.shape(schema)) == [
             {"Title", :line, 0},
             {"Claim", :block, 0},
             {"Body", :line, 0}
           ]
  end

  test "a long schema stops at twelve rows" do
    fields = for i <- 1..30, do: %{"name" => "f#{i}", "title" => "Field #{i}", "type" => "string"}
    shape = DocFrame.shape(stored("frame_long", %{"title" => "Frame longs", "fields" => fields}))

    assert length(shape.rows) == 12
    assert hd(shape.rows).label == "Title"
    assert List.last(shape.rows).label == "Field 11"
  end

  test "no schema, no shape" do
    assert DocFrame.shape(nil) == nil
  end

  test "a type with its own editor has no form shape: it loads in the bones" do
    fields = [%{"name" => "title", "title" => "Title", "type" => "string"}]

    for name <- ~w(paper session sheet graph mediaAsset) do
      assert DocFrame.shape(%{name: name, fields: fields}) == nil, name
    end

    assert DocFrame.shape(%{name: "frame_any", fields: fields}).rows != []
  end
end
