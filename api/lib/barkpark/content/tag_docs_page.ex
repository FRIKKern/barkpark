defmodule Barkpark.Content.TagDocsPage do
  @moduledoc """
  One page of the tag detail read, `GET /v1/data/tags/:dataset/:tag`.

  The strength-ranked `Content.docs_with_tag/4` read used to end in a bare
  `Repo.all`, so a common tag answered with every carrier at once. A page is
  now `?limit` (default 100, clamped to 1..1000) documents from `?offset`
  (default 0, clamped to 0..100_000), the same bounds as the query route.

  The read asks for `limit + 1` rows: when the extra row comes back, `hasMore`
  is true and `nextOffset` names the next page, so the answer is exact without
  a COUNT. `nextOffset` is withheld past the 100_000 offset ceiling, where a
  further read would be clamped back onto this page.

  A malformed `?limit`/`?offset` (not an integer) is refused by the controller
  with `BarkparkWeb.StrictReadParams` before this module is reached.
  """

  import Ecto.Query, only: [limit: 3, offset: 3]

  alias Barkpark.Content

  @default_limit 100
  @max_limit 1000
  @max_offset 100_000

  @doc """
  The tag detail result for `params`: `tag`, `documents`, `count`, `limit`,
  `offset`, `hasMore`, and `nextOffset` when another page exists.
  `scope_opts` is the caller's tenancy scope, threaded unchanged.
  """
  @spec read(String.t(), [String.t()], String.t(), map(), keyword()) :: map()
  def read(tag, types, dataset, params, scope_opts) do
    {limit, offset} = bounds(params)
    page = [order: :strength, published_only: true, limit: limit + 1, offset: offset]
    rows = Content.docs_with_tag(tag, types, dataset, page ++ scope_opts)
    result(tag, rows, limit, offset)
  end

  @doc "The clamped `{limit, offset}` a request asks for."
  @spec bounds(map()) :: {pos_integer(), non_neg_integer()}
  def bounds(params) do
    limit = params |> Map.get("limit") |> to_int(@default_limit) |> min(@max_limit) |> max(1)
    offset = params |> Map.get("offset") |> to_int(0) |> max(0) |> min(@max_offset)
    {limit, offset}
  end

  @doc """
  Applies `:limit`/`:offset` from `opts` to a query. Without `:limit` the
  query is returned unchanged, so callers that never page read every row.
  """
  @spec window(Ecto.Queryable.t(), keyword()) :: Ecto.Queryable.t()
  def window(query, opts) do
    case Keyword.get(opts, :limit) do
      n when is_integer(n) and n > 0 ->
        query |> limit(^n) |> offset(^Keyword.get(opts, :offset, 0))

      _ ->
        query
    end
  end

  @doc "The page envelope for `rows` read with `limit + 1`."
  @spec result(String.t(), list(), pos_integer(), non_neg_integer()) :: map()
  def result(tag, rows, limit, offset) do
    {docs, extra} = Enum.split(rows, limit)
    has_more = extra != []
    next = offset + limit

    page = %{
      tag: tag,
      documents: docs,
      count: length(docs),
      limit: limit,
      offset: offset,
      hasMore: has_more
    }

    if has_more and next <= @max_offset, do: Map.put(page, :nextOffset, next), else: page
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
