defmodule BarkparkWeb.GroqController do
  @moduledoc """
  Sanity-compatible GROQ reads: `GET` and `POST`
  `/w/:workspace_slug/p/:project_slug/v{apiVersion}/data/query/:dataset`.

  The request and response follow Sanity's HTTP query API, so `@sanity/client`
  configured with this host as `apiHost` (docs/api-v1.md §4a) sends its
  queries here unchanged:

    * `GET ?query=<groq>&$name=<json>&perspective=…&returnQuery=false`
    * `POST {"query": "<groq>", "params": {"name": <json>}}`, with the same
      options in the query string (or the body).

  The response is `{"query", "result", "ms", "syncTags"}`; `query` is left out
  when `returnQuery=false`. `explain=true` adds `explain`, Barkpark's plan of
  each top-level `*[...]`: what SQL applies and what is checked in memory
  (`Barkpark.Groq.Explain`). Errors carry Barkpark's `{error: {code, message,
  request_id}}` plus Sanity's `description` and `type`, and for a syntax error
  `query`, `start` and `end`, which `@sanity/client` formats into its message.

  Auth and tenancy come from the route's pipeline, as for the other scoped
  document reads. A caller pinned to published reads (no token, a share, a
  `public-read` token) gets `perspective=published` whatever it asks for.
  """
  use BarkparkWeb, :controller

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  alias Barkpark.Content.WriteScope
  alias BarkparkWeb.{AnonPerspective, ErrorResponse, GroqParamShape, ReadPerspective}

  @perspectives ["published", "drafts", "raw", "previewDrafts"]

  @doc "The POST form: the same read, with the query and params in the body."
  def read_post(conn, params), do: read(conn, params)

  def read(conn, %{"dataset" => dataset} = params) do
    t0 = System.monotonic_time(:microsecond)
    params = unstack_perspective(params)

    with :ok <- known_dataset(dataset, conn),
         {:ok, query} <- query_text(params),
         {:ok, query_params} <- query_params(conn, params),
         :ok <- perspective_ok(params),
         :ok <- v1_perspective_ok(params) do
      result =
        Barkpark.Groq.query(query, query_params,
          dataset: dataset,
          perspective: resolve_perspective(conn, params),
          scope_opts: scope_opts(conn),
          identity: identity(conn),
          project_id: conn.path_params["project_slug"],
          source_map: source_map_mode(params)
        )

      case result do
        {:ok, %{result_json: result_json, sync_tags: tags} = out} ->
          ms = div(System.monotonic_time(:microsecond) - t0, 1000)
          explain = if explain?(params), do: Barkpark.Groq.Explain.explain(query, query_params)
          respond(conn, params, query, result_json, tags, ms, out[:source_map], explain)

        {:error, {:parse, error}} ->
          parse_error(conn, query, error)

        {:error, {:limit, message}} ->
          query_error(conn, 422, "queryLimitError", message)

        {:error, {:eval, message}} ->
          query_error(conn, 422, "queryEvaluationError", message)

        {:error, {:busy, message}} ->
          conn
          |> put_resp_header("retry-after", "1")
          |> query_error(503, "queryBusyError", message)
      end
    else
      {:error, :unknown_dataset} ->
        ErrorResponse.emit(conn, {:error, {:not_found, "dataset #{inspect(dataset)} not found"}})

      {:error, :missing_query} ->
        ErrorResponse.emit_fields(conn, 400, %{
          code: "malformed",
          message: "the query parameter is required",
          description: "the query parameter is required",
          hint: "Send the GROQ query in the query parameter: ?query=*[_type == \"post\"]",
          type: "queryParseError"
        })

      {:error, {:bad_param, name}} ->
        ErrorResponse.emit_custom(
          conn,
          400,
          "malformed",
          "parameter $#{name} is not valid JSON",
          %{
            parameter: "$" <> name
          }
        )

      {:error, {:bad_perspective, value}} ->
        ReadPerspective.refuse(conn, value, @perspectives)

      {:error, :v1_perspective} ->
        query_error(
          conn,
          400,
          "validationError",
          "Perspectives are not supported for this version"
        )
    end
  end

  @doc """
  Sanity's document read, `GET …/v{apiVersion}/data/doc/:dataset/:id[,id…]`
  (`client.getDocument` / `getDocuments`): `{"documents": [...], "omitted":
  [{"id", "reason": "existence"}]}`, by `_id` alone. It is the GROQ read
  `*[_id in $ids]` with the same dataset, scope, auth and perspective
  resolution as `read/2`; the default perspective is `raw`, so an id names
  exactly one stored document (a `drafts.` id its draft), as on Sanity. A
  caller pinned to published reads stays pinned. An id the caller cannot see
  is omitted with reason `existence`.
  """
  def documents(conn, %{"dataset" => dataset, "ids" => raw_ids} = params) do
    ids =
      raw_ids
      |> String.split(",")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    # A stack (`rX,drafts`) reads as the query read reads it, so a client set
    # to a stack can call `getDocument` too.
    params = params |> Map.put_new("perspective", "raw") |> unstack_perspective()

    with :ok <- known_dataset(dataset, conn),
         :ok <- perspective_ok(params) do
      result =
        Barkpark.Groq.query("*[_id in $ids]", %{"ids" => ids},
          dataset: dataset,
          perspective: resolve_perspective(conn, params),
          scope_opts: scope_opts(conn),
          identity: identity(conn),
          project_id: conn.path_params["project_slug"]
        )

      case result do
        {:ok, %{result_json: result_json}} ->
          by_id = result_json |> Jason.decode!() |> Map.new(&{&1["_id"], &1})

          json(conn, %{
            documents: for(id <- ids, doc = by_id[id], doc != nil, do: doc),
            omitted:
              for(id <- ids, not Map.has_key?(by_id, id), do: %{id: id, reason: "existence"})
          })

        {:error, {:limit, message}} ->
          query_error(conn, 422, "queryLimitError", message)

        {:error, {:busy, message}} ->
          conn
          |> put_resp_header("retry-after", "1")
          |> query_error(503, "queryBusyError", message)

        {:error, {_kind, message}} ->
          query_error(conn, 422, "queryEvaluationError", to_string(message))
      end
    else
      {:error, :unknown_dataset} ->
        ErrorResponse.emit(conn, {:error, {:not_found, "dataset #{inspect(dataset)} not found"}})

      {:error, {:bad_perspective, value}} ->
        ReadPerspective.refuse(conn, value, @perspectives)
    end
  end

  defp known_dataset(dataset, conn) do
    if WriteScope.read_dataset_known?(dataset, scope_opts(conn)),
      do: :ok,
      else: {:error, :unknown_dataset}
  end

  defp query_text(%{"query" => query}) when is_binary(query) and query != "", do: {:ok, query}
  defp query_text(_params), do: {:error, :missing_query}

  # GET carries `$name=<json>` pairs; POST carries a `params` object whose
  # values are already decoded. A `params` that is there but is not an object
  # (`[1]`, `5`, `null`) is refused, never read as no params.
  defp query_params(conn, params) do
    from_body =
      case Map.fetch(params, "params") do
        {:ok, %{} = map} ->
          map

        # `bp doc groq --params '{"slug":"x"}'` sends the object as a string.
        {:ok, json} when is_binary(json) ->
          case Jason.decode(json) do
            {:ok, %{} = map} -> map
            _ -> :invalid
          end

        {:ok, _} ->
          :invalid

        :error ->
          %{}
      end

    start = if from_body == :invalid, do: {:error, {:bad_param, "params"}}, else: {:ok, from_body}

    conn.query_params
    |> Enum.filter(fn {key, _} -> String.starts_with?(key, "$") end)
    |> Enum.reduce_while(start, fn
      _pair, {:error, _} = error ->
        {:halt, error}

      {"$" <> name, raw}, {:ok, acc} ->
        case GroqParamShape.decode(raw) do
          {:ok, value} -> {:cont, {:ok, Map.put(acc, name, value)}}
          :error -> {:halt, {:error, {:bad_param, name}}}
        end
    end)
  end

  # A perspective stack (task-acbe59f8b19baaf2): `@sanity/client` sends
  # `perspective: ['rX', 'drafts']` as `perspective=rX,drafts`, and the studio's
  # Presentation and next-sanity pass the stack the editor picked. Barkpark has
  # no releases yet, so a release id adds nothing, as Sanity answers an unknown
  # release: the stack reads as `drafts` when it holds `drafts` (or
  # `previewDrafts`), else `published`. `raw` cannot be stacked, as on Sanity;
  # such a stack, an empty member or an id with other characters is left as
  # sent and refused below. A lone unknown value (no comma) is refused too,
  # where Sanity reads it as a release: that refusal is what catches a typo
  # such as `drafst` (`ReadPerspective`).
  @release_id ~r/\A[A-Za-z0-9][A-Za-z0-9_.-]*\z/

  defp unstack_perspective(%{"perspective" => value} = params) when is_binary(value) do
    if String.contains?(value, ","),
      do: unstack(params, value, String.split(value, ",")),
      else: params
  end

  defp unstack_perspective(%{"perspective" => [_ | _] = list} = params) do
    if Enum.all?(list, &is_binary/1),
      do: unstack(params, Enum.join(list, ","), list),
      else: params
  end

  defp unstack_perspective(params), do: params

  defp unstack(params, value, members) do
    members = Enum.map(members, &String.trim/1)

    cond do
      "raw" in members or not Enum.all?(members, &Regex.match?(@release_id, &1)) ->
        Map.put(params, "perspective", value)

      Enum.any?(members, &(&1 in ["drafts", "previewDrafts"])) ->
        Map.put(params, "perspective", "drafts")

      true ->
        Map.put(params, "perspective", "published")
    end
  end

  defp perspective_ok(params) do
    case ReadPerspective.unsupported(params, @perspectives) do
      nil -> :ok
      value -> {:error, {:bad_perspective, value}}
    end
  end

  # API v1 predates perspectives: Sanity answers any but `raw` with this 400
  # (task-63b105dbf2e71209). v1 is otherwise read as current GROQ here; the
  # old GROQ-1 rules are not emulated.
  defp v1_perspective_ok(%{"api_version" => "1", "perspective" => p}) when p != "raw",
    do: {:error, :v1_perspective}

  defp v1_perspective_ok(_params), do: :ok

  defp resolve_perspective(conn, params) do
    params =
      case params["perspective"] do
        "previewDrafts" -> Map.put(params, "perspective", "drafts")
        _ -> params
      end

    AnonPerspective.resolve(conn, params)
  end

  defp identity(conn) do
    case conn.assigns[:api_token] do
      %{id: id} when is_binary(id) -> id
      _ -> nil
    end
  end

  defp respond(conn, params, query, result_json, tags, ms, source_map, explain) do
    return_query? = params["returnQuery"] not in ["false", false]

    result = Jason.Fragment.new(result_json)

    # Literal maps, so the /v1/data envelope convention can read them
    # (response_envelope_convention_test.exs): `result` plus Sanity's
    # `query`, `ms` and `syncTags`, `resultSourceMap` when asked, and
    # `explain` when asked.
    case {return_query?, source_map, explain} do
      {true, nil, nil} ->
        json(conn, %{query: query, result: result, ms: ms, syncTags: tags})

      {false, nil, nil} ->
        json(conn, %{result: result, ms: ms, syncTags: tags})

      {true, map, nil} ->
        json(conn, %{query: query, result: result, ms: ms, syncTags: tags, resultSourceMap: map})

      {false, map, nil} ->
        json(conn, %{result: result, ms: ms, syncTags: tags, resultSourceMap: map})

      {true, nil, plan} ->
        json(conn, %{query: query, result: result, ms: ms, syncTags: tags, explain: plan})

      {false, nil, plan} ->
        json(conn, %{result: result, ms: ms, syncTags: tags, explain: plan})

      {true, map, plan} ->
        json(conn, %{
          query: query,
          result: result,
          ms: ms,
          syncTags: tags,
          resultSourceMap: map,
          explain: plan
        })

      {false, map, plan} ->
        json(conn, %{
          result: result,
          ms: ms,
          syncTags: tags,
          resultSourceMap: map,
          explain: plan
        })
    end
  end

  # `explain=true`, in the query string or a POST body: Barkpark's plan of
  # each top-level `*[...]` (`Barkpark.Groq.Explain`).
  defp explain?(params), do: params["explain"] in ["true", true]

  # `resultSourceMap=true` or `withKeyArraySelector` (task-640e8371b8e468ce),
  # in the query string or a POST body; anything else asks for no map.
  defp source_map_mode(params) do
    case params["resultSourceMap"] do
      v when v in ["true", true] -> :plain
      "withKeyArraySelector" -> :keyed
      _ -> nil
    end
  end

  # A query's own hint: `malformed`'s default speaks of a JSON body, which a GROQ read
  # does not have (task-b85cf70ca346260a). A hint in the fields wins over that default.
  defp parse_error(conn, query, error) do
    ErrorResponse.emit_fields(conn, 400, %{
      code: "malformed",
      message: "GROQ syntax error at byte #{error.start}: #{error.description}",
      description: error.description,
      hint:
        "Fix the GROQ query between bytes start and end (the query parameter, URL-encoded); the request has no JSON body to change.",
      type: "queryParseError",
      query: query,
      start: error.start,
      end: error.end
    })
  end

  defp query_error(conn, status, type, message) do
    ErrorResponse.emit_fields(conn, status, %{
      code: "bad_request",
      message: message,
      description: message,
      type: type
    })
  end
end
