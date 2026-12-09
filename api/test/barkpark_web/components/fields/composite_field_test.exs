defmodule BarkparkWeb.Components.Fields.CompositeFieldTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias BarkparkWeb.Components.Fields.CompositeField
  alias Barkpark.Content.SchemaDefinition.Field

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
