defmodule BarkparkWeb.TagDocsPage do
  @moduledoc """
  Paging for the tag detail read, `GET /v1/data/tags/:dataset/:tag`.

  `?limit` defaults to 100 and is clamped to 1..1000; `?offset` defaults to 0
  and is clamped to 0..100_000, the same bounds the document index uses. The
  read asks `Content.docs_with_tag/4` for `limit + 1` rows, so `hasMore` is
  exact without a COUNT, and `nextOffset` appears only when a next page exists.
  A malformed `?limit` / `?offset` is refused with a 400 before this runs
  (`BarkparkWeb.StrictReadParams`), so the parse here never meets one.
  """

  alias Barkpark.Content

  @default_limit 100
  @max_limit 1000
  @max_offset 100_000

  @doc """
  The tag detail `result` map: the strength-ranked carriers of `tag` in
  `types`, one page of them, with `count`, `limit`, `offset`, `hasMore` and,
  when there is a next page, `nextOffset`.
  """
  @spec read(String.t(), [String.t()], String.t(), map(), keyword()) :: map()
  def read(tag, types, dataset, params, scope_opts) do
    limit = params |> int("limit", @default_limit) |> max(1) |> min(@max_limit)
    offset = params |> int("offset", 0) |> max(0) |> min(@max_offset)

    rows =
      Content.docs_with_tag(
        tag,
        types,
        dataset,
        [order: :strength, published_only: true, limit: limit + 1, offset: offset] ++
          scope_opts
      )

    docs = Enum.take(rows, limit)
    has_more = length(rows) > limit

    %{
      tag: tag,
      documents: docs,
      count: length(docs),
      limit: limit,
      offset: offset,
      hasMore: has_more
    }
    |> put_next_offset(has_more, limit + offset)
  end

  # Withheld past the offset ceiling, where a further read would be clamped
  # back onto this same page rather than advance.
  defp put_next_offset(result, true, next) when next <= @max_offset,
    do: Map.put(result, :nextOffset, next)

  defp put_next_offset(result, _has_more, _next), do: result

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
