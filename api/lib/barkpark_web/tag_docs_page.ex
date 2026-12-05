defmodule BarkparkWeb.TagDocsPage do
  @moduledoc """
  The page window of the tag detail read, `GET /v1/data/tags/:dataset/:tag`.

  A common tag can sit on thousands of documents, so the read pages:
  `?limit` (default 100, clamped to 1..1000) and `?offset` (clamped to
  0..100_000, the list route's ceiling). A value that is not a whole number is
  refused with a 400 by `BarkparkWeb.StrictReadParams` before this runs.

  `read_opts/2` asks for one row past the page; `result/3` drops that row and
  reports `hasMore`, so the answer is exact, never guessed from a full page.
  `nextOffset` is present only when another page exists.
  """

  @default_limit 100
  @max_limit 1000
  @max_offset 100_000

  @doc "`{limit, offset}` from the query params, clamped."
  @spec window(map()) :: {pos_integer(), non_neg_integer()}
  def window(params) do
    {
      params |> Map.get("limit") |> to_int(@default_limit) |> min(@max_limit) |> max(1),
      params |> Map.get("offset") |> to_int(0) |> min(@max_offset) |> max(0)
    }
  end

  @doc """
  The `Content.docs_with_tag/4` options: strength order, published only, and
  a window one row past the page, followed by the caller's `scope_opts`.
  """
  @spec read_opts(map(), keyword()) :: keyword()
  def read_opts(params, scope_opts) do
    {limit, offset} = window(params)
    [order: :strength, published_only: true, limit: limit + 1, offset: offset] ++ scope_opts
  end

  @doc "The `result` body: at most `limit` documents, `hasMore`, `nextOffset`."
  @spec result(String.t(), [map()], map()) :: map()
  def result(tag, rows, params) do
    {limit, offset} = window(params)
    docs = Enum.take(rows, limit)
    has_more = length(rows) > limit
    next = offset + limit

    page = %{tag: tag, documents: docs, count: length(docs), limit: limit, offset: offset}
    page = Map.put(page, :hasMore, has_more)

    if has_more and next <= @max_offset, do: Map.put(page, :nextOffset, next), else: page
  end

  defp to_int(nil, default), do: default
  defp to_int(n, _default) when is_integer(n), do: n

  defp to_int(s, default) when is_binary(s) do
    case Integer.parse(s) do
      {n, ""} -> n
      _ -> default
    end
  end

  defp to_int(_, default), do: default
end
