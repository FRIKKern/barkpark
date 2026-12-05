defmodule Barkpark.Groq.DeltaTest do
  @moduledoc """
  GROQ delta mode, as webhook and listen filters use it: `before()`, `after()`,
  `delta::operation()`, `delta::changedAny(sel)` and `delta::changedOnly(sel)`.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Groq.{Evaluator, MemorySource, Parser}

  @old %{"_id" => "p1", "_type" => "post", "title" => "Old", "body" => "Same"}

  defp delta!(query, before, after_doc) do
    {:ok, tree} = Parser.parse(query, %{}, mode: :delta)

    {:ok, value} =
      Evaluator.evaluate(tree,
        source: MemorySource.new([]),
        before: before,
        after: after_doc
      )

    value
  end

  test "changedAny(title) is true when only the title changed" do
    new = %{@old | "title" => "New"}

    assert delta!("delta::changedAny(title)", @old, new) == true
    assert delta!("delta::changedOnly(title)", @old, new) == true
    assert delta!("delta::changedAny(body)", @old, new) == false
  end

  test "changedOnly(title) is false when another field changed too" do
    new = %{@old | "title" => "New", "body" => "Other"}

    assert delta!("delta::changedOnly(title)", @old, new) == false
    assert delta!("delta::changedOnly((title, body))", @old, new) == true
  end

  test "operation() names create, update and delete" do
    assert delta!("delta::operation()", nil, @old) == "create"
    assert delta!("delta::operation()", @old, %{@old | "title" => "New"}) == "update"
    assert delta!("delta::operation()", @old, nil) == "delete"
  end

  test "before() and after() read the two versions" do
    new = %{@old | "title" => "New"}

    assert delta!("before().title", @old, new) == "Old"
    assert delta!("after().title", @old, new) == "New"
    assert delta!("before().title != after().title", @old, new) == true
  end

  test "outside delta mode before(), after() and delta::changedAny are parse errors" do
    assert {:error, %{description: ~s(Undefined function "before")}} = Parser.parse("before()")
    assert {:error, %{description: ~s(Undefined function "after")}} = Parser.parse("after()")

    assert {:error, %{description: ~s(Undefined function "changedAny" in namespace "delta")}} =
             Parser.parse("delta::changedAny(title)")
  end

  test "outside delta mode delta::operation() is still unsupported" do
    {:ok, tree} = Parser.parse("delta::operation()")

    assert {:error, message} = Evaluator.evaluate(tree, source: MemorySource.new([]))
    assert message =~ "delta::operation"
  end

  test "a delta call takes exactly one selector" do
    for query <- ["delta::changedAny()", "delta::changedOnly(title, body)"] do
      {:error, error} = Parser.parse(query, %{}, mode: :delta)
      assert error.description == "one argument expected", query
    end

    assert {:error, _} = Parser.parse("before(1)", %{}, mode: :delta)
  end
end
