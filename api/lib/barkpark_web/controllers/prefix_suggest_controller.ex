defmodule BarkparkWeb.PrefixSuggestController do
  @moduledoc """
  `GET /w/:ws/p/:project/v1/data/suggest/:dataset?q=<prefix>`
  (task-80c016030f4a4657, GitHub #23007): search-as-you-type suggestions over
  titles, contributor names and series names. Scoped only: the flat `/v1`
  tree is deprecated (`Plugs.FlatTreeDeprecation`). `Barkpark.Search.PrefixSuggest` holds the matching
  rule; this controller reads the request and sets the cache headers.

  ## Parameters

    * `q`: the prefix. Every word must start a word of the value. Under two
      letters, blank or only punctuation answers an empty list.
    * `fields`: comma list of `title`, `contributor`, `series` (default all
      three). Anything else is a 400 `malformed`.
    * `limit`: suggestions to return, 1 to 20, default 8.
    * `type` / `types`: keep to one type, or a comma list of types.

  Only published documents are read, whoever asks.

  ## Cache headers

  An answer that is a function of the URL alone is `cache-control: public,
  max-age=30, s-maxage=300, stale-while-revalidate=600` with a strong `etag`,
  and a matching `if-none-match` is a 304. Two callers get one:

    * a request with no credential of any kind (where the scope admits one);
    * a public-read token (the credential a site ships in its pages) on the
      scoped URL, which names the workspace and project. It is answered as an
      anonymous reader of that scope is: published documents of public types,
      public fields, unowned rows. That only ever narrows what the token
      could read, and it makes the answer the same for every such caller.

  Every other credential (a member's token or session, a grant, a preview)
  can change which tenant, types, fields and rows the answer covers, so its
  answer is `cache-control: private, no-store`. Every answer carries
  `vary: authorization` and `server-timing: suggest;dur=<ms>`.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Search.{HitEnvelope, PrefixSuggest}
  alias BarkparkWeb.ErrorResponse
  alias BarkparkWeb.Http.IfNoneMatch

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]
  import BarkparkWeb.ParamCoercion, only: [bin: 1]

  @default_limit 8
  @max_limit 20

  # The search ranks this many documents per requested suggestion: a hit can
  # match the prefix in a field that is not configured, and one contributor
  # or series can sit on many hits.
  @pool_factor 4
  @max_pool 60

  @public_cache "public, max-age=30, s-maxage=300, stale-while-revalidate=600"
  @private_cache "private, no-store"

  def suggest(conn, %{"dataset" => dataset} = params) do
    case PrefixSuggest.parse_fields(params["fields"]) do
      {:ok, fields} ->
        {cache, caller_context} = audience(conn)
        run(conn, dataset, params, fields, cache, caller_context)

      {:error, unknown} ->
        ErrorResponse.emit_custom(
          conn,
          400,
          "malformed",
          "fields takes a comma list of " <>
            Enum.join(PrefixSuggest.fields(), ", ") <> "; got " <> inspect(unknown),
          %{parameter: "fields", received: params["fields"]}
        )
    end
  end

  defp run(conn, dataset, params, fields, cache, caller_context) do
    t0 = System.monotonic_time(:microsecond)
    words = PrefixSuggest.words(params["q"])
    limit = parse_limit(params["limit"])

    suggestions =
      case words do
        [] -> []
        _ -> suggestions(conn, dataset, params, words, fields, limit, caller_context)
      end

    body = %{
      query: Enum.join(words, " "),
      fields: fields,
      result: suggestions,
      syncTags: ["bp:ds:#{dataset}:documents:search"]
    }

    us = System.monotonic_time(:microsecond) - t0

    conn
    |> put_resp_header("server-timing", "suggest;dur=#{Float.round(us / 1000, 1)}")
    |> put_vary_authorization()
    |> respond(cache, Jason.encode_to_iodata!(body))
  end

  defp suggestions(conn, dataset, params, words, fields, limit, caller_context) do
    query = Enum.join(words, " ")

    opts =
      conn
      |> scope_opts()
      |> Keyword.merge(
        type: bin(params["type"]),
        types: parse_types(params["types"]),
        # Never drafts, whoever asks: a suggestion is for the published site.
        perspective: :published,
        limit: min(limit * @pool_factor, @max_pool),
        offset: 0,
        engine: "postgres",
        suggest: true,
        match: :all,
        # Any field list without a heavy key drops `body`/`blocks`/`cells`
        # from the rows at the database; every other content key stays.
        fields: "_id",
        caller_context: caller_context
      )

    # The two reads are independent: run them side by side.
    series_task =
      if "series" in fields,
        do: Task.async(fn -> PrefixSuggest.series_documents(words, dataset, opts, limit * 2) end)

    {found, meta} =
      if Enum.any?(fields, &(&1 in ["title", "contributor"])) do
        {docs, _count, meta} = Content.search_documents(query, dataset, opts)
        {docs, meta}
      else
        {[], %{}}
      end

    series = if series_task, do: Task.await(series_task, 15_000), else: []

    seen = MapSet.new(found, & &1.id)
    docs = found ++ Enum.reject(series, &MapSet.member?(seen, &1.id))

    # One schema read per type, not one per document.
    resolve = schema_resolver(conn, dataset)
    schemas = docs |> Enum.map(& &1.type) |> Enum.uniq() |> Map.new(&{&1, resolve.(&1)})
    schema_for = &Map.get(schemas, &1)

    # The hit envelope applies the field visibility rules: a field the caller
    # may not read is not in these documents, so it can never suggest.
    %{documents: visible} =
      HitEnvelope.build(docs, length(docs), query, meta,
        caller_context: caller_context,
        schema_resolver: schema_for,
        fields: nil,
        view: nil,
        body_chars: nil,
        offset: 0
      )

    PrefixSuggest.from_hits(visible, words, fields, schema_for, limit)
  end

  defp respond(conn, :public, json) do
    etag = ~s("#{:crypto.hash(:sha256, json) |> Base.url_encode64(padding: false)}")

    conn =
      conn
      |> put_resp_header("cache-control", @public_cache)
      |> put_resp_header("etag", etag)

    if IfNoneMatch.match?(conn, etag) do
      conn |> send_resp(304, "") |> halt()
    else
      send_json(conn, json)
    end
  end

  defp respond(conn, :private, json) do
    conn
    |> put_resp_header("cache-control", @private_cache)
    |> send_json(json)
  end

  defp send_json(conn, json) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(200, json)
  end

  # `{cache, caller_context}`: whether the answer may be stored by a shared
  # cache, and who it is computed for. See the moduledoc.
  defp audience(conn) do
    ctx = CallerContext.from_conn(conn)
    scope = scope_opts(conn)

    cond do
      scope[:grant_scoped] == true or Keyword.has_key?(scope, :only_doc_ids) ->
        {:private, ctx}

      is_nil(conn.assigns[:api_token]) and match?(%CallerContext{principal_type: :anonymous}, ctx) ->
        {:public, ctx}

      scoped_url?(conn) and not Content.Schema.bypasses_visibility_gate?(ctx) ->
        {:public, CallerContext.anonymous()}

      true ->
        {:private, ctx}
    end
  end

  defp scoped_url?(conn),
    do:
      is_binary(conn.path_params["workspace_slug"]) and
        is_binary(conn.path_params["project_slug"])

  defp put_vary_authorization(conn) do
    existing =
      conn
      |> get_resp_header("vary")
      |> Enum.flat_map(&String.split(&1, ","))
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    merged =
      if Enum.any?(existing, &(String.downcase(&1) == "authorization")),
        do: existing,
        else: existing ++ ["authorization"]

    put_resp_header(conn, "vary", Enum.join(merged, ", "))
  end

  defp schema_resolver(conn, dataset) do
    opts = scope_opts(conn)

    fn type ->
      case Content.Schema.get_schema_for_redaction(type, dataset, opts) do
        {:ok, schema} -> schema
        _ -> nil
      end
    end
  end

  defp parse_limit(value) do
    case bin(value) && Integer.parse(value) do
      {n, ""} -> n |> max(1) |> min(@max_limit)
      _ -> @default_limit
    end
  end

  defp parse_types(csv) when is_binary(csv) do
    case csv |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == "")) do
      [] -> nil
      types -> types
    end
  end

  defp parse_types(_), do: nil
end
