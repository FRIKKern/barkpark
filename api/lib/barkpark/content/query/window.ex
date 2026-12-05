defmodule Barkpark.Content.Query.Window do
  @moduledoc """
  Runs a read with an optional `:limit` / `:offset` window. Without `:limit`
  the whole result is read, so callers that never pass one are unchanged.

  The tag detail read (`Content.docs_with_tag/4` with `order: :strength`) uses
  this: its route asks for one row past the page, so `hasMore` is exact.
  """

  import Ecto.Query, only: [limit: 2, offset: 2]

  alias Barkpark.Repo

  @spec all(Ecto.Queryable.t(), keyword()) :: [term()]
  def all(query, opts) do
    case Keyword.get(opts, :limit) do
      n when is_integer(n) and n > 0 ->
        query
        |> limit(^n)
        |> offset(^max(Keyword.get(opts, :offset, 0), 0))
        |> Repo.all()

      _ ->
        Repo.all(query)
    end
  end
end
