defmodule Barkpark.Content.TagDocsPage do
  @moduledoc """
  One page of the tag detail read (`GET /v1/data/tags/:dataset/:tag`).

  Before this, `Content.docs_with_tag/4` with `order: :strength` read every
  carrier of the tag, so a common tag answered with the whole corpus in one
  body. The route now asks for `?limit` (default 100, clamped to 1..1000)
  rows from `?offset` (clamped to 0..100_000, the query route's bounds).

  `hasMore` is exact for the price of one row: the route reads `limit + 1`
  rows and `split/2` cuts the extra one off, the same trick
  `Content.list_documents_page/3` uses. A non-integer `?limit` / `?offset` is
  refused by the route before it gets here (`BarkparkWeb.StrictReadParams`).
  """

  import Ecto.Query
  alias Barkpark.Repo

  @default_limit 100
  @max_limit 1000
  @max_offset 100_000

  @doc """
  `{limit, offset}` from the raw `?limit` / `?offset` values, defaulted and
  clamped. Out-of-range values are clamped, never refused.
  """
  @spec window(term(), term()) :: {pos_integer(), non_neg_integer()}
  def window(limit, offset) do
    {to_int(limit, @default_limit) |> min(@max_limit) |> max(1),
     to_int(offset, 0) |> max(0) |> min(@max_offset)}
  end

  @doc """
  Runs `query`, bounded by `opts[:limit]` and `opts[:offset]` when the caller
  passed a limit. Without one it reads every row, as before.
  """
  @spec all(Ecto.Queryable.t(), keyword()) :: [term()]
  def all(query, opts) do
    case Keyword.fetch(opts, :limit) do
      {:ok, n} when is_integer(n) and n > 0 ->
        query
        |> limit(^n)
        |> offset(^Keyword.get(opts, :offset, 0))
        |> Repo.all()

      _ ->
        Repo.all(query)
    end
  end

  @doc """
  Cuts `limit + 1` rows to the page: `{page, has_more}`, where `has_more` is
  true only when the extra row came back.
  """
  @spec split([term()], pos_integer()) :: {[term()], boolean()}
  def split(rows, limit) do
    {page, rest} = Enum.split(rows, limit)
    {page, rest != []}
  end

  defp to_int(n, _default) when is_integer(n), do: n

  defp to_int(s, default) when is_binary(s) do
    case Integer.parse(s) do
      {n, ""} -> n
      _ -> default
    end
  end

  defp to_int(_, default), do: default
end
