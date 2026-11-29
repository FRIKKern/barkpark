defmodule BarkparkWeb.Studio.DeskDocFrameShapeTest do
  @moduledoc """
  The form a desk document pane loads in, from the schema alone
  (`Desk.DocFrame.shape/1`, task-701530cce0789b8f): the Title row, then each
  field the All fields tab shows, in schema order, with a bone per field kind;
  a fieldset is its legend over all its fields, a v1 object one block.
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

  defp rows(shape) do
    Enum.map(shape.rows, fn
      %{kind: :set, rows: inner} = set -> {set.label, :set, Enum.map(inner, &{&1.label, &1.kind})}
      row -> {row.label, row.kind}
    end)
  end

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
             {"Headline", :line},
             {"Slug", :line},
             {"Summary", :text},
             {"Body", :rich},
             {"Cover", :box},
             {"Tags", :rows},
             {"Author", :chip},
             {"Featured", :switch},
             {"Meta", :set, [{"Kicker", :line}, {"Byline", :line}]},
             {"Search", :block}
           ]

    assert shape.title == "Frame posts", "the type's name, over the big title"

    # A group whose only field is hidden has no tab, as the editor draws it.
    assert shape.tabs == ["Content", "SEO"]
  end

  test "a v1 object is one block; hidden and conditional fields left out" do
    schema =
      stored("frame_note", %{
        "title" => "Frame notes",
        "fields" => [
          %{
            "name" => "seo",
            "title" => "Search",
            "type" => "object",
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
    assert rows(DocFrame.shape(schema)) == [{"Title", :line}, {"Search", :block}]

    assert DocFrame.shape(schema).tabs == []
  end

  test "a long schema stops at twelve rows" do
    fields = for i <- 1..30, do: %{"name" => "f#{i}", "title" => "Field #{i}", "type" => "string"}
    shape = DocFrame.shape(stored("frame_long", %{"title" => "Frame longs", "fields" => fields}))

    assert length(shape.rows) == 12
    assert hd(shape.rows).label == "Title"
    assert List.last(shape.rows).label == "Field 11"
  end

  test "a fieldset the frame cannot place (folding, in columns) ends the rows" do
    for options <- [%{"collapsible" => true}, %{"collapsed" => true}, %{"columns" => 2}] do
      schema =
        stored("frame_fold", %{
          "title" => "Frame folds",
          "fieldsets" => [
            %{"name" => "open", "title" => "Open"},
            %{"name" => "meta", "title" => "Meta", "options" => options}
          ],
          "fields" => [
            %{"name" => "a", "title" => "A", "type" => "string", "fieldset" => "open"},
            %{"name" => "b", "title" => "B", "type" => "string", "fieldset" => "meta"},
            %{"name" => "c", "title" => "C", "type" => "string"}
          ]
        })

      assert rows(DocFrame.shape(schema)) == [{"Title", :line}, {"Open", :set, [{"A", :line}]}],
             inspect(options)
    end
  end

  test "a field whose input the frame cannot size ends the rows there" do
    f = fn name, type, extra ->
      Map.merge(%{"name" => name, "title" => name, "type" => type}, extra)
    end

    schema =
      stored("frame_stop", %{
        "title" => "Frame stops",
        "fields" => [
          f.("when", "datetime", %{}),
          f.("upload", "file", %{}),
          f.("doc", "portableDocument", %{}),
          f.("story", "portableText", %{}),
          f.("callout", "composite", %{"fields" => [f.("x", "string", %{})]}),
          f.("after", "string", %{})
        ]
      })

    assert rows(DocFrame.shape(schema)) == [
             {"Title", :line},
             {"when", :date},
             {"upload", :line},
             {"doc", :line},
             {"story", :rich}
           ]

    mixed = %{"type" => "array", "of" => [%{"type" => "block"}, %{"type" => "image"}]}
    assert DocFrame.kind(mixed) == nil, "blocks with other members: not measured"
    assert DocFrame.kind(%{"type" => "array", "options" => %{"layout" => "tags"}}) == nil
    assert DocFrame.kind(%{"type" => "arrayOf"}) == nil

    set =
      stored("frame_setstop", %{
        "title" => "Frame setstops",
        "fieldsets" => [%{"name" => "meta", "title" => "Meta"}],
        "fields" => [
          f.("a", "string", %{"fieldset" => "meta"}),
          f.("tint", "color", %{"fieldset" => "meta"}),
          f.("after", "string", %{})
        ]
      })

    assert rows(DocFrame.shape(set)) == [{"Title", :line}], "a set holding such a field"
  end

  test "a set's legend and fields count toward the twelve" do
    fields =
      for i <- 1..20,
          do: %{"name" => "f#{i}", "title" => "F#{i}", "type" => "string", "fieldset" => "all"}

    shape =
      DocFrame.shape(
        stored("frame_bigset", %{
          "title" => "Frame bigsets",
          "fieldsets" => [%{"name" => "all", "title" => "All"}],
          "fields" => fields
        })
      )

    [{"Title", :line}, {"All", :set, inner}] = rows(shape)
    assert length(inner) == 10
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
