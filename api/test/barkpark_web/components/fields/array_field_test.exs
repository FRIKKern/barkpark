defmodule BarkparkWeb.Components.Fields.ArrayFieldTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias BarkparkWeb.Components.Fields.ArrayField
  alias Barkpark.Content.SchemaDefinition.Field
  alias BarkparkWeb.Studio.Plugins.Adapter

  @switch_fixture Path.expand(
                    "../../../../assets/paper-editor-host-tests/fixtures/nested-switch-rows.json",
                    __DIR__
                  )

  test "the host fixture keeps literal dotted field names distinct from nested paths" do
    settings = object("settings", [%{"name" => "flag", "type" => "boolean"}])
    rows = %{"name" => "rows", "type" => "arrayOf", "of" => [object("row", [settings])]}
    before = %{"_type" => "row", "_key" => "first", "settings" => %{"flag" => false}}
    target = put_in(before["_key"], "target")
    shared = %{"rows" => [put_in(before["_key"], "k")]}

    settings_with_arrays =
      object("settings", [object("a.b", [rows]), object("a", [object("b", [rows])])])

    [literal, nested] =
      switch_rows(settings_with_arrays, %{"a.b" => shared, "a" => %{"b" => shared}})

    literal_identity = switch_identity(literal)
    nested_identity = switch_identity(nested)

    assert literal_identity == ["settings", "a.b", "rows", ["k"], "settings", "flag"]
    assert nested_identity == ["settings", "a", "b", "rows", ["k"], "settings", "flag"]
    refute literal_identity == nested_identity

    assert ["bp-switch-" <> _ = literal_id] = switch_attribute(literal, "id")
    assert ["bp-switch-" <> _ = nested_id] = switch_attribute(nested, "id")
    refute literal_id == nested_id

    refute literal["id"] == nested["id"]
    assert nested["id"] == "bp-item-rowsdoc-settings-a-b-rows-k-k"

    fixture = %{
      "beforeMove" => switch_rows(rows, [before, target]),
      "afterMove" => switch_rows(rows, [target]),
      "beforeFlip" => [literal],
      "afterFlip" => [nested]
    }

    assert Jason.decode!(File.read!(@switch_fixture)) == fixture
  end

  test "literal dotted array paths keep distinct ids for keyless rows too" do
    row = %{"name" => "row", "type" => "composite", "fields" => []}
    array = %{"name" => "rows", "type" => "arrayOf", "of" => row}
    field = object("settings", [object("a.b", [array]), object("a", [object("b", [array])])])
    shared = %{"rows" => [%{}, %{}]}
    value = %{"a.b" => shared, "a" => %{"b" => shared}}

    ids = Enum.map(switch_rows(field, value), & &1["id"])

    assert [_, _, "bp-item-rowsdoc-settings-a-b-rows-0", "bp-item-rowsdoc-settings-a-b-rows-1"] =
             ids

    assert length(Enum.uniq(ids)) == 4
  end

  defp object(name, fields), do: %{"name" => name, "type" => "composite", "fields" => fields}

  defp switch_identity(row) do
    [identity] = switch_attribute(row, "data-switch-row")
    Jason.decode!(identity)
  end

  defp switch_attribute(%{"inputs" => html}, attribute) do
    html
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("input[type=checkbox]")
    |> LazyHTML.attribute(attribute)
  end

  defp switch_rows(field, value) do
    assigns = %{
      dataset: "production",
      editor_doc: %{doc_id: "post-1", type: "post"},
      editor_form: %{field["name"] => value}
    }

    html =
      Adapter.render(assigns, field) |> Phoenix.HTML.Safe.to_iodata() |> IO.iodata_to_binary()

    for row <- LazyHTML.query(LazyHTML.from_fragment(html), "details.bp-array-item") do
      [id] = LazyHTML.attribute(row, "id")
      inputs = row |> LazyHTML.query("input") |> LazyHTML.to_html()
      %{"id" => id, "inputs" => inputs}
    end
  end

  # The task schema's acceptance_criteria shape — the checklist badge trigger.
  defp criteria_field do
    %Field{
      name: "acceptance_criteria",
      type: "arrayOf",
      ordered: true,
      of: %Field{
        name: "criterion",
        type: "composite",
        fields: [
          %Field{name: "criterion", type: "text"},
          %Field{name: "met", type: "boolean"},
          %Field{name: "evidence", type: "string"}
        ]
      }
    }
  end

  describe "array up/down persistence" do
    test "move_up at index 2 in a 3-element list yields [a, c, b]" do
      assert ["a", "c", "b"] = ArrayField.move_up(["a", "b", "c"], 2)
    end

    test "chained move_up then move_down — sequence persists faithfully" do
      list = ["a", "b", "c"]
      after_up = ArrayField.move_up(list, 2)
      assert ["a", "c", "b"] = after_up

      after_down = ArrayField.move_down(after_up, 0)
      assert ["c", "a", "b"] = after_down
    end

    test "move_up at index 0 is a no-op" do
      assert ["a", "b", "c"] = ArrayField.move_up(["a", "b", "c"], 0)
    end

    test "move_down at last index is a no-op" do
      assert ["a", "b", "c"] = ArrayField.move_down(["a", "b", "c"], 2)
    end

    test "move_up out of range is a no-op" do
      assert ["a"] = ArrayField.move_up(["a"], 5)
    end

    test "add_row appends" do
      assert ["a", "b", "c"] = ArrayField.add_row(["a", "b"], "c")
    end

    test "remove_row drops the indexed element" do
      assert ["a", "c"] = ArrayField.remove_row(["a", "b", "c"], 1)
    end
  end

  describe "array_field/1 — nested findings (Gyldendal parity E1.11)" do
    test "a row's subfield error and a row-level warning render inside that row" do
      field = %Field{
        name: "banners",
        type: "arrayOf",
        of: %Field{
          name: "item",
          type: "composite",
          fields: [%Field{name: "title", type: "string"}]
        }
      }

      html =
        render_component(&ArrayField.array_field/1, %{
          field: field,
          value: [%{"title" => "ok"}, %{"title" => ""}],
          errors: %{1 => %{"title" => ["Required"]}},
          warnings: %{0 => ["Maks 4 bilder anbefalt."]}
        })

      assert html =~ ~r/data-row-index="1".*data-error-for="title">Required</s
      refute html =~ ~r/data-row-index="0"[^\n]*?data-error-for="title"/
      assert html =~ ~s(data-warning-for-row="0">Maks 4 bilder anbefalt.<)
    end
  end

  describe "array_field/1 — render" do
    test "unseeded switches in keyless and duplicate-key rows have empty markers" do
      field = %Field{
        name: "rows",
        type: "arrayOf",
        of: %Field{
          name: "row",
          type: "composite",
          fields: [%Field{name: "flag", type: "boolean"}]
        }
      }

      switches =
        render_component(&ArrayField.array_field/1, %{
          field: field,
          switch_doc: "post-1",
          value: [%{"flag" => false}, %{"_key" => "dup"}, %{"_key" => "dup"}]
        })
        |> LazyHTML.from_fragment()
        |> LazyHTML.query(~s(input[type=checkbox][data-switch-doc="post-1"]))

      assert Enum.map(switches, &LazyHTML.attribute(&1, "data-switch-row")) == [[""], [""], [""]]
    end

    test "text rows preserve line breaks, including an empty first line, in Classic and Desk" do
      item = %Field{name: "note", type: "text", raw: %{"rows" => 4}}
      field = %Field{name: "notes", type: "arrayOf", of: item, ordered: true}
      values = ["First\nSecond", "\nSecond"]

      for base <- [nil, "notes"] do
        rows =
          render_component(&ArrayField.array_field/1, %{
            field: field,
            path: "doc[notes]",
            id_base: base,
            value: values
          })
          |> LazyHTML.from_fragment()
          |> LazyHTML.query("textarea.bp-input.bp-textarea[rows='4']")

        assert Enum.map(rows, &LazyHTML.text/1) == values
        assert LazyHTML.attribute(rows, "name") == ["doc[notes][0]", "doc[notes][1]"]
        assert LazyHTML.attribute(rows, "aria-label") == ["Notes 1", "Notes 2"]
      end
    end

    test "string rows stay single-line" do
      field = %Field{name: "tags", type: "arrayOf", of: %Field{name: "tag", type: "string"}}

      input =
        render_component(&ArrayField.array_field/1, %{field: field, value: ["Oak"]})
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("input.bp-input[type=text]")

      assert LazyHTML.attribute(input, "value") == ["Oak"]
    end

    test "ordered:true renders up/down buttons with phx-click events" do
      field = %Field{
        name: "tags",
        type: "arrayOf",
        ordered: true,
        of: %Field{name: "tag", type: "string"}
      }

      html =
        render_component(&ArrayField.array_field/1, %{
          field: field,
          value: ["alpha", "beta", "gamma"],
          on_reorder: "array_op"
        })

      assert html =~ ~s(data-ordered="true")
      assert html =~ ~s(phx-click="array_op")
      assert html =~ ~s(phx-value-action="move_up")
      assert html =~ ~s(phx-value-action="move_down")
      assert html =~ ~s(phx-value-action="remove_row")
      assert html =~ ~s(phx-value-action="add_row")
      # First row's up button is disabled
      assert html =~
               ~r/phx-value-action="move_up"[^>]*phx-value-field="tags"[^>]*phx-value-index="0"[^>]*disabled/

      # Last row's down button is disabled
      assert html =~ ~r/phx-value-action="move_down"[^>]*phx-value-index="2"[^>]*disabled/
    end

    test "ordered:false hides up/down buttons" do
      field = %Field{
        name: "tags",
        type: "arrayOf",
        ordered: false,
        of: %Field{name: "tag", type: "string"}
      }

      html =
        render_component(&ArrayField.array_field/1, %{
          field: field,
          value: ["alpha", "beta"]
        })

      refute html =~ ~s(phx-value-action="move_up")
      refute html =~ ~s(phx-value-action="move_down")
      # Add and remove are still present
      assert html =~ ~s(phx-value-action="add_row")
      assert html =~ ~s(phx-value-action="remove_row")
    end

    test "renders inline row error" do
      field = %Field{
        name: "tags",
        type: "arrayOf",
        ordered: true,
        of: %Field{name: "tag", type: "string"}
      }

      html =
        render_component(&ArrayField.array_field/1, %{
          field: field,
          value: ["alpha"],
          errors: %{0 => ["too short"]}
        })

      assert html =~ "too short"
      assert html =~ ~s(data-error-for-row="0")
    end

    test "checklist progress badge: composite with boolean `met` shows m/n met (lvw-t6)" do
      field = criteria_field()

      html =
        render_component(&ArrayField.array_field/1, %{
          field: field,
          value: [
            %{"criterion" => "a", "met" => true, "evidence" => "sha"},
            %{"criterion" => "b", "met" => false},
            # garbage met counts as UNMET, never crashes (wire §4)
            %{"criterion" => "c", "met" => "yes"}
          ]
        })

      assert html =~ ~s(class="bp-array-progress")
      assert html =~ ~s(data-met="1")
      assert html =~ ~s(data-total="3")
      assert html =~ "1/3 met"
    end

    test "checklist badge OMITTED for an empty list (never 0/0)" do
      html =
        render_component(&ArrayField.array_field/1, %{
          field: criteria_field(),
          value: []
        })

      refute html =~ "bp-array-progress"
      refute html =~ "0/0"
    end

    test "no badge on a non-checklist arrayOf" do
      field = %Field{
        name: "tags",
        type: "arrayOf",
        ordered: true,
        of: %Field{name: "tag", type: "string"}
      }

      html =
        render_component(&ArrayField.array_field/1, %{
          field: field,
          value: ["alpha"]
        })

      refute html =~ "bp-array-progress"
    end

    test "no badge when the composite has `met` but non-boolean type" do
      field = %Field{
        name: "steps",
        type: "arrayOf",
        ordered: true,
        of: %Field{
          name: "step",
          type: "composite",
          fields: [%Field{name: "met", type: "string"}]
        }
      }

      html =
        render_component(&ArrayField.array_field/1, %{
          field: field,
          value: [%{"met" => "true"}]
        })

      refute html =~ "bp-array-progress"
    end

    test "no-drag: emits no JS hook attribute" do
      # Decision 13 — no Sortable.js, no `phx-hook`. Pure server round-trip.
      field = %Field{
        name: "tags",
        type: "arrayOf",
        ordered: true,
        of: %Field{name: "tag", type: "string"}
      }

      html =
        render_component(&ArrayField.array_field/1, %{
          field: field,
          value: ["alpha", "beta"]
        })

      refute html =~ "phx-hook"
      refute html =~ "Sortable"
    end
  end
end
