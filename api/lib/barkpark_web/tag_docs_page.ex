defmodule BarkparkWeb.TagDocsPage do
  @moduledoc """
  Pages the tag detail read, `GET /v1/data/tags/:dataset/:tag`.

  A common tag used to answer every carrier in one body. The read now takes
  `?limit` (default 100, clamped to 1..1000) and `?offset` (clamped to
  0..100_000): the same bounds, and the same 400 for a value that is not a
  whole number, as the document index route. It reads one row past the page,
  so `hasMore` is exact without a COUNT, and `nextOffset` is present only when
  a next page exists (withheld past the offset ceiling, like the index route).
  """

  import Phoenix.Controller, only: [json: 2]

  alias BarkparkWeb.StrictReadParams

  @max_offset 100_000

  @doc """
  Refuse a malformed `?limit`/`?offset` with the 400; otherwise call `read`
  with `[limit: limit + 1, offset: offset]` and answer the page.
  """
  @spec respond(Plug.Conn.t(), map(), String.t(), String.t(), (keyword() -> [map()])) ::
          Plug.Conn.t()
  def respond(conn, params, tag, dataset, read) do
    case StrictReadParams.malformed_int(params, ["limit", "offset"]) do
      nil ->
        limit = params |> int("limit", 100) |> min(1000) |> max(1)
        offset = params |> int("offset", 0) |> max(0) |> min(@max_offset)
        {docs, rest} = read.(limit: limit + 1, offset: offset) |> Enum.split(limit)
        has_more = rest != []

        result =
          %{tag: tag, documents: docs, count: length(docs)}
          |> Map.merge(%{limit: limit, offset: offset, hasMore: has_more})
          |> put_next_offset(has_more, offset + limit)

        json(conn, %{result: result, syncTags: ["bp:ds:#{dataset}:tags:#{tag}"]})

      bad ->
        StrictReadParams.refuse_int(conn, bad)
    end
  end

  # `malformed_int/2` has already refused anything that is not a whole number.
  defp int(params, key, default) do
    case Map.get(params, key) do
      nil -> default
      n when is_integer(n) -> n
      s -> s |> Integer.parse() |> elem(0)
    end
  end

  defp put_next_offset(result, true, next) when next <= @max_offset,
    do: Map.put(result, :nextOffset, next)

  defp put_next_offset(result, _has_more, _next), do: result
end
