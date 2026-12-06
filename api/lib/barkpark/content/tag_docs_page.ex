defmodule Barkpark.Content.TagDocsPage do
  @moduledoc """
  One page of the tag detail read, `GET /v1/data/tags/:dataset/:tag`.

  `Content.docs_with_tag/4` with `order: :strength` ended in a bare
  `Repo.all/1`, so a common tag sent every carrier in one body. The paging
  lives here so `Content.Query` and `QueryController` stay at their line
  baselines: `read_opts/1` turns `?limit` / `?offset` into opts that read one
  row past the page, `all/2` applies that window, and `result/3` says whether
  more exist from that extra row (never a COUNT).

  Bounds match the document index route: `limit` 1..1000 (default 100),
  `offset` 0..100_000. A value that is not a whole number is refused with a
  400 before this runs (`BarkparkWeb.StrictReadParams`); a whole number out of
  range is clamped, and the echoed `limit` / `offset` show the clamp.
  """

  import Ecto.Query, only: [limit: 2, offset: 2]

  alias Barkpark.Repo

  @default_limit 100
  @max_limit 1000
  @max_offset 100_000

  @doc "The page bounds `{limit, offset}` from the request params, clamped."
  @spec bounds(map()) :: {pos_integer(), non_neg_integer()}
  def bounds(params) when is_map(params) do
    page_limit = params |> Map.get("limit") |> to_int(@default_limit) |> max(1)
    page_offset = params |> Map.get("offset") |> to_int(0) |> max(0)
    {min(page_limit, @max_limit), min(page_offset, @max_offset)}
  end

  @doc "`docs_with_tag/4` opts for one strength-ranked published page, one row past the limit."
  @spec read_opts(map()) :: keyword()
  def read_opts(params) do
    {page_limit, page_offset} = bounds(params)
    [order: :strength, published_only: true, limit: page_limit + 1, offset: page_offset]
  end

  @doc """
  Run `query` inside the `:limit` / `:offset` window from `opts`. Without a
  `:limit` the whole set comes back, as it did before paging.
  """
  @spec all(Ecto.Queryable.t(), keyword()) :: [term()]
  def all(query, opts) do
    case Keyword.get(opts, :limit) do
      n when is_integer(n) and n > 0 ->
        query |> limit(^n) |> offset(^max(Keyword.get(opts, :offset) || 0, 0)) |> Repo.all()

      _ ->
        Repo.all(query)
    end
  end

  @doc """
  The `result` body for rows read with `read_opts/1`: at most `limit`
  documents, `hasMore` true when the extra row came back, and `nextOffset`
  (the `?offset=` of the next page) only then, withheld past the offset
  ceiling where a further read would serve the same page again.
  """
  @spec result(String.t(), [map()], map()) :: map()
  def result(tag, rows, params) do
    {page_limit, page_offset} = bounds(params)
    {docs, extra} = Enum.split(rows, page_limit)
    has_more = extra != []
    next = page_offset + page_limit

    body = %{
      tag: tag,
      documents: docs,
      count: length(docs),
      limit: page_limit,
      offset: page_offset,
      hasMore: has_more
    }

    if has_more and next <= @max_offset, do: Map.put(body, :nextOffset, next), else: body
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
