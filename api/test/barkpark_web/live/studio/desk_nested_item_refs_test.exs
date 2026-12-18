defmodule BarkparkWeb.Studio.DeskNestedItemRefsTest do
  @moduledoc """
  task-4293034688578ed6 (#26813 review). An item preview on the desk shows
  its doc link's target by title (`Desk.ItemRefs`), not by id, when the
  array is nested too: an array inside an object array's item, and an
  array inside an object field. The targets are read for the viewer, so a
  target the viewer may not read still shows its id.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy
  alias BarkparkWeb.Studio.Desk.ItemRefs

  @dataset "production"
  @form "[data-pane-editing] #editor-form"

  defp links(post) do
    %{
      "name" => "links",
      "title" => "Links",
      "type" => "arrayOf",
      "of" => %{
        "type" => "composite",
        "preview" => %{"title" => "label", "subtitle" => "target"},
        "fields" => [
          %{"name" => "label", "title" => "Label", "type" => "string"},
          %{
            "name" => "target",
            "title" => "Target",
            "type" => "reference",
            "to" => [%{"type" => post}]
          }
        ]
      }
    }
  end

  defp fields(post) do
    [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      %{
        "name" => "sections",
        "title" => "Sections",
        "type" => "arrayOf",
        "of" => %{
          "type" => "composite",
          "preview" => %{"title" => "heading"},
          "fields" => [
            %{"name" => "heading", "title" => "Heading", "type" => "string"},
            links(post)
          ]
        }
      },
      %{"name" => "box", "title" => "Box", "type" => "composite", "fields" => [links(post)]}
    ]
  end

  defp link(key, label, id),
    do: %{"_key" => key, "label" => label, "target" => %{"_ref" => id}}

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "nrefs_#{n}"
    post = "nrefs_post_#{n}"
    first = "nrefs-first-#{n}"
    second = "nrefs-second-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => post,
          "title" => "Post",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Nested",
          "visibility" => "public",
          "fields" => fields(post)
        },
        @dataset
      )

    for {id, title} <- [{first, "Nested target one"}, {second, "Boxed target two"}] do
      {:ok, _} = Content.create_document(post, %{"doc_id" => id, "title" => title}, @dataset)
    end

    id = "nrefs-#{n}"

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => id,
          "title" => "Nested",
          "sections" => [
            %{
              "_key" => "s1",
              "heading" => "Intro",
              "links" => [link("l1", "Read more", "drafts." <> first)]
            }
          ],
          "box" => %{"links" => [link("b1", "See also", second)]}
        },
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "desk-nrefs-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "desk-nrefs", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok, conn: conn, desk: "#{root}/_desk/#{type};#{id}", first: first, second: second}
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp subtitles(view, scope) do
    view
    |> element(scope)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(".dk-item-preview .subtitle")
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
  end

  @nested ~s(#{@form} fieldset[data-field-name="sections"] fieldset[data-field-name="links"])
  @boxed ~s(#{@form} fieldset[data-field-name="box"] fieldset[data-field-name="links"])

  test "a doc link in an array inside an array item shows its target's title", c do
    {:ok, view, _html} = live(c.conn, c.desk)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, @form) end)

    assert eventually(fn -> subtitles(view, @nested) == ["Nested target one"] end),
           "nested preview: #{inspect(subtitles(view, @nested))}"

    refute view |> element(@nested) |> render() =~ ~s(<span class="subtitle">#{c.first})
  end

  test "a doc link in an array inside an object field shows its target's title", c do
    {:ok, view, _html} = live(c.conn, c.desk)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, @form) end)

    assert eventually(fn -> subtitles(view, @boxed) == ["Boxed target two"] end),
           "boxed preview: #{inspect(subtitles(view, @boxed))}"
  end

  test "ids/2 reads nested arrays and objects, and stops at its depth" do
    schema = %{fields: fields("post")}

    form = %{
      "sections" => [%{"links" => [link("l1", "a", "drafts.p-1")]}],
      "box" => %{"links" => [link("b1", "b", "p-2"), link("b2", "c", "p-1")]}
    }

    assert ItemRefs.ids(form, schema) == ["p-1", "p-2"]

    # An object nested past the walk's depth is not read.
    deep =
      Enum.reduce(1..12, links("post"), fn i, inner ->
        %{"name" => "o#{i}", "type" => "composite", "fields" => [inner]}
      end)

    value =
      Enum.reduce(1..12, %{"links" => [link("d", "d", "p-deep")]}, fn i, inner ->
        %{"o#{i}" => inner}
      end)

    assert ItemRefs.ids(value, %{fields: [deep]}) == []
    # The live refresh hears a save of the nested links' target type.
    assert ItemRefs.target_types(schema) == MapSet.new(["post"])
  end
end
