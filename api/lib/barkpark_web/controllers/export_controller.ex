defmodule BarkparkWeb.ExportController do
  @moduledoc """
  The backup verb: streams every document in a dataset as NDJSON.

  The response status is committed the moment `send_chunked/2` runs, so a
  failure part-way through can never be re-reported as a status code. That
  makes the honest-outcome rule load-bearing here: when the socket dies
  mid-stream the export must HALT and say, in the log, exactly how far it got
  — never raise, and never fall silent leaving the owner with a truncated
  backup that looks complete.

  Two mechanisms keep that promise, in this order:

    1. **Decide what can be decided BEFORE the first byte.** `?type` is pure
       query-string input on a route that declares no `type` path param, so a
       client can hand us `?type[]=post` (a list) or `?type[k]=v` (a map).
       Either shape is truthy, so it used to be pinned straight into
       `d.type == ^type` against a `:string` column — `Repo.stream` raised an
       `Ecto.Query.CastError` INSIDE the already-chunked response, where
       `phoenix_ecto`'s CastError→400 mapping cannot reach it. The caller got a
       200 with an empty body and no terminating chunk; nothing was logged.
       `validate_type/1` now refuses the request with a real 400 while the conn
       is still unchunked.

    2. **Say so when the stream fails anyway.** Everything after
       `send_chunked/2` — row decoding, per-type schema resolution, envelope
       rendering, JSON encoding — can still raise, and by then no status change
       is possible. `stream_export/3` rescues, logs how far the export got, and
       writes a terminating `{"_barkpark_export":"incomplete", …}` NDJSON line
       so a restore can tell a truncated dump from a complete one in-band. The
       marker deliberately carries no `_id`/`_type`, so it can never be mistaken
       for a document.
  """
  use BarkparkWeb, :controller

  require Logger

  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Groq.DocumentSource
  alias Barkpark.Repo
  alias BarkparkWeb.{AnonPerspective, ErrorResponse, ReadPerspective}

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  # task-c14e213b4a7b0ef1: `?perspective` was never read, so `bp export
  # --perspective published`, the raw route and the SDK's
  # exportDataset({perspective: "published"}) all streamed every draft.
  @perspectives ["published", "drafts", "raw"]

  # How long one export may hold its streaming transaction. Without it the
  # Repo's 15 s default applies, and DBConnection drops the connection under
  # any export that takes longer: gyl's gyldendal-no export died at 22,500
  # documents every time and sent the INCOMPLETE marker. The cap still ends
  # an export a stalled client keeps open.
  @stream_timeout :timer.minutes(10)

  def export(conn, %{"dataset" => dataset} = params) do
    with {:ok, type} <- validate_type(params["type"]),
         {:ok, perspective} <- resolve_perspective(conn, params) do
      stream_export(conn, dataset, if(type, do: [type: type], else: []), perspective)
    else
      {:refuse_perspective, value} ->
        refuse_perspective(conn, value)

      :error ->
        # Refused BEFORE `send_chunked/2` — the status line is still ours to
        # choose, which is the whole point of validating here rather than
        # letting the cast blow up inside the chunked body.
        ErrorResponse.emit_custom(
          conn,
          400,
          "invalid_filter",
          "the `type` filter must be a single string — a repeated or nested " <>
            "`type` parameter (`?type[]=post`, `?type[k]=post`) is not supported"
        )
    end
  end

  @doc """
  Sanity's export, `GET /v{apiVersion}/data/export/:dataset` (read by
  `@sanity/export` and `sanity dataset export`): the same stream, read checks
  and redaction as `export/2`, each line the document as GROQ renders it raw
  (no `_draft` / `_publishedId`), narrowed by `?types=a,b`.
  """
  def sanity_export(conn, %{"dataset" => dataset} = params) do
    with {:ok, types} <- validate_types(params["types"]),
         {:ok, perspective} <- resolve_perspective(conn, params) do
      opts = if(types, do: [types: types], else: []) ++ [shape: &sanity_document/2]
      stream_export(conn, dataset, opts, perspective)
    else
      {:refuse_perspective, value} ->
        refuse_perspective(conn, value)

      {:error, message} ->
        ErrorResponse.emit_custom(conn, 400, "invalid_filter", message)
    end
  end

  defp sanity_document(doc, schema) do
    doc |> DocumentSource.to_sanity() |> DocumentSource.put_item_types(schema)
  end

  # Refused before `send_chunked/2`, the same door and envelope every other
  # read route uses for an unsupported `?perspective`.
  defp refuse_perspective(conn, value) do
    ReadPerspective.refuse(conn, value, @perspectives,
      message:
        "unsupported perspective #{inspect(value)} for export — supported values are " <>
          "published, drafts and raw"
    )
  end

  @max_types 50
  @type_name ~r/\A[A-Za-z_][A-Za-z0-9_.\-]{0,127}\z/

  # `?types=post,author`: at most @max_types names, each a plain type name.
  # Blank or absent means every type.
  defp validate_types(nil), do: {:ok, nil}

  defp validate_types(raw) when is_binary(raw) do
    names = raw |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
    bad = Enum.find(names, &(not Regex.match?(@type_name, &1)))

    cond do
      names == [] ->
        {:ok, nil}

      length(names) > @max_types ->
        {:error, "`types` takes at most #{@max_types} type names, got #{length(names)}"}

      bad ->
        {:error, "`types` holds #{inspect(bad)}, which is not a type name"}

      true ->
        {:ok, Enum.uniq(names)}
    end
  end

  defp validate_types(_other),
    do: {:error, "the `types` filter must be one comma-separated string (`?types=post,author`)"}

  # `type` is query-string input with nothing to override it, so its SHAPE is
  # attacker-chosen. Only a bare string (or nothing) may reach the query.
  defp validate_type(nil), do: {:ok, nil}
  defp validate_type(type) when is_binary(type), do: {:ok, type}
  defp validate_type(_other), do: :error

  # WHICH LENS, AND WHO GETS WHICH DEFAULT.
  #
  # An explicit, supported `?perspective` is honoured, except that a caller
  # `AnonPerspective` pins to published (a `public-read` token or no token) is
  # pinned here too. The `:require_token` pipeline already refuses those callers
  # this route, so the pin is defence in depth, not the fence.
  #
  # No `?perspective` means a per-tier default. docs/api-v1.md never stated
  # one, and the SDK documents "server default raw":
  #
  #   * an EDITOR (a write/admin token, or an admin/owner/editor session) gets
  #     `raw`. That is the backup this verb exists for, and it is byte-identical
  #     to every export taken before this change.
  #   * everyone else (a `read` token) gets `published`, the same default
  #     `/v1/data/query` has always given that tier. A read-only reader who
  #     wants drafts asks for them, exactly as on the query route.
  defp resolve_perspective(conn, params) do
    case ReadPerspective.unsupported(params, @perspectives) do
      nil ->
        cond do
          AnonPerspective.anon_pinned?(conn) -> {:ok, :published}
          is_binary(params["perspective"]) -> {:ok, AnonPerspective.parse(params["perspective"])}
          editor?(conn) -> {:ok, :raw}
          true -> {:ok, :published}
        end

      bad ->
        {:refuse_perspective, bad}
    end
  end

  @editor_roles ~w(write admin owner editor)

  defp editor?(conn) do
    case Keyword.get(scope_opts(conn), :caller_context) do
      %CallerContext{is_admin: true} -> true
      %CallerContext{roles: roles} when is_list(roles) -> Enum.any?(roles, &(&1 in @editor_roles))
      _ -> false
    end
  end

  defp stream_export(conn, dataset, filter, perspective) do
    opts = filter ++ [perspective: perspective] ++ scope_opts(conn)
    type = filter_label(filter)

    conn =
      conn
      |> put_resp_content_type("application/x-ndjson")
      |> send_chunked(200)

    # The delivered count has to survive a raise out of the reduce (the
    # accumulator does not), so it lives in a counter. "How far did it get?" is
    # the one fact the operator needs from a truncated backup.
    delivered = :counters.new(1, [])

    try do
      # `Content.export_stream/2` is backed by `Repo.stream` (a DB cursor), which
      # Ecto REQUIRES to run inside a transaction — so this wrapper cannot be
      # narrowed away. It stays exactly as wide as it was; the pool-hold that
      # `pds-bl-export-pool-starvation` tracks is untouched by this change and
      # that row is NOT closed by it. What changes is that the transaction now
      # ENDS on a hangup instead of being torn down by a raise.
      {:ok, {conn, outcome}} =
        Repo.transaction(
          fn ->
            Content.export_stream(dataset, opts)
            |> Enum.reduce_while({conn, :ok}, fn doc, {acc, _} ->
              line = Jason.encode!(doc) <> "\n"

              case chunk(acc, line) do
                {:ok, acc} ->
                  :counters.add(delivered, 1, 1)
                  {:cont, {acc, :ok}}

                # The client hung up (`:closed`) or the socket errored. Halting
                # closes the cursor and returns the conn Phoenix already owns; a
                # strict match here would instead raise a MatchError inside the
                # open transaction while holding its DB connection.
                {:error, reason} ->
                  {:halt, {acc, {:error, reason}}}
              end
            end)
          end,
          timeout: @stream_timeout
        )

      case outcome do
        :ok ->
          conn

        {:error, reason} ->
          Logger.warning(
            "export truncated: client socket closed mid-stream " <>
              "(dataset=#{dataset} type=#{type || "*"} " <>
              "delivered=#{count(delivered)} reason=#{inspect(reason)}). " <>
              "The 200 was already on the wire — this backup is INCOMPLETE."
          )

          conn
      end
    rescue
      error ->
        # A raise reaches here only AFTER `send_chunked/2`, so re-raising would
        # just replace a silent truncated 200 with a silent truncated 200 plus a
        # `Plug.Conn.AlreadySentError` in the error path. Report it instead: to
        # the operator in the log, and to the caller in-band via the marker.
        n = count(delivered)

        Logger.warning(
          "export failed mid-stream: " <>
            "(dataset=#{dataset} type=#{type || "*"} delivered=#{n}). " <>
            "The 200 was already on the wire — this backup is INCOMPLETE. " <>
            Exception.format(:error, error, __STACKTRACE__)
        )

        mark_incomplete(conn, n, incomplete_cause(error))
    end
  end

  # The cause the marker names. `bp export` prints it, so an operator learns
  # WHY a backup stopped without reading the server log. A dropped database
  # connection is named in full because it is the one known way an export of
  # a large dataset ends: the streaming transaction ran past @stream_timeout.
  # Anything else names the exception module only. Its message can quote row
  # content, and the marker travels into backup files.
  @doc false
  def incomplete_cause(%DBConnection.ConnectionError{}) do
    "the database connection dropped (DBConnection.ConnectionError). The export holds one " <>
      "transaction for at most #{div(@stream_timeout, 60_000)} minutes, so a dataset that " <>
      "takes longer to stream stops here; export it one type at a time (bp export --type <t>)"
  end

  def incomplete_cause(%{__struct__: module}), do: "the server raised #{inspect(module)}"
  def incomplete_cause(_other), do: "the server raised an error"

  defp count(counter), do: :counters.get(counter, 1)

  # The type filter as the log lines name it.
  defp filter_label(filter) do
    cond do
      filter[:type] -> filter[:type]
      filter[:types] -> Enum.join(filter[:types], ",")
      true -> nil
    end
  end

  # The terminating NDJSON line that distinguishes a truncated dump from a
  # complete one. No `_id`/`_type`, so a restore keyed on document identity
  # cannot ingest it as content.
  defp mark_incomplete(conn, delivered, cause) do
    marker =
      Jason.encode!(%{
        "_barkpark_export" => "incomplete",
        "_cause" => cause,
        "_delivered" => delivered,
        "_error" => "the export failed mid-stream; this backup is INCOMPLETE"
      }) <> "\n"

    case chunk(conn, marker) do
      {:ok, conn} -> conn
      # The socket is gone too — nothing left to tell the caller with. The log
      # line above already carries the outcome.
      {:error, _reason} -> conn
    end
  end
end
