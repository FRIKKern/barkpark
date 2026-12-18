defmodule Barkpark.Content.SchemaFieldRulesTest do
  @moduledoc """
  task-3e869c5cf35966c0 (#23077): Sanity schema features Barkpark lacked.

    * `pattern` is checked when the schema is saved (an invalid one used to
      be stored and then skipped) and runs under a step limit.
    * `hidden` takes a condition on sibling values, as `readOnly` does, and
      the save refuses a condition it cannot read.
    * `truthy` / `falsy` operators for Sanity's `!!parent.x` / `!parent.x`.
    * A number `min` / `max` runs on a schema with no v2 field types.
    * Fieldsets keep grouping fields when one member is hidden by a condition.
  """
  use Barkpark.DataCase, async: true

  alias Barkpark.Content
  alias Barkpark.Content.FieldVisibility
  alias Barkpark.Content.ReadOnlyFields
  alias Barkpark.Content.SchemaDefinition
  alias Barkpark.Content.SchemaDefinition.FieldRulesCheck
  alias Barkpark.Content.Validation
  alias Barkpark.Content.Validation.SafeRegex
  alias BarkparkWeb.Studio.Desk.Fieldsets

  defp errors(fields, extra \\ %{}) do
    %SchemaDefinition{}
    |> SchemaDefinition.changeset(
      Map.merge(%{"name" => "rules", "title" => "Rules", "fields" => fields}, extra)
    )
    |> Ecto.Changeset.traverse_errors(fn {msg, _} -> msg end)
    |> Map.get(:fields, [])
  end

  defp string(name, extra), do: Map.merge(%{"name" => name, "type" => "string"}, extra)

  # ── pattern ────────────────────────────────────────────────────────────────

  describe "SafeRegex.problem/1" do
    test "a pattern that compiles has no problem" do
      assert SafeRegex.problem("^[a-z0-9-]+$") == nil
      assert SafeRegex.problem("^([a-z0-9]+-)*[a-z0-9]+$") == nil
    end

    test "names what is wrong with an unusable pattern" do
      assert SafeRegex.problem("([a-z") =~ "does not compile"
      assert SafeRegex.problem("") =~ "is empty"
      assert SafeRegex.problem(42) =~ "must be a string"
      too_long = String.duplicate("a", SafeRegex.max_length() + 1)
      assert SafeRegex.problem(too_long) =~ "at most #{SafeRegex.max_length()}"
    end
  end

  describe "SafeRegex.match/2" do
    test "matches and misses like Regex" do
      assert SafeRegex.match("^[a-z]+$", "abc") == {:ok, true}
      assert SafeRegex.match("^[a-z]+$", "ABC") == {:ok, false}
      assert SafeRegex.match("([a-z", "abc") == :invalid
    end

    test "catastrophic backtracking stops at the step limit" do
      hostile = String.duplicate("a", 40) <> "!"
      {micros, result} = :timer.tc(fn -> SafeRegex.match("^(a+)+$", hostile) end)

      assert result == :too_slow
      assert micros < 2_000_000
    end
  end

  describe "pattern at schema save" do
    test "a pattern that does not compile is refused with its path" do
      assert [msg] = errors([string("code", %{"validation" => %{"pattern" => "([a-z"}})])
      assert msg =~ ~s("code": validation "pattern" does not compile)
    end

    test "a pattern in a list, a composite and an array item is checked" do
      fields = [
        string("a", %{"validation" => [%{"required" => true}, %{"pattern" => "["}]}),
        %{
          "name" => "seo",
          "type" => "composite",
          "fields" => [string("slug", %{"validation" => %{"pattern" => "("}})]
        },
        %{
          "name" => "links",
          "type" => "arrayOf",
          "of" => %{
            "type" => "composite",
            "fields" => [string("url", %{"validation" => %{"pattern" => "+"}})]
          }
        }
      ]

      paths = errors(fields) |> Enum.map(&(&1 |> String.split(":") |> hd()))
      assert Enum.sort(paths) == Enum.sort([~s("a"), ~s("seo.slug"), ~s("links[].url")])
    end

    test "a non-string pattern is refused" do
      assert [msg] = errors([string("code", %{"validation" => %{"pattern" => 42}})])
      assert msg =~ "must be a string"
    end

    test "a valid pattern, and a schema with none, save" do
      assert errors([string("code", %{"validation" => %{"pattern" => "^[a-z]+$"}})]) == []
      assert errors([string("title", %{})]) == []
    end

    test "a hostile value against a backtracking pattern is a finding, quickly" do
      schema = %{"fields" => [string("code", %{"validation" => %{"pattern" => "^(a+)+$"}})]}
      hostile = %{"code" => String.duplicate("a", 40) <> "!"}

      {micros, result} = :timer.tc(fn -> Validation.validate(hostile, nil, schema) end)
      assert {:error, %{"code" => [_]}} = result
      assert micros < 2_000_000
      assert {:ok, _} = Validation.validate(%{"code" => "aaa"}, nil, schema)
    end

    test "Content.upsert_schema refuses an invalid pattern" do
      assert {:error, %Ecto.Changeset{} = cs} =
               Content.upsert_schema(
                 %{
                   "name" => "badpattern",
                   "title" => "Bad",
                   "fields" => [string("code", %{"validation" => %{"pattern" => "(?<"}})]
                 },
                 "production"
               )

      assert [msg] =
               cs |> Ecto.Changeset.traverse_errors(fn {m, _} -> m end) |> Map.fetch!(:fields)

      assert msg =~ ~s("code": validation "pattern")
    end
  end

  # ── hidden / readOnly conditions on sibling values ─────────────────────────

  @not_url %{"field" => "kind", "operator" => "neq", "value" => "url"}

  describe "conditional hidden" do
    test "a top-level field is hidden while its sibling's condition holds" do
      field = %{"name" => "url", "hidden" => @not_url}

      assert FieldVisibility.visible?(field, %{"kind" => "url"})
      refute FieldVisibility.visible?(field, %{"kind" => "doc"})
      refute FieldVisibility.hidden?(field)
      assert FieldVisibility.hidden_condition(field) == @not_url
    end

    test "inside an array item, scope parent reads the item's own siblings" do
      field = %{"name" => "url", "hidden" => Map.put(@not_url, "scope", "parent")}
      doc = %{"kind" => "url"}

      assert FieldVisibility.visible?(field, doc, %{"kind" => "url"})
      refute FieldVisibility.visible?(field, doc, %{"kind" => "doc"})
    end

    test "the parsed field form (raw) and all/any groups work" do
      pred = %{
        "any" => [
          %{"field" => "a", "operator" => "truthy"},
          %{"field" => "b", "operator" => "eq", "value" => 1}
        ]
      }

      parsed = %{raw: %{"name" => "x", "hidden" => pred}}

      refute FieldVisibility.visible?(parsed, %{"a" => true})
      refute FieldVisibility.visible?(parsed, %{"b" => 1})
      assert FieldVisibility.visible?(parsed, %{"a" => "", "b" => 2})
    end

    test "hidden true still wins, and visibleWhen still applies" do
      assert FieldVisibility.hidden?(%{"hidden" => true})
      refute FieldVisibility.visible?(%{"hidden" => true}, %{"kind" => "url"})

      both = %{"hidden" => @not_url, "visibleWhen" => %{"field" => "on", "operator" => "truthy"}}
      assert FieldVisibility.visible?(both, %{"kind" => "url", "on" => true})
      refute FieldVisibility.visible?(both, %{"kind" => "url", "on" => false})
      refute FieldVisibility.visible?(both, %{"kind" => "doc", "on" => true})
    end

    test "an empty map, a string or false leaves the field shown" do
      for value <- [%{}, "true", false] do
        assert FieldVisibility.visible?(%{"hidden" => value}, %{}), inspect(value)
        assert FieldVisibility.hidden_condition(%{"hidden" => value}) == nil
      end
    end
  end

  describe "truthy and falsy" do
    test "follow JavaScript truthiness, with an empty list falsy" do
      truthy = fn v ->
        FieldVisibility.visible?(%{"visibleWhen" => %{"field" => "x", "operator" => "truthy"}}, %{
          "x" => v
        })
      end

      falsy = fn v ->
        FieldVisibility.visible?(%{"visibleWhen" => %{"field" => "x", "operator" => "falsy"}}, %{
          "x" => v
        })
      end

      for v <- [true, "a", 1, -0.5, [1], %{}],
          do: assert(truthy.(v) and not falsy.(v), inspect(v))

      for v <- [nil, false, "", 0, 0.0, []], do: assert(falsy.(v) and not truthy.(v), inspect(v))
    end

    test "are known to cross-field rules too" do
      assert "truthy" in FieldVisibility.operators()
      assert "falsy" in FieldVisibility.operators()
    end
  end

  describe "readOnly condition on a sibling" do
    test "resolves against the form's sibling value" do
      field = %{
        "name" => "isbn",
        "type" => "string",
        "readOnly" => %{"field" => "published", "operator" => "truthy"}
      }

      assert ReadOnlyFields.resolve_for(field, %{"published" => true})["readOnly"] == true
      assert ReadOnlyFields.resolve_for(field, %{"published" => false})["readOnly"] == false
    end
  end

  describe "conditions at schema save" do
    test "valid hidden and readOnly conditions save" do
      fields = [
        string("kind", %{}),
        string("url", %{
          "hidden" => @not_url,
          "readOnly" => %{"field" => "locked", "operator" => "truthy"}
        }),
        %{
          "name" => "links",
          "type" => "arrayOf",
          "of" => %{
            "type" => "composite",
            "fields" => [
              string("kind", %{}),
              string("url", %{"hidden" => Map.put(@not_url, "scope", "parent")})
            ]
          }
        }
      ]

      assert errors(fields) == []
    end

    test "an unknown operator, a missing field or an empty group is refused" do
      assert [op] =
               errors([string("a", %{"hidden" => %{"field" => "b", "operator" => "exists"}})])

      assert op =~ ~s("a": hidden "operator" must be one of)

      assert [field] = errors([string("a", %{"readOnly" => %{"operator" => "truthy"}})])
      assert field =~ ~s("a": readOnly condition needs a "field")

      assert [group] = errors([string("a", %{"hidden" => %{"all" => []}})])
      assert group =~ ~s(hidden "all" needs at least one condition)
    end

    test "scope parent on a top-level field is refused, but allowed on an object type" do
      fields = [string("a", %{"hidden" => Map.put(@not_url, "scope", "parent")})]

      assert [msg] = errors(fields)
      assert msg =~ ~s("a": hidden "scope": "parent" needs an enclosing object)
      assert errors(fields, %{"kind" => "object"}) == []
    end

    test "hidden true and readOnly true still save" do
      assert errors([string("a", %{"hidden" => true, "readOnly" => true})]) == []
    end

    test "FieldRulesCheck walks rich text block and inline types" do
      field = %{
        "name" => "body",
        "type" => "richText",
        "blocks" => %{
          "of" => [
            %{
              "name" => "callout",
              "fields" => [string("tone", %{"validation" => %{"pattern" => "("}})]
            }
          ],
          "inline" => [
            %{
              "name" => "note",
              "fields" => [string("ref", %{"hidden" => %{"field" => "x", "operator" => "nope"}})]
            }
          ]
        }
      }

      assert [pattern, operator] = FieldRulesCheck.problems([field])
      assert pattern =~ ~s("body.callout.tone")
      assert operator =~ ~s("body.note.ref")
    end
  end

  # ── number min / max ───────────────────────────────────────────────────────

  describe "number min and max without v2 field types" do
    @bounded %{
      "fields" => [
        %{"name" => "title", "type" => "string"},
        %{"name" => "price", "type" => "number", "validation" => %{"min" => 0, "max" => 100}}
      ]
    }

    test "the bound makes the schema run the number checks" do
      refute SchemaDefinition.flat?(@bounded)
      assert {:error, %{"price" => [msg]}} = Validation.validate(%{"price" => -1}, "T", @bounded)
      assert msg =~ "at least 0"
      assert {:error, %{"price" => _}} = Validation.validate(%{"price" => 101}, "T", @bounded)
      assert {:ok, _} = Validation.validate(%{"price" => 50}, "T", @bounded)
    end

    test "a schema with no numeric rule stays flat" do
      assert SchemaDefinition.flat?(%{
               "fields" => [
                 string("title", %{"validation" => %{"max" => 10}}),
                 %{"name" => "n", "type" => "number"}
               ]
             })

      assert SchemaDefinition.flat?(%{
               "fields" => [%{"name" => "n", "type" => "number", "validation" => %{"min" => "3"}}]
             })
    end
  end

  # ── fieldsets ──────────────────────────────────────────────────────────────

  describe "fieldsets" do
    test "are stored and group their fields; a hidden member drops out of its set" do
      fieldsets = [
        %{
          "name" => "size",
          "title" => "Size",
          "options" => %{"collapsible" => true, "collapsed" => true}
        }
      ]

      fields = [
        %{"name" => "unit", "type" => "string"},
        %{"name" => "width", "type" => "number", "fieldset" => "size"},
        %{
          "name" => "depth",
          "type" => "number",
          "fieldset" => "size",
          "hidden" => %{"field" => "unit", "operator" => "falsy"}
        }
      ]

      cs =
        SchemaDefinition.changeset(%SchemaDefinition{}, %{
          "name" => "fs",
          "title" => "Fs",
          "fieldsets" => fieldsets,
          "fields" => fields
        })

      assert cs.valid?
      assert Ecto.Changeset.get_change(cs, :fieldsets) == fieldsets

      shown = fn form ->
        fields |> Enum.filter(&FieldVisibility.visible?(&1, form)) |> Fieldsets.entries(fieldsets)
      end

      assert [{:field, _}, {:set, %{"name" => "size"}, [%{"name" => "width"}]}] = shown.(%{})
      assert [{:field, _}, {:set, _, [_, %{"name" => "depth"}]}] = shown.(%{"unit" => "cm"})
      assert Fieldsets.folds?(hd(fieldsets)["options"])
      refute Fieldsets.open?(hd(fieldsets)["options"])
    end

    test "changing kind from object to document revalidates existing top-level parent-scoped hidden and readOnly" do
      for key <- ["hidden", "readOnly"] do
        existing = %SchemaDefinition{
          name: "card_#{key}",
          title: "Card",
          kind: "object",
          fields: [
            %{"name" => "kind", "type" => "string"},
            %{
              "name" => "detail",
              "type" => "string",
              key => %{"field" => "kind", "operator" => "eq", "value" => "x", "scope" => "parent"}
            }
          ]
        }

        cs = SchemaDefinition.changeset(existing, %{"kind" => "document"})
        refute cs.valid?

        assert Enum.any?(Keyword.get_values(cs.errors, :fields), fn {msg, _} ->
                 msg =~ "parent"
               end)
      end
    end

    test "atom-keyed invalid pattern is refused by FieldRulesCheck" do
      fields = [%{name: "code", type: "string", validation: %{pattern: "["}}]
      problems = Barkpark.Content.SchemaDefinition.FieldRulesCheck.problems(fields, false)
      assert Enum.any?(problems, &(&1 =~ ~s("code": validation "pattern")))
    end
  end
end
