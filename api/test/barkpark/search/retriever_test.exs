defmodule Barkpark.Search.RetrieverTest do
  @moduledoc """
  Unit tests for Barkpark.Search.Retrievers — the engine-to-module registry
  that backs the Retriever behaviour contract. All functions are pure
  (config-only, no DB), so async: true is safe.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Search.{DocumentsRetriever, Retrievers}

  describe "resolve/1" do
    test "returns DocumentsRetriever for the default postgres engine" do
      assert Retrievers.resolve(%{"engine" => "postgres"}) == DocumentsRetriever
    end

    test "falls back to DocumentsRetriever when engine key is absent" do
      assert Retrievers.resolve(%{}) == DocumentsRetriever
    end

    test "falls back to DocumentsRetriever for an unknown engine (never takes a surface dark)" do
      assert Retrievers.resolve(%{"engine" => "nonexistent_engine_xyz"}) == DocumentsRetriever
    end

    test "falls back to DocumentsRetriever when engine value is nil" do
      assert Retrievers.resolve(%{"engine" => nil}) == DocumentsRetriever
    end
  end

  describe "reindex/3" do
    test "an engine nobody serves is :not_found (the Indx plugin off)" do
      assert Retrievers.reindex("nonexistent_engine_xyz", "production", []) ==
               {:error, :not_found}
    end

    test "an engine whose retriever does not rebuild is :not_found" do
      assert Retrievers.reindex("postgres", "production", []) == {:error, :not_found}
    end

    test "the Indx plugin declares the indx engine, which rebuilds" do
      assert %{"indx" => retriever} = Barkpark.Plugins.Indx.search_retrievers()
      assert Code.ensure_loaded?(retriever)
      assert function_exported?(retriever, :reindex, 2)
    end
  end

  describe "registry/0" do
    test "always includes the built-in postgres → DocumentsRetriever mapping" do
      registry = Retrievers.registry()
      assert is_map(registry)
      assert Map.get(registry, "postgres") == DocumentsRetriever
    end

    test "registry keys are all strings" do
      registry = Retrievers.registry()
      assert Enum.all?(Map.keys(registry), &is_binary/1)
    end
  end
end
