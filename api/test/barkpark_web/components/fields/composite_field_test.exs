defmodule BarkparkWeb.Components.Fields.CompositeFieldTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Barkpark.Content.SchemaDefinition.Field
  alias BarkparkWeb.Components.FieldInputs
  alias BarkparkWeb.Components.Fields.{CompositeField, ObjectForm}
  alias BarkparkWeb.Studio.Plugins.Adapter

  test "Desk ids distinguish dotted field names and still point the labels to the inputs" do
    field = dotted_fields("string")
    doc = render_fields(field, %{desk_base: "/desk"})

    for {name, id} <- [{"Literal", "settings.a%2Eb"}, {"Nested", "settings.a.b"}] do
      assert [_] = Enum.to_list(LazyHTML.query(doc, ~s(input[value="#{name}"][id="#{id}"])))
      assert [_] = Enum.to_list(LazyHTML.query(doc, ~s(label[for="#{id}"])))
    end

    top_level = %{"name" => "settings.a.b", "type" => "string"}

    html =
      render_component(&FieldInputs.input/1, field: top_level, editor_form: %{}, id_prefix: "")

    assert html =~ ~s(id="settings%2Ea%2Eb")
    assert FieldInputs.label_target(top_level, %{}, "") == "settings%2Ea%2Eb"
  end

  test "switches outside arrays distinguish dotted field names without a row marker" do
    controls = object("controls", [%{"name" => "flag", "type" => "boolean"}])

    field =
      object("settings", [object("a.b", [controls]), object("a", [object("b", [controls])])])

    inputs =
      field
      |> render_fields(%{})
      |> LazyHTML.query(~s(input[type="checkbox"][data-switch-doc]))

    assert ["bp-switch-" <> encoded, "f-doc-settings-a-b-controls-controls-flag"] =
             LazyHTML.attribute(inputs, "id")

    assert encoded |> Base.url_decode64!(padding: false) |> Jason.decode!() ==
             ["settings", "a.b", "controls", "flag"]

    assert LazyHTML.attribute(inputs, "data-switch-row") == []
  end

  test "dotted names under different parents have unique ids in a block dialog" do
    flag = %{"name" => "is.active", "type" => "boolean"}
    array = %{"name" => "a.b", "type" => "arrayOf", "of" => object("row", [])}
    field = object("settings", [object("x", [flag, array]), object("y", [flag, array])])
    shared = %{"is.active" => true, "a.b" => [%{"_key" => "same"}]}

    doc =
      render_component(&ObjectForm.block_dialog/1,
        dialog: %{
          type: "settings",
          key: "block",
          title: "Settings",
          member: Adapter.field_struct(field),
          value: %{"x" => shared, "y" => shared}
        }
      )
      |> LazyHTML.from_fragment()

    for {selector, prefix} <- [
          {"input[type=checkbox]", "f-"},
          {"fieldset.bp-field-array", "bp-array-"},
          {"details.bp-array-item", "bp-item-"}
        ] do
      assert [x, y] = doc |> LazyHTML.query(selector) |> LazyHTML.attribute("id")
      assert String.starts_with?(x, prefix)
      assert String.starts_with?(y, prefix)
      assert x =~ "-x-"
      assert y =~ "-y-"
      refute x == y
    end
  end

  test "dotted array fieldsets and object tabs use their segment ids" do
    array = %{"name" => "rows", "type" => "arrayOf", "of" => %{"type" => "string"}}
    literal = object("a.b", [array]) |> Map.put("groups", [%{"name" => "main"}])
    doc = render_fields(object("settings", [literal]), %{})

    for {selector, prefix, path} <- [
          {"fieldset.bp-field-array", "bp-array-:", ~w(settings a.b rows)},
          {"[phx-hook=BarkparkFieldGroups]", "bp-obj-tabs-:", ~w(settings a.b)}
        ] do
      id = prefix <> Base.url_encode64(Jason.encode!(path), padding: false)
      assert [^id] = doc |> LazyHTML.query(selector) |> LazyHTML.attribute("id")
    end
  end

  # The picker's wrapper goes with its row, and its inputs are not patched: the
  # wrapper says which place the row has, and bp-rt-rename.js gives them the name.
  test "a row's image keeps its wrapper when the row moves, and the wrapper names the new place" do
    picture = %{"name" => "pic", "type" => "image"}
    field = %{"name" => "items", "type" => "arrayOf", "of" => object("item", [picture])}

    [r1, r2, r3] =
      for n <- 1..3,
          do: %{"_key" => "r#{n}", "pic" => %{"url" => "/#{n}.png", "assetId" => "a#{n}"}}

    places = fn rows ->
      wraps =
        field
        |> render_fields(%{desk_base: "/desk", editor_form: %{"items" => rows}})
        |> LazyHTML.query(~s([id^="bp-mp-wrap-"]))

      ids = LazyHTML.attribute(wraps, "id")
      ids |> Enum.zip(LazyHTML.attribute(wraps, "data-pick-subfield")) |> Map.new()
    end

    drawn = places.([r1, r2, r3])
    assert drawn |> Map.values() |> Enum.sort() == for(i <- 0..2, do: "doc[items][#{i}].pic")
    {wrap, _place} = Enum.find(drawn, fn {_wrap, place} -> place == "doc[items][1].pic" end)

    assert places.([r2, r3])[wrap] == "doc[items][0].pic"
    assert places.([r3, r1, r2])[wrap] == "doc[items][2].pic"
  end

  # Two rows without a picture hold the same value. Named by its place, the picker
  # stayed in the place, and a picture chosen for one row went to the other.
  test "in the classic view an empty row's image goes with its row too" do
    picture = %{"name" => "pic", "type" => "image"}
    field = %{"name" => "items", "type" => "arrayOf", "of" => object("item", [picture])}
    [r1, r2] = [%{"_key" => "r1"}, %{"_key" => "r2"}]

    wrap_at = fn rows, place ->
      field
      |> render_fields(%{editor_form: %{"items" => rows}})
      |> LazyHTML.query(~s([data-pick-subfield="#{place}"]))
      |> LazyHTML.attribute("id")
    end

    assert [first] = wrap_at.([r1, r2], "doc[items][0].pic")
    assert [second] = wrap_at.([r1, r2], "doc[items][1].pic")
    refute first == second
    assert wrap_at.([r2, r1], "doc[items][0].pic") == [second]
    assert wrap_at.([r2, r1], "doc[items][1].pic") == [first]
  end

  defp dotted_fields(type) do
    object("settings", [
      %{"name" => "a.b", "type" => type},
      object("a", [%{"name" => "b", "type" => type}])
    ])
  end

  defp object(name, fields), do: %{"name" => name, "type" => "composite", "fields" => fields}

  defp render_fields(field, extra) do
    assigns = %{
      dataset: "production",
      editor_doc: %{doc_id: "post-1", type: "post"},
      editor_form: %{"settings" => %{"a.b" => "Literal", "a" => %{"b" => "Nested"}}}
    }

    assigns
    |> Map.merge(extra)
    |> Adapter.render(field)
    |> Phoenix.HTML.Safe.to_iodata()
    |> IO.iodata_to_binary()
    |> LazyHTML.from_fragment()
  end

  describe "composite_field/1 — round-trip render" do
    test "renders fieldset with a label per sub-field and reflects values" do
      field = %Field{
        name: "address",
        type: "composite",
        title: "Address",
        fields: [
          %Field{name: "street", type: "string", title: "Street"},
          %Field{name: "city", type: "string", title: "City"}
        ]
      }

      html =
        render_component(&CompositeField.composite_field/1, %{
          field: field,
          value: %{"street" => "Karl Johans gate 1", "city" => "Oslo"},
          on_change: "form_change"
        })

      assert html =~ ~s(data-field-type="composite")
      assert html =~ ~s(data-field-name="address")
      assert html =~ "Address"
      assert html =~ "Street"
      assert html =~ "City"
      assert html =~ "Karl Johans gate 1"
      assert html =~ "Oslo"
      # phx-change wired through to leaves
      assert html =~ ~s(phx-change="form_change")
    end

    test "an image SUBFIELD renders the media picker with hotspot/alt opt-ins, not a text input (Gyldendal E1)" do
      field = %Field{
        name: "cover",
        type: "composite",
        fields: [
          %Field{
            name: "image",
            type: "image",
            title: "Bilde",
            raw: %{"hotspot" => true, "alt" => true}
          },
          %Field{name: "credit", type: "string", title: "Credit"}
        ]
      }

      html =
        render_component(&CompositeField.composite_field/1, %{
          field: field,
          value: %{
            "image" => %{"url" => "/x.png", "assetId" => "a1", "focalX" => 0.5},
            "credit" => "c"
          }
        })

      assert html =~ ~r{<bp-media-picker[^>]*value="\{[^"]*focalX[^"]*\}"[^>]*>}
      assert html =~ ~r{<bp-media-picker[^>]*\shotspot[^>]*>}
      assert html =~ ~r{<bp-media-picker[^>]*\salt[^>]*>}

      assert html =~
               ~r{<input type="hidden"[^>]*name="(image|[^"]*\[image\])"[^>]*value="\{[^"]*focalX[^"]*\}"}

      assert html =~ ~r{phx-hook="BarkparkFieldBridge"}
      refute html =~ ~r{<input[^>]*type="text"[^>]*name="(image|[^"]*\[image\])"}
    end

    test "round-trips: rendered values match input value map keys" do
      field = %Field{
        name: "person",
        type: "composite",
        fields: [
          %Field{name: "given", type: "string"},
          %Field{name: "family", type: "string"}
        ]
      }

      input = %{"given" => "Frikk", "family" => "Bolla"}

      html =
        render_component(&CompositeField.composite_field/1, %{
          field: field,
          value: input
        })

      # Each sub-field's value attribute round-trips faithfully
      assert html =~ ~s(value="Frikk")
      assert html =~ ~s(value="Bolla")
    end

    test "renders inline error span per sub-field" do
      field = %Field{
        name: "person",
        type: "composite",
        fields: [
          %Field{name: "given", type: "string"},
          %Field{name: "family", type: "string"}
        ]
      }

      html =
        render_component(&CompositeField.composite_field/1, %{
          field: field,
          value: %{},
          errors: %{"given" => ["is required"]}
        })

      assert html =~ ~s(class="error")
      assert html =~ "is required"
      assert html =~ ~s(data-error-for="given")
    end

    # Gyldendal parity E1.11 — a `check_tree/3` subtree: the subfield's own
    # findings render under it, a nested composite's under ITS subfield, and
    # warnings ride the same shape with their own marker.
    test "nested error and warning subtrees render under the subfield they name" do
      field = %Field{
        name: "seo",
        type: "composite",
        fields: [
          %Field{name: "description", type: "text"},
          %Field{
            name: "image",
            type: "composite",
            fields: [%Field{name: "alt", type: "string"}]
          }
        ]
      }

      html =
        render_component(&CompositeField.composite_field/1, %{
          field: field,
          value: %{"description" => "x", "image" => %{}},
          errors: %{"image" => %{"alt" => ["Required"], __self__: ["expected an object"]}},
          warnings: %{"description" => ["Beskrivelsen bør være under 300 tegn."]}
        })

      assert html =~ ~s(data-warning-for="description">Beskrivelsen bør være under 300 tegn.<)
      assert html =~ ~s(data-error-for="image">expected an object<)
      assert html =~ ~s(data-error-for="alt">Required<)
      refute html =~ "__self__"
    end

    test "title falls back to humanized name when title is absent" do
      field = %Field{
        name: "shipping_address",
        type: "composite",
        fields: [%Field{name: "street", type: "string"}]
      }

      html = render_component(&CompositeField.composite_field/1, %{field: field})
      assert html =~ "Shipping Address"
    end

    test "marks the nesting levels of the fieldset and open details" do
      field = %Field{
        name: "outer",
        type: "composite",
        fields: [
          %Field{
            name: "inner",
            type: "composite",
            fields: [%Field{name: "leaf", type: "string"}]
          }
        ]
      }

      html =
        render_component(&CompositeField.composite_field/1, %{
          field: field,
          path: "doc[outer]",
          value: %{"inner" => %{"leaf" => "deeply nested"}}
        })

      refute html =~ "data-depth="

      doc = LazyHTML.from_fragment(html)
      outer = LazyHTML.query(doc, ~s(fieldset[data-field-name="outer"]))
      inner = LazyHTML.query(outer, ~s(details[open][data-field-name="inner"]))

      assert LazyHTML.attribute(outer, "data-level") == ["1"]
      assert LazyHTML.attribute(inner, "data-level") == ["2"]
      assert html =~ "deeply nested"
    end
  end

  describe "text subfield rows" do
    defp text_sub_rows(sub) do
      field = %Field{name: "seo", type: "composite", fields: [sub]}
      html = render_component(&CompositeField.composite_field/1, %{field: field, value: %{}})
      [_, rows] = Regex.run(~r{<textarea[^>]*rows="([^"]*)"}, html)
      rows
    end

    test "rows on the subfield (kept in raw) sets the textarea height" do
      sub = %Field{name: "description", type: "text", raw: %{"type" => "text", "rows" => 2}}
      assert text_sub_rows(sub) == "2"
    end

    test "options.rows sets it too" do
      sub = %Field{name: "description", type: "text", options: %{"rows" => 5}}
      assert text_sub_rows(sub) == "5"
    end

    test "a non-integer rows falls back to 3" do
      sub = %Field{name: "description", type: "text", raw: %{"rows" => "x"}}
      assert text_sub_rows(sub) == "3"
    end
  end
end
