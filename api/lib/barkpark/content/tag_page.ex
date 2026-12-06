defmodule Barkpark.Content.TagPage do
  @moduledoc """
  The row read behind `Content.docs_with_tag/4`'s `order: :strength` branch,
  paged in SQL when the caller passes `:limit` (and optionally `:offset`).

  Without `:limit` it is a plain `Repo.all/1`, so callers that never asked for
  a page keep reading every carrier. The tag-detail route passes `limit + 1`
  so it can tell an exhausted page from a truncated one
  (`BarkparkWeb.TagDocsPage`).
  """

  import Ecto.Query, only: [limit: 2, offset: 2]

  alias Barkpark.Repo

  @doc "Runs `query`, limited and offset when `opts` carries `:limit`."
  @spec all(Ecto.Query.t(), keyword()) :: [term()]
  def all(query, opts) do
    case Keyword.get(opts, :limit) do
      n when is_integer(n) ->
        query
        |> limit(^n)
        |> offset(^Keyword.get(opts, :offset, 0))
        |> Repo.all()

      _ ->
        Repo.all(query)
    end
  end
end
