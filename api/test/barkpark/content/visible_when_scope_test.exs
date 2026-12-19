defmodule Barkpark.Content.VisibleWhenScopeTest do
  @moduledoc """
  task-9905a69475b1ff3b: `visibleWhen` paths walked from the document root, so a
  field inside an array item could not be hidden by a sibling in the same item
  (Sanity's `hidden: ({parent}) => …`). A predicate may now carry
  `"scope": "parent"` (the enclosing object or array item); `"document"` stays
  the default. The schema validator enum-checks the scope and refuses
  `"parent"` on a top-level field.
  """
  use Barkpark.DataCase, async: true

  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Content.FieldVisibility
  alias Barkpark.Content.ReadOnlyFields
  alias Barkpark.Content.SchemaDefinition
  alias Barkpark.TenancyFixtures

  @url_when_kind_url %{
    "field" => "kind",
    "operator" => "eq",
    "value" => "url",
    "scope" => "parent"
  }

  describe "FieldVisibility" do
    test "a parent-scoped predicate reads the enclosing item, not the document" do
      field = %{"name" => "url", "visibleWhen" => @url_when_kind_url}
      doc = %{"kind" => "doc", "links" => [%{"kind" => "url"}, %{"kind" => "doc"}]}

      assert FieldVisibility.visible?(field, doc, %{"kind" => "url"})
      refute FieldVisibility.visible?(field, doc, %{"kind" => "doc"})
    end

    test "the default scope still walks from the document root" do
      field = %{"name" => "url", "visibleWhen" => Map.delete(@url_when_kind_url, "scope")}

      assert FieldVisibility.visible?(field, %{"kind" => "url"}, %{"kind" => "doc"})
      refute FieldVisibility.visible?(field, %{"kind" => "doc"}, %{"kind" => "url"})
      # explicit "document" is the same as no scope
      field = %{field | "visibleWhen" => Map.put(@url_when_kind_url, "scope", "document")}
      assert FieldVisibility.visible?(field, %{"kind" => "url"}, %{"kind" => "doc"})
    end

    test "with no parent a parent-scoped predicate reads the document" do
      field = %{"name" => "url", "visibleWhen" => @url_when_kind_url}
      assert FieldVisibility.visible?(field, %{"kind" => "url"})
      refute FieldVisibility.visible?(field, %{"kind" => "doc"})
    end

    test "count_eq 2.0 counts like count_eq 2" do
      f = fn op, n ->
        %{"visibleWhen" => %{"field" => "banners", "operator" => op, "value" => n}}
      end

      two = %{"banners" => [%{}, %{}]}
      one = %{"banners" => [%{}]}

      assert FieldVisibility.visible?(f.("count_eq", 2.0), two)
      refute FieldVisibility.visible?(f.("count_eq", 2.0), one)
      refute FieldVisibility.visible?(f.("count_neq", 2.0), two)
      assert FieldVisibility.visible?(f.("count_gt", 1.0), two)
      refute FieldVisibility.visible?(f.("count_lt", 2.0), two)
      # a non-whole float stays unevaluable, so the field shows
      assert FieldVisibility.visible?(f.("count_eq", 2.5), one)
    end

    test "a condition whose field is not a string holds and never raises" do
      for ref <- [1, 2.5, %{"a" => 1}, ["a"]] do
        string_keyed = %{"field" => ref, "operator" => "eq", "value" => "x"}
        assert FieldVisibility.visible?(%{"visibleWhen" => string_keyed}, %{"a" => "y"})
        assert FieldVisibility.visible?(%{"visibleWhen" => %{"all" => [string_keyed]}}, %{})

        atom_keyed = %{field: ref, operator: "eq", value: "x"}
        assert FieldVisibility.visible?(%{visibleWhen: atom_keyed}, %{"a" => "y"})

        # The readOnly door reads the same condition: it holds, so the field is locked.
        field = %{"name" => "note", "readOnly" => string_keyed}
        assert ReadOnlyFields.resolve_for(field, %{"a" => "y"})["readOnly"] == true
      end
    end

    test "the readOnly write door refuses a change under a non-string condition" do
      ws_id = TenancyFixtures.default_workspace_id!()
      type = "nonstrcond#{System.unique_integer([:positive])}"
      broken = %{"field" => 1, "operator" => "eq", "value" => "x"}

      fields = fn read_only ->
        [
          %{"name" => "title", "type" => "string"},
          %{"name" => "note", "type" => "string", "readOnly" => read_only}
        ]
      end

      attrs = %{"name" => type, "title" => "Non-string condition", "fields" => fields.(broken)}

      # A schema save refuses this condition (task-3e869c5cf35966c0), so the
      # row a save from before that check could have stored is written directly.
      assert {:error, _} = Content.upsert_schema(attrs, "test", workspace_id: ws_id)

      {:ok, row} =
        Content.upsert_schema(%{attrs | "fields" => fields.(true)}, "test", workspace_id: ws_id)

      {:ok, _} = row |> Ecto.Changeset.change(fields: fields.(broken)) |> Barkpark.Repo.update()

      assert {:ok, %{fields: [_, %{"readOnly" => ^broken}]}} =
               Content.resolve_schema(type, "test", workspace_id: ws_id)

      opts = [caller_context: %CallerContext{is_admin: false}, workspace_id: ws_id]

      base = %{"note" => "a"}

      assert {:error, {:read_only_fields, ["note"]}} =
               ReadOnlyFields.check(type, base, %{"note" => "b"}, "test", opts)

      assert :ok = ReadOnlyFields.check(type, base, Map.put(base, "title", "t"), "test", opts)
    end
  end

  # Ruling on task-9905a69475b1ff3b, option (b): scope changes what Studio shows,
  # not what the server checks. A required field a parent-scoped predicate hides
  # is still validated, as in Sanity; skipping it is a separate owner question.
  test "a hidden required field is still validated on the server" do
    schema = %{
      "name" => "linkset",
      "fields" => [
        links(@url_when_kind_url)
        |> put_in(["of", "fields", Access.at(1), "validation"], %{"required" => true})
      ]
    }

    content = %{"links" => [%{"kind" => "doc"}]}

    hidden? =
      not FieldVisibility.visible?(%{"visibleWhen" => @url_when_kind_url}, content, %{
        "kind" => "doc"
      })

    assert hidden?

    findings = Barkpark.Content.Validation.check_findings(content, "Links", schema)

    assert Enum.any?(findings.errors, &(&1.code == :required and &1.path =~ "url")),
           inspect(findings)
  end

  defp schema(fields), do: %{"name" => "linkset", "title" => "Link set", "fields" => fields}

  defp links(vw) do
    %{
      "name" => "links",
      "type" => "arrayOf",
      "of" => %{
        "type" => "composite",
        "fields" => [
          %{"name" => "kind", "type" => "string"},
          %{"name" => "url", "type" => "string", "visibleWhen" => vw}
        ]
      }
    }
  end

  defp errors(attrs) do
    %SchemaDefinition{}
    |> SchemaDefinition.changeset(attrs)
    |> Ecto.Changeset.traverse_errors(fn {msg, _} -> msg end)
    |> Map.get(:fields, [])
  end

  describe "schema validation" do
    test "a parent scope inside an array item is accepted" do
      assert errors(schema([links(@url_when_kind_url)])) == []
      assert {:ok, _} = SchemaDefinition.parse(schema([links(@url_when_kind_url)]))
    end

    test "a parent scope on a top-level field is refused with its path" do
      top = %{"name" => "url", "type" => "string", "visibleWhen" => @url_when_kind_url}
      assert [msg] = errors(schema([%{"name" => "kind", "type" => "string"}, top]))

      assert msg =~
               ~s("url": visibleWhen "scope": "parent" needs an enclosing object or array item)

      assert {:error, {:visible_when_parent_at_top_level, "url"}} =
               SchemaDefinition.parse(schema([top]))
    end

    test "an unknown scope is refused, nested or not" do
      bad = Map.put(@url_when_kind_url, "scope", "grandparent")
      assert [msg] = errors(schema([links(bad)]))

      assert msg =~
               ~s("links[].url": visibleWhen "scope" must be "document" or "parent", got "grandparent")

      assert {:error, {:visible_when_scope_invalid, _, "grandparent"}} =
               SchemaDefinition.parse(schema([links(bad)]))
    end

    test "a parent scope inside a composite and a named array member is accepted" do
      composite = %{
        "name" => "seo",
        "type" => "composite",
        "fields" => [
          %{"name" => "kind", "type" => "string"},
          %{"name" => "url", "type" => "string", "visibleWhen" => @url_when_kind_url}
        ]
      }

      members = %{
        "name" => "items",
        "type" => "arrayOf",
        "of" => [
          %{
            "name" => "link",
            "type" => "composite",
            "fields" => [
              %{"name" => "kind", "type" => "string"},
              %{"name" => "url", "type" => "string", "visibleWhen" => @url_when_kind_url}
            ]
          }
        ]
      }

      assert errors(schema([composite, members])) == []
      assert {:ok, _} = SchemaDefinition.parse(schema([composite, members]))
    end
  end

  # task-a20f897d2dbaf824: `all` / `any` combine predicates, as cross_validations do.
  describe "all and any" do
    @info %{"field" => "pageType", "operator" => "eq", "value" => "info"}
    @not_product %{"field" => "imageSource", "operator" => "neq", "value" => "product"}

    test "all needs every predicate, any needs one" do
      all = %{"name" => "image", "visibleWhen" => %{"all" => [@info, @not_product]}}
      any = %{"name" => "image", "visibleWhen" => %{"any" => [@info, @not_product]}}

      assert FieldVisibility.visible?(all, %{"pageType" => "info", "imageSource" => "upload"})
      refute FieldVisibility.visible?(all, %{"pageType" => "info", "imageSource" => "product"})
      refute FieldVisibility.visible?(all, %{"pageType" => "news", "imageSource" => "upload"})

      assert FieldVisibility.visible?(any, %{"pageType" => "news", "imageSource" => "upload"})
      refute FieldVisibility.visible?(any, %{"pageType" => "news", "imageSource" => "product"})
    end

    test "groups nest, and each leaf keeps its own scope" do
      pred = %{
        "any" => [
          %{"all" => [@info, @url_when_kind_url]},
          %{"field" => "pinned", "operator" => "eq", "value" => true}
        ]
      }

      field = %{"name" => "url", "visibleWhen" => pred}
      doc = %{"pageType" => "info", "kind" => "doc"}

      assert FieldVisibility.visible?(field, doc, %{"kind" => "url"})
      refute FieldVisibility.visible?(field, doc, %{"kind" => "doc"})
      assert FieldVisibility.visible?(field, Map.put(doc, "pinned", true), %{"kind" => "doc"})
    end

    test "an empty group leaves the field visible" do
      assert FieldVisibility.visible?(%{"visibleWhen" => %{"all" => []}}, %{})
      assert FieldVisibility.visible?(%{"visibleWhen" => %{"any" => []}}, %{})
    end

    test "the schema validator checks scope leaf by leaf" do
      top = fn vw -> schema([%{"name" => "url", "type" => "string", "visibleWhen" => vw}]) end

      assert errors(top.(%{"any" => [@info, @not_product]})) == []
      assert [msg] = errors(top.(%{"any" => [@info, @url_when_kind_url]}))
      assert msg =~ ~s("url": visibleWhen "scope": "parent" needs)

      assert {:error, {:visible_when_parent_at_top_level, "url"}} =
               SchemaDefinition.parse(top.(%{"all" => [@info, @url_when_kind_url]}))

      bad = Map.put(@url_when_kind_url, "scope", "grandparent")
      assert [msg] = errors(schema([links(%{"all" => [@info, bad]})]))
      assert msg =~ ~s(must be "document" or "parent", got "grandparent")
      assert errors(schema([links(%{"any" => [@info, @url_when_kind_url]})])) == []
    end
  end
end
