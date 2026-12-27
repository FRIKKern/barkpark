defmodule BarkparkWeb.Components.Fields.CodelistFieldTest do
  use Barkpark.DataCase, async: true

  import Phoenix.LiveViewTest

  alias BarkparkWeb.Components.Fields.CodelistField
  alias Barkpark.Content.Codelists
  alias Barkpark.Content.SchemaDefinition.Field

  describe "empty registry" do
    test "renders the 'no codelist registered' placeholder when no codelist is registered" do
      field = %Field{
        name: "role",
        type: "codelist",
        codelist_id: "ghost:does_not_exist",
        version: 73
      }

      html =
        render_component(&CodelistField.codelist_field/1, %{
          field: field,
          value: nil
        })

      assert html =~ "no codelist registered"
      assert html =~ "ghost:does_not_exist"
      assert html =~ ~s(data-codelist-empty="true")
      assert html =~ "disabled"
    end

    test "renders placeholder when the codelist row exists but has zero values" do
      {:ok, _} =
        Codelists.register("emptyplugin", "emptyplugin:dead_list", %{
          issue: "1",
          values: []
        })

      field = %Field{
        name: "role",
        type: "codelist",
        codelist_id: "emptyplugin:dead_list",
        version: 1
      }

      html =
        render_component(&CodelistField.codelist_field/1, %{
          field: field,
          value: nil,
          plugin_name: "emptyplugin"
        })

      assert html =~ "no codelist registered"
    end

    test "exposes the literal phrase as a public function for cross-test consistency" do
      assert CodelistField.empty_registry_phrase() == "no codelist registered"
    end
  end

  describe "populated registry" do
    setup do
      {:ok, _} =
        Codelists.register("onixedit", "onixedit:contributor_role", %{
          issue: "73",
          values: [
            %{
              code: "A01",
              position: 0,
              translations: [
                %{language: "eng", label: "By (author)"},
                %{language: "nob", label: "Av (forfatter)"}
              ]
            },
            %{
              code: "A02",
              position: 1,
              translations: [%{language: "eng", label: "With"}]
            },
            %{
              code: "B01",
              position: 2,
              translations: [%{language: "eng", label: "Edited by"}]
            }
          ]
        })

      :ok
    end

    test "renders one option per registered code with its label" do
      field = %Field{
        name: "role",
        type: "codelist",
        codelist_id: "onixedit:contributor_role",
        version: 73
      }

      html =
        render_component(&CodelistField.codelist_field/1, %{
          field: field,
          value: "A01",
          plugin_name: "onixedit"
        })

      # Codes appear
      assert html =~ "A01"
      assert html =~ "A02"
      assert html =~ "B01"
      # Labels appear (default fallback prefers nob → "Av (forfatter)" wins for A01)
      assert html =~ "Av (forfatter)"
      assert html =~ "With"
      assert html =~ "Edited by"
      # Selected option reflects the current value (selected attr may render as
      # bare `selected` or `selected="selected"` depending on HEEx renderer)
      assert html =~ ~r/value="A01"\s+selected/
      # Codelist version is exposed in a data attr
      assert html =~ ~s(data-codelist-version="73")
      # Empty placeholder is NOT rendered
      refute html =~ "no codelist registered"
    end

    # task-88ccab21dd4989e9: the combobox placeholder was the literal "Search …".
    # Over 100 flat codes render the <datalist> combobox, which carries it.
    test "the combobox placeholder reads in the Studio language" do
      {:ok, _} =
        Codelists.register("onixedit", "onixedit:big_flat", %{
          issue: "1",
          values:
            for i <- 1..101 do
              %{
                code: "C#{i}",
                position: i,
                translations: [%{language: "eng", label: "Code #{i}"}]
              }
            end
        })

      field = %Field{name: "big", type: "codelist", codelist_id: "onixedit:big_flat", version: 1}

      render = fn ->
        render_component(&CodelistField.codelist_field/1, %{
          field: field,
          value: "",
          plugin_name: "onixedit"
        })
      end

      assert render.() =~ ~s(data-codelist-combobox="true")
      assert render.() =~ ~s(placeholder="Search onixedit:onixedit:big_flat…")

      nb = Gettext.with_locale(BarkparkWeb.Gettext, "nb_NO", render)
      assert nb =~ ~s(placeholder="Søk i onixedit:onixedit:big_flat…")
    end

    # task-05710d91d03d7fc9: the editor's field label cannot point at this
    # control, so the select and the combobox had no accessible name at all
    # (axe select-name on Media "Role"). Each now carries the field title.
    test "the select and the combobox are named by the field title" do
      select =
        render_component(&CodelistField.codelist_field/1, %{
          field: %Field{
            name: "role",
            title: "Contributor role",
            type: "codelist",
            codelist_id: "onixedit:contributor_role",
            version: 73
          },
          value: nil,
          plugin_name: "onixedit"
        })

      assert select =~ ~r/<select[^>]*aria-label="Contributor role"/

      {:ok, _} =
        Codelists.register("onixedit", "onixedit:named_big", %{
          issue: "1",
          values:
            for i <- 1..101 do
              %{code: "N#{i}", position: i, translations: [%{language: "eng", label: "N #{i}"}]}
            end
        })

      combobox =
        render_component(&CodelistField.codelist_field/1, %{
          field: %Field{name: "series_code", type: "codelist", codelist_id: "onixedit:named_big"},
          value: "",
          plugin_name: "onixedit"
        })

      assert combobox =~ ~r/<input[^>]*data-codelist-combobox="true"[^>]*aria-label="Series Code"/
    end

    test "phx-change wires through to the select element" do
      field = %Field{
        name: "role",
        type: "codelist",
        codelist_id: "onixedit:contributor_role"
      }

      html =
        render_component(&CodelistField.codelist_field/1, %{
          field: field,
          value: nil,
          plugin_name: "onixedit",
          on_change: "form_change"
        })

      assert html =~ ~s(phx-change="form_change")
    end
  end

  # task-06f9fe167ea290dc: an import stored the number 7 where the list has the
  # code "7". The control showed no pick, or "Not a code".
  describe "a stored number" do
    setup do
      code = &%{code: "#{&1}", translations: [%{language: "eng", label: "No #{&1}"}]}
      {few, many} = {Enum.map(7..8, code), Enum.map(1..101, code)}
      {:ok, _} = Codelists.register("onixedit", "onixedit:num_few", %{issue: "1", values: few})
      {:ok, _} = Codelists.register("onixedit", "onixedit:num_many", %{issue: "1", values: many})
      :ok
    end

    defp draw(list, value, kept) do
      render_component(&CodelistField.codelist_field/1, %{
        field: %Field{name: "n", type: "codelist", codelist_id: "onixedit:" <> list, version: 1},
        value: value,
        kept: kept,
        plugin_name: "onixedit"
      })
      |> LazyHTML.from_fragment()
    end

    defp selected(html) do
      for option <- LazyHTML.query(html, "option[selected]"),
          do: {LazyHTML.attribute(option, "value"), String.trim(LazyHTML.text(option))}
    end

    for kept <- [true, false] do
      test "is the pick of the code it reads as (kept: #{kept})" do
        assert [{["7"], text}] = selected(draw("num_few", 7, unquote(kept)))
        assert text =~ "No 7"
      end

      test "that the list does not hold is shown as not in the list (kept: #{kept})" do
        assert selected(draw("num_few", 9, unquote(kept))) == [{["9"], "9 (not in list)"}]
        assert selected(draw("num_few", 1.5, unquote(kept))) == [{["1.5"], "1.5 (not in list)"}]
      end

      test "is the combobox's text (kept: #{kept})" do
        input = LazyHTML.query(draw("num_many", 7, unquote(kept)), "input")
        assert LazyHTML.attribute(input, "value") == ["7"]
        assert LazyHTML.attribute(input, "data-codelist-kept") == []
      end
    end

    test "a value that is no code and no number is still drawn as kept" do
      assert [{[""], "Not a code" <> _}] = selected(draw("num_few", nil, true))
    end
  end

  describe "no blocking script in head (golden rule #4)" do
    test "component emits no <script> tag at all" do
      field = %Field{
        name: "role",
        type: "codelist",
        codelist_id: "ghost:does_not_exist"
      }

      html =
        render_component(&CodelistField.codelist_field/1, %{
          field: field,
          value: nil
        })

      refute html =~ "<script"
    end
  end
end
