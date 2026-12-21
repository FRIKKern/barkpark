defmodule BarkparkWeb.TransactionsController do
  @moduledoc """
  Sanity's transactions call,
  `GET …/v{apiVersion}/data/history/:dataset/transactions/:ids`: one NDJSON
  line per revision of the named documents, `{id, timestamp, author,
  documentIDs, mutations}`.

  No read of its own: each id's type comes from `Content.get_documents_by_ids/3`,
  its revisions (and a `fromTransaction` / `toTransaction` bound) from
  `Content.list_revisions/4`, the `/v1/data/history` read, all with the
  caller's `scope_opts/1`. Snapshots are redacted as `HistoryController.show/2`
  redacts a revision. Contract: docs/contracts/sanity-history.md.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, Envelope}
  alias BarkparkWeb.ErrorResponse

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  @max_ids 100
  @max_limit 1_000
  @page 200

  def index(conn, %{"dataset" => dataset, "ids" => raw_ids} = params) do
    opts = scope_opts(conn)

    with {:ok, ids} <- parse_ids(raw_ids),
         {:ok, limit} <- parse_limit(params["limit"]),
         {:ok, authors} <- parse_authors(params),
         {:ok, from} <- parse_time(params, "fromTime"),
         {:ok, to} <- parse_time(params, "toTime"),
         srcs = sources(ids, dataset, opts),
         {:ok, from} <- tx_bound(params, "fromTransaction", from, srcs, dataset, opts),
         {:ok, to} <- tx_bound(params, "toTransaction", to, srcs, dataset, opts) do
      w = %{
        dataset: dataset,
        opts: opts,
        from: from,
        to: to,
        authors: authors,
        ctx: CallerContext.from_conn(conn),
        content?: params["excludeContent"] != "true",
        schemas: %{}
      }

      conn = conn |> put_resp_content_type("application/x-ndjson") |> send_chunked(200)

      if params["reverse"] == "true",
        do: write_newest(conn, srcs, w, limit),
        else: write_rows(conn, oldest(srcs, w, limit), w)
    else
      {:error, field, message} ->
        ErrorResponse.emit_custom(conn, :bad_request, "malformed", message, %{field: field})
    end
  end

  # Each id's document: its published id, its type (read from the published
  # or draft document through the scoped id read) and which side it names.
  # An id the caller cannot read, or whose document is gone, has no source.
  defp sources(ids, dataset, opts) do
    pubs = ids |> Enum.map(&Content.published_id/1) |> Enum.uniq()
    both = pubs ++ Enum.map(pubs, &Content.draft_id/1)
    docs = Content.get_documents_by_ids(both, dataset, opts)

    Enum.flat_map(ids, fn id ->
      pub = Content.published_id(id)

      case docs[pub] || docs[Content.draft_id(pub)] do
        %{type: type} -> [source(pub, type, Content.draft?(id))]
        nil -> []
      end
    end)
  end

  defp source(pub, type, draft?),
    do: %{pub: pub, type: type, draft?: draft?, offset: 0, buf: [], last: nil, done?: false}

  # Refill a source's buffer with its next rows, newest first: those its side
  # wrote, inside the window. `list_revisions/4` pages by offset over
  # {inserted_at, id} desc, so a revision written meanwhile returns a row
  # twice (never skips one); a row not older than the last one read drops.
  defp fill(%{buf: [_ | _]} = src, _w), do: src
  defp fill(%{done?: true} = src, _w), do: src

  defp fill(src, w) do
    page = [limit: @page, offset: src.offset] ++ w.opts
    rows = Content.list_revisions(src.pub, src.type, w.dataset, page)
    last = if rows == [], do: src.last, else: key(List.last(rows))

    done? =
      length(rows) < @page or
        (w.from != nil and DateTime.compare(List.last(rows).inserted_at, w.from) == :lt)

    buf = Enum.filter(rows, &((src.last == nil or key(&1) < src.last) and wanted?(&1, src, w)))

    fill(%{src | offset: src.offset + length(rows), last: last, done?: done?, buf: buf}, w)
  end

  defp author(rev), do: rev.actor_id || rev.actor_user_id

  defp key(rev), do: {DateTime.to_unix(rev.inserted_at, :microsecond), rev.id}

  defp wanted?(rev, src, w) do
    side? = if src.draft?, do: rev.status != "published", else: rev.status == "published"

    side? and (w.authors == nil or MapSet.member?(w.authors, author(rev))) and
      (w.from == nil or DateTime.compare(rev.inserted_at, w.from) != :lt) and
      (w.to == nil or DateTime.compare(rev.inserted_at, w.to) != :gt)
  end

  # Oldest first: read each source back to `fromTime`, keeping the oldest `limit`.
  defp oldest(srcs, w, limit), do: Enum.reduce(srcs, [], &drain(&1, w, limit, &2))

  defp drain(src, w, limit, acc) do
    case fill(src, w) do
      %{buf: []} -> acc
      src -> drain(%{src | buf: []}, w, limit, keep_oldest(src.buf ++ acc, limit))
    end
  end

  defp keep_oldest(rows, limit), do: rows |> Enum.sort_by(&key/1) |> Enum.take(limit)

  # Newest first: merge the sources' buffers, writing each 200 as they come.
  defp write_newest(conn, _srcs, _w, 0), do: conn

  defp write_newest(conn, srcs, w, left) do
    want = min(left, @page)
    {rows, srcs} = pop_newest(srcs, w, want, [])

    case write(conn, rows, w) do
      {:ok, conn, w} when length(rows) == want -> write_newest(conn, srcs, w, left - want)
      {_, conn, _w} -> conn
    end
  end

  defp pop_newest(srcs, _w, 0, acc), do: {Enum.reverse(acc), srcs}

  defp pop_newest(srcs, w, n, acc) do
    srcs = Enum.map(srcs, &fill(&1, w))
    heads = for {%{buf: [row | _]}, i} <- Enum.with_index(srcs), do: {key(row), i}

    case heads do
      [] ->
        {Enum.reverse(acc), srcs}

      _ ->
        {_, i} = Enum.max(heads)
        %{buf: [row | rest]} = src = Enum.at(srcs, i)
        pop_newest(List.replace_at(srcs, i, %{src | buf: rest}), w, n - 1, [row | acc])
    end
  end

  defp write_rows(conn, rows, w) do
    {conn, _w} =
      Enum.reduce_while(Enum.chunk_every(rows, @page), {conn, w}, fn page, {conn, w} ->
        case write(conn, page, w) do
          {:ok, conn, w} -> {:cont, {conn, w}}
          {:error, conn, w} -> {:halt, {conn, w}}
        end
      end)

    conn
  end

  defp write(conn, [], w), do: {:ok, conn, w}

  defp write(conn, rows, w) do
    w = Enum.reduce(rows, w, &put_schema(&1.type, &2))
    lines = Enum.map(rows, &[Jason.encode_to_iodata!(line(&1, w)), ?\n])

    case chunk(conn, lines) do
      {:ok, conn} -> {:ok, conn, w}
      {:error, _closed} -> {:error, conn, w}
    end
  end

  defp put_schema(type, w) do
    schemas =
      Map.put_new_lazy(w.schemas, type, fn ->
        case Content.Schema.get_schema_for_redaction(type, w.dataset, w.opts) do
          {:ok, schema} -> schema
          _ -> nil
        end
      end)

    %{w | schemas: schemas}
  end

  defp line(rev, w) do
    id = if rev.status == "published", do: rev.doc_id, else: Content.draft_id(rev.doc_id)

    base = %{
      id: rev.rev,
      timestamp: DateTime.to_iso8601(rev.inserted_at),
      author: author(rev),
      documentIDs: [id]
    }

    if w.content?,
      do: Map.put(base, :mutations, [mutation(rev, id, w.schemas[rev.type], w.ctx)]),
      else: base
  end

  defp mutation(%{action: action}, id, _schema, _ctx) when action in ["delete", "discardDraft"],
    do: %{delete: %{id: id}}

  # A revision knows neither its document's owner (so an `owner_only` field
  # drops for a non-admin, as on `/v1/data/revision`) nor its `_createdAt`.
  defp mutation(rev, id, schema, ctx) do
    rev = Envelope.revision_source(rev, ctx)

    snapshot = %{
      doc_id: id,
      type: rev.type,
      title: rev.title,
      dataset: rev.dataset,
      dataset_id: rev.dataset_id,
      workspace_id: rev.workspace_id,
      project_id: rev.project_id,
      content: rev.content,
      rev: rev.rev,
      inserted_at: rev.inserted_at,
      updated_at: rev.inserted_at
    }

    doc =
      snapshot
      |> Envelope.render(schema, ctx)
      |> Map.drop(["_draft", "_publishedId", "_createdAt"])
      |> Map.reject(fn {k, v} -> k == "title" and is_nil(v) end)

    %{createOrReplace: doc}
  end

  defp parse_ids(raw) do
    ids = raw |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

    cond do
      ids == [] -> {:error, "ids", "name at least one document id"}
      length(ids) > @max_ids -> {:error, "ids", "at most #{@max_ids} document ids per call"}
      true -> {:ok, Enum.uniq(ids)}
    end
  end

  # Sanity's `authors=<id,id>`: only revisions whose author is one of these.
  defp parse_authors(params) when not is_map_key(params, "authors"), do: {:ok, nil}

  defp parse_authors(%{"authors" => raw}) do
    ids = if is_binary(raw), do: raw |> String.split(",") |> Enum.map(&String.trim/1), else: []
    ids = Enum.reject(ids, &(&1 == ""))

    cond do
      ids == [] -> {:error, "authors", "name at least one author id"}
      length(ids) > @max_ids -> {:error, "authors", "at most #{@max_ids} author ids per call"}
      true -> {:ok, MapSet.new(ids)}
    end
  end

  defp parse_limit(nil), do: {:ok, 100}

  defp parse_limit(raw) do
    case is_binary(raw) && Integer.parse(raw) do
      {n, ""} when n in 1..@max_limit -> {:ok, n}
      _ -> {:error, "limit", "limit must be an integer from 1 to #{@max_limit}"}
    end
  end

  defp parse_time(params, field) do
    with raw when is_binary(raw) <- params[field],
         {:ok, t, _offset} <- DateTime.from_iso8601(raw) do
      {:ok, %{t | microsecond: {elem(t.microsecond, 0), 6}}}
    else
      nil -> {:ok, nil}
      _ -> {:error, field, "#{field} must be an ISO 8601 time, e.g. 2026-01-31T12:00:00Z"}
    end
  end

  # fromTransaction / toTransaction name a revision of these documents; its
  # time is the bound (inclusive), tightening any fromTime / toTime. It is
  # looked up in the same history pages the stream reads, never by a read of
  # its own.
  defp tx_bound(params, field, bound, srcs, dataset, opts) do
    with tx when is_binary(tx) and tx != "" <- params[field],
         %DateTime{} = t <- Enum.find_value(srcs, &tx_time(tx, &1, dataset, opts, 0)) do
      {:ok, tighter(field, bound, t)}
    else
      nil when not is_map_key(params, field) -> {:ok, bound}
      _ -> {:error, field, "#{field} names no transaction of these documents"}
    end
  end

  defp tx_time(tx, src, dataset, opts, offset) do
    page = [limit: @page, offset: offset] ++ opts
    rows = Content.list_revisions(src.pub, src.type, dataset, page)

    case Enum.find(rows, &(&1.rev == tx)) do
      %{inserted_at: t} -> t
      nil when length(rows) == @page -> tx_time(tx, src, dataset, opts, offset + @page)
      nil -> nil
    end
  end

  defp tighter(_field, nil, t), do: t
  defp tighter("fromTransaction", b, t), do: Enum.max([b, t], DateTime)
  defp tighter("toTransaction", b, t), do: Enum.min([b, t], DateTime)
end
