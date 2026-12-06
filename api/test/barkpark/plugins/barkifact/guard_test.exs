defmodule Barkpark.Plugins.Barkifact.GuardTest do
  @moduledoc """
  Only the plugin writes, deletes or unpublishes a `barkifact`: every generic
  door refuses, and `as_plugin/1` is the one way through.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Plugins.Barkifact.Guard

  describe "the raw mutate door" do
    test "refuses any mutation of a barkifact" do
      assert Guard.refuse_raw_mutation("barkifact", nil, %{}, %{}, "production", []) ==
               {:error, :forbidden}
    end

    test "leaves every other type alone" do
      assert Guard.refuse_raw_mutation("post", nil, %{}, %{}, "production", []) == :ok
    end

    test "lets the plugin through" do
      assert Guard.as_plugin(fn ->
               Guard.refuse_raw_mutation("barkifact", nil, %{}, %{}, "production", [])
             end) == :ok
    end
  end

  describe "the core writer" do
    test "refuses a barkifact write the plugin did not start" do
      assert Guard.refuse_foreign_write("barkifact", %{}, "production", "bf-1", nil, []) ==
               {:error, :forbidden}

      assert Guard.refuse_foreign_write("post", %{}, "production", "p-1", nil, []) == :ok

      assert Guard.as_plugin(fn ->
               Guard.refuse_foreign_write("barkifact", %{}, "production", "bf-1", nil, [])
             end) == :ok
    end
  end

  describe "delete and unpublish (the one-way door)" do
    test "a generic delete or unpublish of a barkifact halts" do
      for {hook, verb} <- [
            {&Guard.before_delete/1, "delete"},
            {&Guard.before_unpublish/1, "unpublish"}
          ],
          doc <- [%{type: "barkifact"}, %{"type" => "barkifact"}, %{"_type" => "barkifact"}] do
        assert {:halt, msg} = hook.(%{doc: doc, event: :before_delete})
        assert msg =~ verb
        assert msg =~ "Studio"
      end
    end

    test "other types and the plugin itself pass" do
      assert Guard.before_delete(%{doc: %{type: "post"}}) == :ok
      assert Guard.before_unpublish(%{doc: %{type: "post"}}) == :ok
      assert Guard.as_plugin(fn -> Guard.before_delete(%{doc: %{type: "barkifact"}}) end) == :ok
    end
  end

  describe "system jobs and restores" do
    test "a worker teardown and a bundle restore pass; a user door does not" do
      assert Guard.refuse_foreign_write("barkifact", %{}, "production", "x", nil, source: :worker) ==
               :ok

      assert Guard.refuse_foreign_write("barkifact", %{}, "production", "x", nil, restore: true) ==
               :ok

      assert Guard.refuse_raw_mutation("barkifact", nil, %{}, %{}, "production", source: :api) ==
               {:error, :forbidden}

      assert Guard.before_delete(%{doc: %{type: "barkifact"}, ctx: %{source: :worker}}) == :ok
      assert {:halt, _} = Guard.before_delete(%{doc: %{type: "barkifact"}, ctx: %{source: :api}})
    end
  end

  describe "the in-transaction rev fence" do
    test "a publish lands only over the rev its caller read" do
      locked = %{rev: "r2"}

      assert Guard.same_rev_in_transaction("barkifact", locked, %{}, barkifact_if_rev: "r2") ==
               :ok

      assert {:error, {:rev_mismatch, %{expected: "r1", actual: "r2"}}} =
               Guard.same_rev_in_transaction("barkifact", locked, %{}, barkifact_if_rev: "r1")

      # a first publish names no rev; other types are untouched
      assert Guard.same_rev_in_transaction("barkifact", locked, %{}, []) == :ok
      assert Guard.same_rev_in_transaction("post", locked, %{}, barkifact_if_rev: "x") == :ok
    end
  end

  describe "as_plugin/1" do
    test "the flag is cleared afterwards, even when the function raises" do
      refute Guard.plugin?()
      assert Guard.as_plugin(fn -> Guard.plugin?() end)
      refute Guard.plugin?()

      assert_raise RuntimeError, fn -> Guard.as_plugin(fn -> raise "boom" end) end
      refute Guard.plugin?()
    end

    test "the flag lives in the calling process only" do
      Guard.as_plugin(fn ->
        task = Task.async(fn -> Guard.plugin?() end)
        refute Task.await(task)
      end)
    end
  end
end
