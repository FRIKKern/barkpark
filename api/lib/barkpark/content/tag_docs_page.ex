defmodule Barkpark.Content.TagDocsPage do
  @moduledoc """
  One page of the tag-detail read (`GET /v1/data/tags/:dataset/:tag`).

  The strength-ranked `Content.docs_with_tag/4` read ended in a bare
  `Repo.all`, so a common tag sent every carrier in one body. `page/5` reads
  `limit + 1` rows at `offset` and keeps `limit`, so `hasMore` is exact: it
  says the extra row exists, never that the page merely came back full.

  Bounds match the index route: `limit` defaults to 100 and is clamped to
  1..1000, `offset` to 0..100_000, and `nextOffset` is withheld past that
  ceiling, where a further read would serve the same page again. A value
  that is not an integer never reaches here: the controller answers 400
  through `BarkparkWeb.StrictReadParams` first.
  """

  import Ecto.Query, only: [limit: 2, offset: 2]

  alias Barkpark.Content
  alias Barkpark.Repo

  @default_limit 100
  @max_limit 1000
  @max_offset 100_000

  @doc """
  Runs a ranked tag query, windowed when `opts` carries `:limit` (and
  `:offset`, default 0); without `:limit` every row is read, as before.
  """
  @spec all(Ecto.Queryable.t(), keyword()) :: [map()]
  def all(query, opts) do
    query
    |> window(Keyword.get(opts, :limit), Keyword.get(opts, :offset, 0))
    |> Repo.all()
  end

  defp window(query, nil, _skip), do: query
  defp window(query, n, skip), do: query |> limit(^n) |> offset(^skip)

  @doc """
  The `result` map for one page of `tag`'s published carriers, strongest
  first: `%{tag, documents, count, limit, offset, hasMore}`, plus
  `nextOffset` when another page exists. `params` holds the request's
  `"limit"` / `"offset"`; `scope_opts` the caller's tenancy scope.
  """
  @spec page(String.t(), [String.t()], String.t(), map(), keyword()) :: map()
  def page(tag, types, dataset, params, scope_opts) do
    limit = params |> int("limit", @default_limit) |> max(1) |> min(@max_limit)
    skip = params |> int("offset", 0) |> max(0) |> min(@max_offset)
    opts = [order: :strength, published_only: true, limit: limit + 1, offset: skip]
    rows = Content.docs_with_tag(tag, types, dataset, opts ++ scope_opts)
    {docs, extra} = Enum.split(rows, limit)
    has_more = extra != []

    result = %{
      tag: tag,
      documents: docs,
      count: length(docs),
      limit: limit,
      offset: skip,
      hasMore: has_more
    }

    if has_more and skip + limit <= @max_offset do
      Map.put(result, :nextOffset, skip + limit)
    else
      result
    end
  end

  defp int(params, key, default) do
    case Map.get(params, key) do
      n when is_integer(n) ->
        n

      s when is_binary(s) ->
        case Integer.parse(s) do
          {n, ""} -> n
          _ -> default
        end

      _ ->
        default
    end
  end
end
