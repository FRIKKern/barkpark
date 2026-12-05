defmodule BarkparkWeb.TagDocsPage do
  @moduledoc """
  `?limit` / `?offset` paging for `GET /v1/data/tags/:dataset/:tag`.

  The bounds match the index route (`QueryController.query_index/4`): limit
  defaults to 100 and clamps to 1..1000, offset clamps to 0..100_000. A value
  that is not a whole number is refused before this runs
  (`BarkparkWeb.StrictReadParams`). The read asks for `limit + 1` rows; the
  extra row only answers `hasMore` and is never shown. `nextOffset` is set
  only when a next page exists and stays inside the offset ceiling.
  """

  @default_limit 100
  @max_limit 1000
  @max_offset 100_000

  @doc "The clamped `{limit, offset}` for `params`."
  @spec window(map()) :: {pos_integer(), non_neg_integer()}
  def window(params) do
    limit = params |> int("limit", @default_limit) |> min(@max_limit) |> max(1)
    offset = params |> int("offset", 0) |> min(@max_offset) |> max(0)
    {limit, offset}
  end

  @doc "Content read options for the window: one row past the page, for `hasMore`."
  @spec read_opts({pos_integer(), non_neg_integer()}) :: keyword()
  def read_opts({limit, offset}), do: [limit: limit + 1, offset: offset]

  @doc "The `result` body for one page of `rows` (read with `read_opts/1`)."
  @spec result(String.t(), [map()], {pos_integer(), non_neg_integer()}) :: map()
  def result(tag, rows, {limit, offset}) do
    docs = Enum.take(rows, limit)
    has_more = length(rows) > limit

    body = %{
      tag: tag,
      documents: docs,
      count: length(docs),
      limit: limit,
      offset: offset,
      hasMore: has_more
    }

    next = offset + limit
    if has_more and next <= @max_offset, do: Map.put(body, :nextOffset, next), else: body
  end

  defp int(params, key, default) do
    case Map.get(params, key) do
      value when is_integer(value) ->
        value

      value when is_binary(value) ->
        case Integer.parse(value) do
          {n, ""} -> n
          _ -> default
        end

      _ ->
        default
    end
  end
end
