defmodule BarkparkWeb.ListenFilterContextTest do
  @moduledoc """
  A listen `?query=` reads the stream's own dataset and project, as the query
  API does: `sanity::dataset()`, `sanity::projectId()` and `documents::get`
  answer from the URL the stream was opened on.
  """
  use ExUnit.Case, async: true

  alias BarkparkWeb.ListenFilter

  @doc_a %{"_id" => "a", "_type" => "post", "self" => %{"_ref" => "dataset:blog.production:a"}}

  defp hits?(query, path, doc \\ @doc_a) do
    {:ok, filter} = ListenFilter.parse(%{"query" => query}, path)
    ListenFilter.query_match?(filter.query, doc)
  end

  test "sanity::dataset() is the stream's dataset" do
    path = %{"dataset" => "production"}

    assert hits?(~s|*[sanity::dataset() == "production"]|, path)
    refute hits?(~s|*[sanity::dataset() == "staging"]|, path)
  end

  test "sanity::projectId() is the project slug of a project URL" do
    path = %{"dataset" => "production", "project_slug" => "blog"}

    assert hits?(~s|*[sanity::projectId() == "blog"]|, path)
    refute hits?(~s|*[sanity::projectId() == "shop"]|, path)
  end

  test "documents::get resolves a reference to this project and dataset" do
    path = %{"dataset" => "production", "project_slug" => "blog"}

    assert hits?(~s|*[documents::get(self)._id == "a"]|, path)
    refute hits?(~s|*[documents::get(self)._id == "a"]|, %{"dataset" => "staging"})
  end

  test "without a path the context stays empty" do
    refute hits?(~s|*[sanity::dataset() == "production"]|, %{})
    assert hits?(~s|*[!defined(sanity::dataset())]|, %{})
  end
end
