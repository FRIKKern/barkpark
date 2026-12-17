defmodule Barkpark.PortableDoc.FieldRefAndBleedSpecTest do
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.{Spec, Validate}

  @ref %{
    "type" => "field-ref",
    "id" => "price-1",
    "doc_id" => "item-42",
    "doc_type" => "product",
    "path" => "/prices/0/a~1b~0c"
  }

  setup_all do
    %{schema: ExJsonSchema.Schema.resolve(Spec.schema())}
  end

  defp inline(node), do: %{"type" => "paragraph", "content" => [node]}

  defp mark(type, node), do: %{"type" => type, "children" => [node]}

  defp positions(ref) do
    [
      {ref, "/0"},
      {inline(ref), "/0/content/0"},
      {inline(mark("strong", mark("em", ref))), "/0/content/0/children/0/children/0"}
    ]
  end

  test "inline code and wikilinks accept legacy string and object children", %{schema: schema} do
    for type <- ~w(code wikilink),
        children <- ["label", %{"type" => "text", "value" => "label"}],
        node = %{"type" => type, "children" => children},
        block <- [inline(node), inline(mark("strong", node))] do
      assert :ok = ExJsonSchema.Validator.validate(schema, block)
      assert :ok = Validate.validate([block])
    end
  end

  test "the published inline children accept legacy shapes without recursing into inline" do
    spec = Spec.path() |> File.read!() |> Jason.decode!()
    inline = spec["definitions"]["inline"]
    refute Map.has_key?(inline["properties"], "children")
    refute Jason.encode!(inline) =~ "#/definitions/inline"
  end

  test "references beyond two inline wrappers still validate and contribute ids once" do
    wrap = fn ref -> inline(mark("strong", mark("link", mark("em", ref)))) end
    path = "/0/content/0/children/0/children/0/children/0"

    assert :ok = Validate.validate([wrap.(@ref)])

    assert Validate.validate([wrap.(Map.delete(@ref, "doc_id"))]) ==
             {:error, [%{code: :missing_required_field, path: path <> "/doc_id"}]}

    assert Validate.validate([wrap.(@ref), @ref]) ==
             {:error, [%{code: :duplicate_block_id, path: "/1/id"}]}
  end

  test "block and inline references accept non-empty RFC 6901 pointers", %{schema: schema} do
    for path <- [@ref["path"], "/", "//", "/~01", "/blå bær"],
        {block, _} <- positions(%{@ref | "path" => path}) do
      assert :ok = ExJsonSchema.Validator.validate(schema, block)
      assert :ok = Validate.validate([block])
    end
  end

  test "all positions require each target field and the node id", %{schema: schema} do
    for key <- ~w(id doc_id doc_type path),
        {ref, code} <- [
          {Map.delete(@ref, key), :missing_required_field},
          {Map.put(@ref, key, 12), :wrong_field_type}
        ],
        {block, prefix} <- positions(ref) do
      assert {:error, _} = ExJsonSchema.Validator.validate(schema, block)
      assert Validate.validate([block]) == {:error, [%{code: code, path: prefix <> "/" <> key}]}
    end
  end

  test "a reference never embeds a value, even null", %{schema: schema} do
    for value <- [nil, false, "stale", %{"price" => 20}],
        {block, prefix} <- positions(Map.put(@ref, "value", value)) do
      assert {:error, _} = ExJsonSchema.Validator.validate(schema, block)
      assert Validate.validate([block]) == {:error, [%{code: :value_not_allowed, path: prefix}]}
    end
  end

  test "strong children cannot hide a stale value or missing reference fields", %{schema: schema} do
    block = inline(mark("strong", %{"type" => "field-ref", "value" => "stale"}))
    prefix = "/0/content/0/children/0"

    assert {:error, _} = ExJsonSchema.Validator.validate(schema, block)

    missing =
      for key <- ~w(doc_id doc_type id path),
          do: %{code: :missing_required_field, path: prefix <> "/" <> key}

    assert Validate.validate([block]) ==
             {:error, missing ++ [%{code: :value_not_allowed, path: prefix}]}
  end

  test "identifiers cannot be blank or contain NUL" do
    invalid_ids = for key <- ~w(id doc_type doc_id), id <- ["", " \t", "a\0b"], do: {key, id}

    for {key, value} <- invalid_ids,
        {block, prefix} <- positions(Map.put(@ref, key, value)) do
      assert Validate.validate([block]) ==
               {:error, [%{code: :value_not_allowed, path: prefix <> "/" <> key}]}
    end
  end

  test "schema and validator reject malformed pointers and extra keys", %{schema: schema} do
    invalid_paths =
      for path <- ["", "price", "#/price", "/~", "/~2", "/~~0", "/a/~1b~"], do: {"path", path}

    for {key, value} <- invalid_paths ++ [{"fallback", 42}],
        {block, prefix} <- positions(Map.put(@ref, key, value)) do
      assert {:error, _} = ExJsonSchema.Validator.validate(schema, block)

      assert Validate.validate([block]) ==
               {:error, [%{code: :value_not_allowed, path: prefix <> "/" <> key}]}
    end
  end

  test "node ids are unique across positions while targets may repeat" do
    assert :ok = Validate.validate([@ref, inline(%{@ref | "id" => "price-2"})])

    nested = inline(mark("strong", mark("link", @ref)))

    assert Validate.validate([@ref, inline(@ref), nested]) ==
             {:error,
              [
                %{code: :duplicate_block_id, path: "/1/content/0/id"},
                %{code: :duplicate_block_id, path: "/2/content/0/children/0/children/0/id"}
              ]}

    assert Validate.check_top_block(nested, 2) ==
             {[], [{"price-1", "/blocks/2/content/0/children/0/children/0/id"}]}
  end

  test "legacy references still accept string and object values and optional picker metadata" do
    schema = ExJsonSchema.Schema.resolve(Spec.schema(Spec.Fields.all(), Spec.Fields.aliases()))

    for ref <- [
          %{"type" => "field-reference"},
          %{"type" => "field-reference", "value" => "item-42", "label" => "Item"},
          %{"type" => "field-reference", "value" => %{"id" => "item-42"}, "refType" => "product"}
        ],
        {block, _} <- positions(ref) do
      assert :ok = ExJsonSchema.Validator.validate(schema, block)
      assert :ok = Validate.validate(%{"blocks" => [block], "packs" => ["schema-fields"]})
    end
  end

  test "legacy picker values stay opaque without disabling checks on siblings" do
    bad = %{@ref | "path" => "not a pointer"}
    legacy = %{"type" => "field-reference", "value" => bad}

    assert Validate.validate(%{"blocks" => [legacy, bad], "packs" => ["schema-fields"]}) ==
             {:error, [%{code: :value_not_allowed, path: "/blocks/1/path"}]}

    picker = Map.put(legacy, "children", [bad])

    assert Validate.validate([inline(picker)]) ==
             {:error, [%{code: :value_not_allowed, path: "/0/content/0/children/0/path"}]}
  end

  test "a reference beyond the JSON depth limit contributes no errors or ids of its own" do
    # In a bare array the first inline node is level 4. Each mark adds two levels.
    nested = Enum.reduce(1..498, @ref, fn _, node -> mark("strong", node) end)
    block = inline(nested)
    assert {:error, [%{code: :duplicate_block_id}]} = Validate.validate([@ref, block])

    # Wrapping the array moves the reference to level 1001.
    assert {:error, [%{code: :too_deep}]} = Validate.validate(%{"blocks" => [@ref, block]})
    assert {[%{code: :too_deep}], []} = Validate.check_top_block(block, 1)
  end

  test "a placed field reference and its frame both undergo schema validation" do
    places = %{@ref["id"] => %{"area" => [1, 1, 2, 2]}}
    wide = %{"cols" => 12, "ref" => true, "places" => places}
    layout = %{"mode" => "place", "frames" => %{"wide" => wide}}
    section = %{"type" => "section", "layout" => layout, "blocks" => [@ref]}

    assert Validate.valid_place_layout?(section)
    assert :ok = Validate.validate([section])

    bad_frame = put_in(section, ["layout", "frames", "wide", "cols"], 49)
    refute Validate.valid_place_layout?(bad_frame)

    bad_ref = %{section | "blocks" => [%{@ref | "path" => "price"}]}
    assert Validate.valid_place_layout?(bad_ref)

    assert Validate.validate([bad_ref]) ==
             {:error, [%{code: :value_not_allowed, path: "/0/blocks/0/path"}]}
  end

  test "the document and touched-block checks agree on nested references" do
    bad = Map.put(@ref, "x/y~", 1)
    section = %{"type" => "section", "blocks" => [inline(bad)]}
    errors = [%{code: :value_not_allowed, path: "/blocks/0/blocks/0/content/0/x~1y~0"}]

    assert Validate.validate(%{"blocks" => [section]}) == {:error, errors}

    assert Validate.check_top_block(section, 0) ==
             {errors, [{"price-1", "/blocks/0/blocks/0/content/0/id"}]}
  end

  test "bleed is an optional boolean on sections, nested blocks and aliases", %{schema: schema} do
    for type <- ~w(section image h2), bleed <- [true, false] do
      block = %{"type" => type, "bleed" => bleed}
      assert :ok = ExJsonSchema.Validator.validate(schema, block)
      assert :ok = Validate.validate([block])

      for invalid <- ["true", 1, nil, %{}] do
        section = %{"type" => "section", "blocks" => [%{block | "bleed" => invalid}]}
        assert {:error, _} = ExJsonSchema.Validator.validate(schema, section)

        assert Validate.validate([section]) ==
                 {:error, [%{code: :wrong_field_type, path: "/0/blocks/0/bleed"}]}
      end
    end
  end
end
