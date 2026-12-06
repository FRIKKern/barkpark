defmodule Barkpark.Content.TagDocsWindow do
  @moduledoc """
  Runs the strength-ranked tag detail query of `Content.docs_with_tag/4` with
  the caller's `:limit` and `:offset`, so a common tag reads one page instead
  of every carrier. Without either option it is plain `Repo.all/1`, so a
  caller that never asked for a page reads exactly what it read before.
  """

  import Ecto.Query, only: [limit: 2, offset: 2]

  alias Barkpark.Repo

  @spec all(Ecto.Queryable.t(), keyword()) :: [term()]
  def all(query, opts) do
    query
    |> maybe_limit(Keyword.get(opts, :limit))
    |> maybe_offset(Keyword.get(opts, :offset))
    |> Repo.all()
  end

  defp maybe_limit(query, n) when is_integer(n), do: limit(query, ^n)
  defp maybe_limit(query, _), do: query

  defp maybe_offset(query, n) when is_integer(n), do: offset(query, ^n)
  defp maybe_offset(query, _), do: query
end
