defmodule Barkpark.Content.TagPage do
  @moduledoc """
  The page window for the tag-detail read, `Content.Query.docs_with_tag/4`
  with `order: :strength`. Without it a common tag returned every carrier in
  one body. `:limit` and `:offset` in `opts` cap and skip rows in SQL; either
  one absent leaves the read as it was. Callers ask for one row more than
  they show, so `hasMore` is exact (`BarkparkWeb.TagDocsPage`).
  """

  import Ecto.Query, only: [limit: 2, offset: 2]

  alias Barkpark.Repo

  @doc "Run `query` with the `:limit` / `:offset` from `opts` applied, when given."
  @spec all(Ecto.Queryable.t(), keyword()) :: [map()]
  def all(query, opts) do
    query
    |> maybe_limit(Keyword.get(opts, :limit))
    |> maybe_offset(Keyword.get(opts, :offset))
    |> Repo.all()
  end

  defp maybe_limit(query, n) when is_integer(n) and n > 0, do: limit(query, ^n)
  defp maybe_limit(query, _), do: query

  defp maybe_offset(query, n) when is_integer(n) and n > 0, do: offset(query, ^n)
  defp maybe_offset(query, _), do: query
end
