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

  defp positions(ref), do: [{ref, "/0"}, {inline(ref), "/0/content/0"}]

  test "block and inline references accept RFC 6901 pointers", %{schema: schema} do
    for path <- [@ref["path"], "", "/", "//", "/~01", "/blå bær"],
        {block, _} <- positions(%{@ref | "path" => path}) do
      assert :ok = ExJsonSchema.Validator.validate(schema, block)
      assert :ok = Validate.validate([block])
    end
  end

  test "both positions require each target field and the node id", %{schema: schema} do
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

  test "identity, pointer escapes and the exact key set are checked at the offending key" do
    invalid_ids = for key <- ~w(id doc_type doc_id), id <- ["", " \t", "a\0b"], do: {key, id}
    invalid_paths = for path <- ["price", "#/price", "/~", "/~2", "/~~0"], do: {"path", path}

    for {key, value} <- invalid_ids ++ invalid_paths ++ [{"fallback", 42}],
        {block, prefix} <- positions(Map.put(@ref, key, value)) do
      assert Validate.validate([block]) ==
               {:error, [%{code: :value_not_allowed, path: prefix <> "/" <> key}]}
    end
  end

  test "node ids are unique across positions while targets may repeat" do
    assert :ok = Validate.validate([@ref, inline(%{@ref | "id" => "price-2"})])

    assert Validate.validate([@ref, inline(@ref)]) ==
             {:error, [%{code: :duplicate_block_id, path: "/1/content/0/id"}]}
  end

  test "legacy references still accept string and object values and optional picker metadata", %{
    schema: schema
  } do
    for ref <- [
          %{"type" => "field-reference"},
          %{"type" => "field-reference", "value" => "item-42", "label" => "Item"},
          %{"type" => "field-reference", "value" => %{"id" => "item-42"}, "refType" => "product"}
        ],
        {block, _} <- positions(ref) do
      assert :ok = ExJsonSchema.Validator.validate(schema, block)
      assert :ok = Validate.validate([block])
    end
  end

  test "legacy picker values stay opaque without disabling checks on siblings" do
    bad = %{@ref | "path" => "not a pointer"}
    legacy = %{"type" => "field-reference", "value" => bad}

    assert Validate.validate([legacy, bad]) ==
             {:error, [%{code: :value_not_allowed, path: "/1/path"}]}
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
