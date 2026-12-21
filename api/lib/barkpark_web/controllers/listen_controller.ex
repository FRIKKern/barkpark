defmodule BarkparkWeb.ListenController do
  @moduledoc "Server-Sent Events endpoint for real-time document changes with Last-Event-ID resume."

  use BarkparkWeb, :controller
  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]
  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, Envelope, EventLog, ListenActor, Revision}
  alias Barkpark.Realtime.DrainSignal
  alias BarkparkWeb.{ErrorResponse, ListenFilter, PeerProbe, ReadPerspective, StreamCap}

  def listen(conn, %{"dataset" => dataset} = params) do
    # `?types=`, `?perspective=` and `filter[…]` narrow the stream server-side
    # (task-684369333a0f0deb). A value the stream cannot honour is refused
    # HERE, before any subscription or chunk, as a plain 400.
    case ListenFilter.parse(params, conn.path_params) do
      {:ok, lf} ->
        capped_stream(conn, dataset, params, lf)

      {:error, {:perspective, value}} ->
        ReadPerspective.refuse(conn, value, ListenFilter.perspectives(),
          message:
            "unsupported perspective #{inspect(value)} for listen — supported values are " <>
              "published, drafts and raw; omit ?perspective for every event"
        )

      {:error, {:filter, message, details}} ->
        ErrorResponse.emit_custom(conn, 400, "malformed", message, details)
    end
  end

  # At most `:listen_max_streams` (default 20) open streams per credential
  # from one address, and `:listen_max_streams_per_credential` (default 100)
  # in all, counted apart from live.events (`BarkparkWeb.StreamCap`,
  # task-7a9e8f31be8b7580). Over a cap: one `disconnect` frame and the
  # response ends. That is listen's final event: `@sanity/client` reports it
  # as a DisconnectError and does not reconnect, where an unknown `goaway`
  # would be dropped and the closed stream reopened every second.
  defp capped_stream(conn, dataset, params, lf) do
    caps =
      {Application.get_env(:barkpark, :listen_max_streams, 20),
       Application.get_env(:barkpark, :listen_max_streams_per_credential, 100)}

    StreamCap.run(
      conn,
      :listen,
      caps,
      fn reason ->
        conn
        |> put_resp_content_type("text/event-stream")
        |> send_resp(200, "event: disconnect\ndata: #{Jason.encode!(%{reason: reason})}\n\n")
      end,
      fn -> stream(conn, dataset, params, lf) end
    )
  end

  defp stream(conn, dataset, params, lf) do
    # Subscriber backpressure — HARD backstop (see the backpressure note above
    # listen_loop/5). Bound THIS connection process: message_queue_data is
    # on_heap, so the queued {:document_changed, …} messages count toward the
    # heap. If a FULLY stalled reader (chunk/2 never returns, so no Elixir code
    # runs to self-check) grows the mailbox past the ceiling, the BEAM kills
    # this ONE process instead of OOM-ing the node. A slow client losing its
    # stream is correct; a node dying is not.
    Process.flag(:max_heap_size, %{
      size: sse_max_heap_words(),
      kill: true,
      error_logger: true
    })

    since =
      case get_req_header(conn, "last-event-id") do
        [v | _] -> parse_int(v)
        _ -> parse_int(params["lastEventId"])
      end

    # The subscriber's principal + read scope, captured ONCE at connect. Every
    # emitted event re-renders the current document through `Envelope.render/3`
    # under this caller, so a `private` / `owner_only` field is dropped before it
    # reaches a non-authorized subscriber — the SSE leg of the field-visibility
    # invariant. An admin caller ⇒ render/3 is a no-op ⇒ byte-identical stream.
    scope = scope_opts(conn)
    caller_context = Keyword.get(scope, :caller_context)

    # A stream opened on a project URL carries only that project (owner ruling
    # #50, task-d60479a7749b0ca5): `pass_meta?/2` drops a sibling project's live
    # event and the replay query below never reads one. A flat URL stays
    # workspace-wide, as the ruling chose.
    lf = ListenFilter.narrow_to_project(lf, project_path_project_id(conn, scope))

    # task-78dc25a4f117fa07: a doc-scoped Barkpark.PreviewToken (owner ruling
    # #17) threads `:only_doc_ids` into `scope` the same way it already does
    # for every other read (`ScopeHelpers.scope_opts/1`'s `maybe_only_doc_ids/2`)
    # — this is the ONE line that makes a /v1/preview/listen connection fence
    # to the token's own documents instead of the whole dataset topic. A
    # bearer-token caller's scope never carries this key, so this is a no-op
    # for every pre-existing /v1/data/listen connection.
    lf = ListenFilter.narrow_to_only_doc_ids(lf, Keyword.get(scope, :only_doc_ids))

    # Tenancy scope for BOTH stream legs, read from the SAME `scope_opts/1` the
    # field-visibility scope above comes from — not from a private re-read of
    # `conn.assigns[:current_workspace]`.
    #
    # THE HOLE THIS CLOSES. `scope_opts(%Conn{})` emits the empty-scope sentinel
    # `:shared_only` (`ScopeHelpers`, task-3e2a70930c6df723) when a REQUEST
    # resolved no workspace — it means "the shared layer" (`workspace_id IS
    # NULL`), never "every tenant". The old private `scope_workspace_id/1`
    # hand-rolled a `case conn.assigns[:current_workspace]` and flattened that
    # sentinel back to `nil`, so the atom the whole codebase added to separate
    # "no tenant resolved" from "an internal caller wants everything" NEVER
    # REACHED this door — a fourth sentinel-defeat shape: not a permissive
    # catch-all that mishandles the atom, but a door the atom cannot reach.
    # Both legs then went instance-wide: `replay_since/4`'s nil arm streamed
    # every tenant's `mutation_events`, and `forward_event?/2`'s nil arm
    # forwarded every tenant's live broadcast.
    #
    # `nil` is preserved verbatim for the internal/non-request callers of
    # `EventLog.replay_since/4` and `forward_event?/2` (documented global read);
    # only a REQUEST can produce `:shared_only`, and it now fails CLOSED to the
    # shared layer. See the `:shared_only` arms on `forward_event?/2` below and
    # on `EventLog.replay_since/4`.
    workspace_id = stream_workspace_id(scope)

    # Subscribe to the workspace-scoped topic when we have a resolved
    # workspace, so this stream no longer receives (and discards via
    # forward_event?/2) every co-dataset tenant's events — the bare
    # `documents:#{dataset}` topic fans out to ALL tenants (barkpark-fe2k).
    # content.ex's tap_broadcast/5 fires BOTH the bare topic AND
    # `documents:ws:#{ws}:#{dataset}` for scoped writes, so self-delivery is
    # intact; the nil/Default (flat back-compat) path keeps the bare topic.
    forwarder =
      start_event_forwarder(
        list_topic(dataset, workspace_id),
        self(),
        sse_mailbox_limit()
      )

    # `?query=` (task-72331698ada8a2f6): which documents match the query now,
    # read once after subscribing, so an event can say whether its document
    # matched before (`ListenFilter.query_step/3`).
    lf = seed_query(lf, dataset, scope)

    conn =
      conn
      |> put_resp_content_type("text/event-stream")
      |> put_resp_header("cache-control", "no-cache")
      |> put_resp_header("connection", "keep-alive")
      |> send_chunked(200)

    case EventLog.replay_cutoff(2_000) do
      :busy ->
        send(forwarder, :stop)
        shed(conn, "replay_pending")

      through ->
        opts = Keyword.put(replay_opts(lf), :through, through)
        replay(conn, dataset, workspace_id, caller_context, scope, lf, forwarder, since, opts)
    end
  end

  defp replay(conn, dataset, workspace_id, caller_context, scope, lf, forwarder, since, opts) do
    # Guard the welcome frame the same way every other chunk/2 site here does.
    # `Plug.Conn.chunk/2`'s own spec is `{:ok, t} | {:error, term} | no_return`,
    # so a client that disconnects between send_chunked(200) above and this
    # first frame turned a hard `{:ok, conn} = chunk(...)` bind into a MatchError
    # — a 500-class error log on a route built for long-lived flaky connections.
    # Census on the fence (`grep -rnE '(^|[^_[:alnum:]])chunk\(' \
    # api/lib/barkpark_web/controllers api/lib/barkpark_web/plugs | grep -v write_chunk`):
    # 11 chunk/2 call sites, 10 already case-guarded — including four in THIS
    # file (L80, L201, L216, L301) using this exact idiom. This line was the
    # only unguarded one, so the convention is the guard, not the bind.
    # NO CONN TEST CAN RED THIS LINE: Plug.Adapters.Test.Conn.chunk/2 returns
    # {:ok, ...} from every clause, so ConnTest cannot produce the {:error, _}
    # branch. No mutation proof is shipped with this change and none exists;
    # the census above is the evidence. The change is a strict widening — the
    # {:ok, _} path is behaviourally identical.
    head = head_event_id(dataset, workspace_id, opts)

    conn =
      case chunk(conn, welcome_frame(head, EventLog.log_id())) do
        {:ok, c} -> c
        _ -> conn
      end

    # `scanned` is the newest event id the replay READ, whether or not this
    # reader may see it (#27410): the `replay-finished` frame below carries it.
    {replay, conn, scanned} =
      if since do
        Enum.reduce_while(
          replay_since(dataset, since, workspace_id, opts),
          {:ok, conn, since},
          fn ev, {:ok, c, _scanned} ->
            # The replay path reads the STORED mutation_events.document — a frozen,
            # unredacted snapshot. Re-render from the CURRENT document so a privacy
            # change since write is honoured; fall back to redacting the snapshot
            # only when the document is gone (a delete event). A `:drop` means this
            # caller is denied the row — by the owner-row ACL, or by her grant
            # ladder (task-c9c962c3451fd831) — so skip the chunk entirely and
            # never replay another user's or another grant's row.
            with true <- ListenFilter.pass_meta?(lf, ev),
                 result when result != :drop <-
                   redacted_result(ev, dataset, caller_context, scope),
                 true <- ListenFilter.pass_result?(lf, result),
                 {:match, true} <- {:match, ListenFilter.query_match?(lf.query, result)} do
              # A replayed event under `?query=` is one whose document matches now.
              ev =
                ev
                |> Map.put(:document, result)
                |> Map.put(:transition, if(lf.query, do: "update"))
                |> Map.put(:include_result, lf.include_result)
                |> Map.put(:include_mutations, lf.include_mutations)
                |> Map.put(:actor, unless(preview_listener?(c), do: ListenActor.for_event(ev)))
                |> put_previous(lf, dataset, caller_context, scope)
                |> put_effects(lf, dataset, caller_context, scope)

              case chunk(c, format_event(ev, dataset)) do
                {:ok, c2} -> {:cont, {:ok, c2, ev.id}}
                _ -> {:cont, {:ok, c, ev.id}}
              end
            else
              {:match, {:limit, message}} ->
                {:halt, {:limit, channel_error(c, message), ev.id}}

              _ ->
                {:cont, {:ok, c, ev.id}}
            end
          end
        )
      else
        # No Last-Event-ID: nothing to replay, and the stream starts at the
        # head the welcome frame named.
        {:ok, conn, head}
      end

    # A replayed event past the filter's geo budget already ended the stream.
    if replay == :limit do
      send(forwarder, :stop)
      conn
    else
      conn =
        case chunk(conn, replay_finished_frame(scanned)) do
          {:ok, c} -> c
          _ -> conn
        end

      live(conn, dataset, workspace_id, caller_context, scope, lf, forwarder)
    end
  end

  defp live(conn, dataset, workspace_id, caller_context, scope, lf, forwarder) do
    conn = arm_reauth(conn, workspace_id)

    try do
      schedule_keepalive()
      schedule_probe()
      # task-2bcada0faa01ebb2 — so a blue/green flip can end THIS stream at
      # once instead of leaving it alive-but-deaf on the retiring slot. See
      # `Barkpark.Realtime.DrainSignal`.
      DrainSignal.subscribe()
      listen_loop(conn, dataset, workspace_id, caller_context, scope, lf)
    after
      send(forwarder, :stop)
    end
  end

  # The tenancy filter BOTH stream legs run on, read out of the keyword list
  # `ScopeHelpers.scope_opts/1` already built for field-visibility.
  #
  # A one-line function on purpose: it is the seam the isolation contract
  # asserts on, because `listen/2` itself blocks in `send_chunked` +
  # `listen_loop/5` and is not reachable from a test. Same `# comment` +
  # `@doc false` convention as `format_event/2`, `forward_event?/2` and
  # `redacted_result/4` in this module.
  #
  # Returns whatever `scope_opts/1` put there and FLATTENS NOTHING — that is
  # the whole point. A REQUEST that resolved no workspace yields the empty-scope
  # sentinel `:shared_only` (shared layer only); the deleted private
  # `scope_workspace_id/1` re-read `conn.assigns[:current_workspace]` and
  # collapsed that case to `nil`, which both legs read as "every tenant".
  @doc false
  def stream_workspace_id(scope) when is_list(scope), do: Keyword.get(scope, :workspace_id)

  @doc """
  Transport-thin delegate to `Barkpark.Content.EventLog.replay_since/4` — the
  domain owns the keyset-paginated Last-Event-ID replay query; the controller
  only streams it. Kept as a public seam so the tenant-scope contract tests can
  assert the replay filter directly (same convention as `format_event/2`).
  """
  defdelegate replay_since(dataset, since, workspace_id \\ nil, opts \\ []), to: EventLog

  @doc """
  Transport-thin delegate to `Barkpark.Content.EventLog.head_event_id/3` —
  same seam convention as `replay_since/4` above.
  """
  defdelegate head_event_id(dataset, workspace_id \\ nil, opts \\ []), to: EventLog

  # The project half of the replay query (owner ruling #50).
  defp replay_opts(%ListenFilter{project_id: project_id}) when is_binary(project_id),
    do: [project_id: project_id]

  defp replay_opts(_lf), do: []

  # task-399143cf7ac6b952. `since` isn't known yet at welcome-frame time (and
  # wouldn't help: this id must be the HEAD of the backlog FOR THIS SCOPE, not
  # whatever Last-Event-ID an already-reconnecting client happened to send).
  # Scoped with the SAME workspace_id + replay_opts(lf) the later `since`
  # replay call uses, so a reconnect with this id replays EXACTLY what was
  # written after it — never more (no scope mismatch), never less (no
  # fabricated id when nothing exists to anchor to: head_event_id/3 returns
  # nil for an empty backlog, and the welcome frame is emitted exactly as
  # before in that case — a frame no SSE client would read an id: line from
  # either way).
  #
  # `eventLogId` (#27410) names the log these ids belong to
  # (`EventLog.log_id/0`): the same on every reconnect to this database,
  # another value for another log. A client whose stored id differs starts
  # over instead of resuming. An unknown key, so a client that does not read it
  # behaves as before.
  @doc false
  def welcome_frame(head, log_id) do
    # `type` first, as the frame always began.
    data = ~s({"type":"welcome","eventLogId":#{Jason.encode!(log_id)}})

    case head do
      nil -> "event: welcome\ndata: #{data}\n\n"
      id -> "id: #{id}\nevent: welcome\ndata: #{data}\n\n"
    end
  end

  # #27410: sent once, after the replay and before the first live event, also
  # when the replay sent nothing this reader may see. `lastEventId` is the
  # newest event id the replay read (the Last-Event-ID when it read none, the
  # welcome head when there was no Last-Event-ID; null on an empty log): resume
  # from it and the next replay reads only later events. No `id:` line, so a
  # client's own Last-Event-ID is left as it was.
  @doc false
  def replay_finished_frame(last_event_id) do
    data = ~s({"type":"replay-finished","lastEventId":#{Jason.encode!(last_event_id)}})
    "event: replay-finished\ndata: #{data}\n\n"
  end

  # The project this stream is narrowed to: the scope's resolved project, but
  # only when the URL itself named one (`/w/:ws/p/:proj/...`).
  @doc false
  def project_path_project_id(%Plug.Conn{path_info: ["w", _ws, "p", _proj | _]}, scope),
    do: Keyword.get(scope, :project_id)

  def project_path_project_id(_conn, _scope), do: nil

  # The ids of the documents matching `?query=` now, as this subscriber reads
  # them (raw perspective: drafts are their own ids, as in the events). Past
  # 10,000, or on any error, the set is `:unknown`: every event then reads as
  # "did not match before", so a match is an `appear` and a change that makes
  # a document stop matching is not sent (less than Sanity, never more).
  @seed_cap 10_000
  defp seed_query(%ListenFilter{query: nil} = lf, _dataset, _scope), do: lf

  defp seed_query(%ListenFilter{query: q} = lf, dataset, scope) do
    matched =
      case Barkpark.Groq.query("(#{q.text})[0...#{@seed_cap + 1}]._id", q.params,
             dataset: dataset,
             project_id: Map.get(q, :project_id),
             perspective: :raw,
             scope_opts: scope
           ) do
        {:ok, %{result_json: json}} ->
          case Jason.decode(IO.iodata_to_binary(json)) do
            {:ok, ids} when is_list(ids) and length(ids) <= @seed_cap ->
              ids |> Enum.filter(&is_binary/1) |> MapSet.new()

            _ ->
              :unknown
          end

        _ ->
          :unknown
      end

    %{lf | matched: matched}
  end

  @doc false
  def format_event(ev, dataset) do
    pub_id = Content.published_id(ev.doc_id)
    {ws_slug, project_slug} = scope_slugs(Map.get(ev, :workspace_id), Map.get(ev, :project_id))
    scoped = "bp:ws:#{ws_slug}:p:#{project_slug}:ds:#{dataset}"

    # The webhook's tag set (Webhooks.Dispatcher.build_payload/6): scoped doc:
    # and type: tags, then the legacy flat pair. A consumer that tags scoped
    # reads (the Next SDK with workspace + project set) can revalidate from
    # either channel. task-0951e10cb60b409c.
    sync_tags = [
      "#{scoped}:doc:#{pub_id}",
      "#{scoped}:type:#{ev.type}",
      "bp:ds:#{dataset}:doc:#{pub_id}",
      "bp:ds:#{dataset}:type:#{ev.type}"
    ]

    data =
      %{
        eventId: ev.id,
        mutation: listen_mutation(ev.mutation, ev.previous_rev),
        type: ev.type,
        documentId: ev.doc_id,
        rev: ev.rev,
        previousRev: ev.previous_rev,
        result: ev.document,
        syncTags: sync_tags,
        # Sanity's per-event keys, beside Barkpark's own `rev`.
        resultRev: ev.rev,
        timestamp: event_timestamp(ev),
        visibility: "query"
      }
      # `?query=` adds Sanity's `transition`; `includeResult=false` leaves
      # `result` out (task-72331698ada8a2f6). Without them the frame is as before.
      |> then(fn d ->
        if t = Map.get(ev, :transition), do: Map.put(d, :transition, t), else: d
      end)
      # Sanity's `mutations`, the write behind the event, derived as the history
      # API does: built from `result` before `includeResult=false` drops it;
      # `includeMutations=false` leaves it out.
      |> then(fn d ->
        if Map.get(ev, :include_mutations, true),
          do: Map.put(d, :mutations, [listen_write(ev.mutation, ev.doc_id, ev.document)]),
          else: d
      end)
      |> then(fn d ->
        if Map.get(ev, :include_result, true), do: d, else: Map.delete(d, :result)
      end)
      # `includePreviousRevision=true` adds `previous` (see `put_previous/5`).
      |> then(fn d ->
        if Map.has_key?(ev, :previous), do: Map.put(d, :previous, ev.previous), else: d
      end)
      # `effectFormat=mendoza` adds `effects` (see `put_effects/5`).
      |> then(fn d ->
        if Map.has_key?(ev, :effects), do: Map.put(d, :effects, ev.effects), else: d
      end)
      # `actor`: who made the write (#36047, `ListenActor`); no key without one.
      |> then(fn d ->
        if a = ListenActor.frame(Map.get(ev, :actor)), do: Map.put(d, :actor, a), else: d
      end)
      |> Jason.encode!()

    "id: #{ev.id}\nevent: mutation\ndata: #{data}\n\n"
  end

  defp listen_write(mutation, doc_id, _doc)
       when mutation in ["delete", "unpublish", "discardDraft"],
       do: %{delete: %{id: doc_id}}

  defp listen_write(_mutation, _doc_id, doc), do: %{createOrReplace: doc}

  defp listen_mutation("create", previous_rev) when is_binary(previous_rev), do: "update"
  defp listen_mutation(mutation, _previous_rev), do: mutation

  # The event's time: the stored row's `inserted_at` on replay, the same value
  # the broadcast carries as `timestamp` on the live leg, so both give one frame.
  defp event_timestamp(ev) do
    case Map.get(ev, :timestamp) || Map.get(ev, :inserted_at) do
      %DateTime{} = t -> DateTime.to_iso8601(t)
      %NaiveDateTime{} = t -> NaiveDateTime.to_iso8601(t) <> "Z"
      _ -> DateTime.to_iso8601(DateTime.utc_now())
    end
  end

  # ── `includePreviousRevision` ──────────────────────────────────────────────
  #
  # Sanity's `previous`: the document as it was at `previousRev`, or null for a
  # create. Called only for an event that passed every filter, just before it is
  # sent, so a dropped event reads nothing. One indexed read by rev
  # (`Revisions.get_revision_by_rev/3`, scoped by this stream's `scope` exactly
  # as the history API is), rendered and redacted for this caller as `result`
  # is. A revision row has no `owner_id`, so an `owner_only` field is left out
  # of `previous` for a non-admin (fail closed). Over `previous_max_bytes`
  # (1 MB) encoded, `previous` is null.
  defp put_previous(ev, %ListenFilter{include_previous: true}, dataset, ctx, scope),
    do: Map.put(ev, :previous, previous_result(ev, dataset, ctx, scope))

  defp put_previous(ev, _lf, _dataset, _ctx, _scope), do: ev

  @doc false
  def previous_result(%{previous_rev: prev} = ev, dataset, ctx, scope)
      when is_binary(prev) and prev != "" do
    with {:ok, %Revision{} = r} <- Content.get_revision_by_rev(prev, dataset, scope),
         true <- r.doc_id == Content.published_id(ev.doc_id) do
      %{
        doc_id: ev.doc_id,
        type: ev.type,
        title: r.title,
        content: r.content,
        rev: r.rev,
        inserted_at: r.inserted_at,
        updated_at: r.inserted_at,
        # The scope lets bound values resolve their targets for this reader.
        dataset: r.dataset || dataset,
        workspace_id: r.workspace_id || Keyword.get(scope, :workspace_id),
        project_id: r.project_id || Keyword.get(scope, :project_id),
        dataset_id: r.dataset_id || Keyword.get(scope, :dataset_id)
      }
      |> Envelope.render(fetch_schema(ev.type, dataset, scope), ctx)
      |> within_previous_cap()
    else
      _ -> nil
    end
  end

  def previous_result(_ev, _dataset, _ctx, _scope), do: nil

  # ── `effectFormat=mendoza` ──────────────────────────────────────────────────
  #
  # Sanity's `effects`: two Mendoza patches, `apply` (previous → result) and
  # `revert` (result → previous). Each is one whole-value op, `[0, value]`
  # (opcode 0 is `Value`: the patch's output is `value`, whatever the input).
  # `revert` reads the same redacted `previous` as `put_previous/5` (reused
  # when that already ran); a create reverts to null. A previous revision that
  # cannot be read, or is over the 1 MB cap, gives `effects: null`: a patch
  # that reverts to null there would lose the document.
  defp put_effects(ev, %ListenFilter{effect_format: "mendoza"}, dataset, ctx, scope) do
    previous =
      if Map.has_key?(ev, :previous),
        do: ev.previous,
        else: previous_result(ev, dataset, ctx, scope)

    Map.put(ev, :effects, mendoza_effects(ev, previous))
  end

  defp put_effects(ev, _lf, _dataset, _ctx, _scope), do: ev

  defp mendoza_effects(%{previous_rev: prev}, nil) when is_binary(prev) and prev != "", do: nil

  defp mendoza_effects(ev, previous),
    do: %{apply: [0, applied_result(ev)], revert: [0, previous]}

  # After a delete the subscriber holds no document, as `listen_write/3` says.
  defp applied_result(%{mutation: m}) when m in ["delete", "unpublish", "discardDraft"],
    do: nil

  defp applied_result(ev), do: ev.document

  defp within_previous_cap(rendered) do
    size = rendered |> Jason.encode_to_iodata!() |> IO.iodata_length()
    if size > env(:previous_max_bytes, 1_000_000), do: nil, else: rendered
  end

  # Build the SSE event map for a LIVE broadcast `msg` (the same shape
  # `format_event/2` serializes for the replay path). `previous_rev` is carried
  # straight from the broadcast (`broadcast.ex` stamps it) so the live stream
  # populates `previousRev` identically to the Last-Event-ID replay — a client
  # building a rev/CAS chain off the stream sees the same field on both legs.
  #
  # Public (`@doc false`) so the previous_rev pass-through can be asserted
  # against the replay serialization — the live `receive` loop is otherwise
  # un-assertable, same testing seam as `format_event/2` and `replay_since/3`.
  @doc false
  def live_event(msg, result) do
    %{
      id: msg.event_id,
      mutation: msg.mutation,
      type: msg.type,
      doc_id: msg.doc_id,
      rev: msg.rev,
      previous_rev: Map.get(msg, :previous_rev),
      workspace_id: Map.get(msg, :workspace_id),
      project_id: Map.get(msg, :project_id),
      timestamp: Map.get(msg, :timestamp),
      actor: Map.get(msg, :actor),
      document: result
    }
  end

  # `Tenancy.resolve_scope_slugs/2`, memoised for the life of this stream's
  # process: a stream sees few workspace/project pairs, and two lookups per
  # event per listener would add up. nil ids resolve to "default", as on the
  # webhook path.
  defp scope_slugs(workspace_id, project_id) do
    key = {__MODULE__, :scope_slugs, workspace_id, project_id}

    case Process.get(key) do
      nil ->
        slugs = Barkpark.Tenancy.resolve_scope_slugs(workspace_id, project_id)
        Process.put(key, slugs)
        slugs

      slugs ->
        slugs
    end
  end

  # --- Subscriber backpressure (Barkpark scar: unbounded BEAM mailbox) ---
  #
  # chunk/2 BLOCKS the connection process on Bandit while a stalled/slow TCP
  # reader drains. Subscribing that same process directly lets Phoenix.PubSub
  # fill its mailbox while no Elixir code can run. The event forwarder below is
  # the nonblocking subscriber: it caps deliveries to the connection mailbox,
  # then sends ONE overload signal and drops the remaining burst until the
  # connection returns and stops it. The listener therefore owns at most the
  # configured event window plus that signal even while chunk/2 is fully stuck.
  # Two complementary bounds remain:
  #
  #   1. The forwarder caps the blocked connection's mailbox at limit + 1.
  #   2. This message_queue_len check emits a final `event: overloaded` and
  #      closes as soon as chunk/2 returns. max_heap_size remains a last-resort
  #      process-local guard for unrelated heap growth.
  defp listen_loop(conn, dataset, workspace_id, caller_context, scope, lf) do
    case backpressure_step(conn, sse_mailbox_limit()) do
      {:shed, conn} ->
        # Backlog over the limit: shed cleanly rather than grow the heap.
        conn

      {:cont, conn} ->
        listen_recv(conn, dataset, workspace_id, caller_context, scope, lf)
    end
  end

  defp listen_recv(conn, dataset, workspace_id, caller_context, scope, lf) do
    receive do
      :sse_overloaded ->
        shed(conn)

      {:document_changed, %{event_id: _eid} = msg} ->
        # Re-authorize BEFORE emitting this event (r4a): see `reauth_step/1`.
        case reauth_step(conn) do
          {:revoked, conn} -> conn
          {:ok, conn} -> forward_live(conn, msg, dataset, workspace_id, caller_context, scope, lf)
        end

      # Ignore legacy messages without event_id (defensive)
      {:document_changed, _} ->
        listen_loop(conn, dataset, workspace_id, caller_context, scope, lf)

      # task-a0fcffbe8799abe5 — scheduled with `Process.send_after/3`, NOT a `receive
      # ... after` timeout: an `after` clause's clock restarts on EVERY
      # message this `receive` handles, so a busy dataset whose other
      # activity kept landing here (even a `:document_changed` for a type/
      # perspective this subscriber's filter drops, or the legacy
      # no-event-id shape above) could starve the keepalive indefinitely —
      # the exact bug found and fixed in `PresenceController`'s loop
      # (task-936472b77285df5b). A timer fired by `self()` keeps its own
      # schedule no matter what else lands in this mailbox.
      :keepalive ->
        with {:ok, conn} <- reauth_step(conn),
             {:ok, c} <- chunk(conn, ": keepalive\n\n") do
          schedule_keepalive()
          listen_loop(c, dataset, workspace_id, caller_context, scope, lf)
        else
          {:revoked, conn} -> conn
          _ -> conn
        end

      # The client left: end now, freeing the process and the subscription,
      # instead of holding them until the keepalive write fails
      # (task-091e648503fd0896). Same probe as the Live Content API.
      :probe ->
        case PeerProbe.status(conn) do
          :open ->
            schedule_probe()
            listen_loop(conn, dataset, workspace_id, caller_context, scope, lf)

          :closed ->
            conn

          # A request pipelined behind this endless response: the probe read
          # it, so the connection must not be reused. End and close it.
          :pipelined ->
            PeerProbe.close(conn)
            conn
        end

      # task-2bcada0faa01ebb2 — the slot this stream is on is retiring
      # (DeployController.retire_sse/2, called by instance-deploy.sh right
      # after the Caddy flip). End it NOW with a distinguishable final frame
      # instead of sitting alive-but-deaf until systemd's drain/SIGKILL: the
      # client sees the stream close, reconnects through Caddy to the slot
      # that's actually live, and replays via Last-Event-ID — nothing lost,
      # just no 20-30s blackout. Does NOT recurse: returning conn here ends
      # listen_recv/6 (and the controller action), which closes the chunked
      # response.
      :retire ->
        case chunk(conn, DrainSignal.retire_frame()) do
          {:ok, c} -> c
          _ -> conn
        end
    end
  end

  defp schedule_keepalive, do: Process.send_after(self(), :keepalive, keepalive_ms())

  defp keepalive_ms, do: Application.get_env(:barkpark, :listen_keepalive_ms, 30_000)

  defp schedule_probe,
    do:
      Process.send_after(self(), :probe, Application.get_env(:barkpark, :listen_probe_ms, 1_000))

  defp forward_live(conn, msg, dataset, workspace_id, caller_context, scope, lf) do
    if forward_event?(msg, workspace_id) and ListenFilter.pass_meta?(lf, msg) do
      # Re-render the live document under THIS subscriber instead of
      # forwarding the broadcast's pre-rendered (unredacted) envelope, so a
      # `private` / `owner_only` field never reaches a non-authorized caller.
      # A `:drop` means this caller is denied the live row — the owner-row
      # ACL (an owner_scoped doc owned by another user) or her grant ladder
      # (task-c9c962c3451fd831) — so skip emitting: the frozen snapshot of
      # that row never reaches a subscriber who cannot read it.
      #
      # `live_result/4` short-circuits the per-event `Content.get_document`
      # round-trip for an ADMIN caller (both redaction gates are proven
      # no-ops for admins — see its doc), forwarding the broadcast's
      # already-in-hand `:internal` render; every redacting caller still
      # re-derives visibility through `redacted_result/4` below.
      case live_result(msg, dataset, caller_context, scope) do
        :drop ->
          listen_loop(conn, dataset, workspace_id, caller_context, scope, lf)

        result ->
          with true <- ListenFilter.pass_result?(lf, result),
               {:send, transition, lf} <- ListenFilter.query_step(lf, msg.doc_id, result) do
            ev =
              msg
              |> live_event(result)
              |> then(&if(preview_listener?(conn), do: Map.delete(&1, :actor), else: &1))
              |> Map.put(:transition, transition)
              |> Map.put(:include_result, lf.include_result)
              |> Map.put(:include_mutations, lf.include_mutations)
              |> put_previous(lf, dataset, caller_context, scope)
              |> put_effects(lf, dataset, caller_context, scope)

            case chunk(conn, format_event(ev, dataset)) do
              {:ok, c} -> listen_loop(c, dataset, workspace_id, caller_context, scope, lf)
              _ -> conn
            end
          else
            {:drop, lf} -> listen_loop(conn, dataset, workspace_id, caller_context, scope, lf)
            {:limit, message, _lf} -> channel_error(conn, message)
            _ -> listen_loop(conn, dataset, workspace_id, caller_context, scope, lf)
          end
      end
    else
      # Event belongs to a different workspace, or its type/perspective is
      # outside this subscriber's `?types=` / `?perspective=` — drop it.
      listen_loop(conn, dataset, workspace_id, caller_context, scope, lf)
    end
  end

  # ── Mid-stream re-authorization (r4a realtime authz sweep) ───────────────
  #
  # The stream used to authorize ONCE, at connect, and then emit for as long as
  # the client stayed connected (the 30s keepalive keeps it open forever): a
  # revoked or expired token, or a member removed from the workspace, kept
  # receiving fully re-rendered documents. `Auth.revoke_token/1`'s teardown
  # broadcast reaches only WebSocket transports, never an SSE process.
  #
  # Before emitting each live event, and on each keepalive, it re-asks, at most
  # once per `:listen_reauth_interval_ms` (default 2s): is the bearer still live (`Auth.token_live?/1` —
  # verify_token's own predicate), and, when it was admitted as a MEMBER of the
  # stream's workspace, is it still one? A failure writes one `unauthorized`
  # frame and ends the stream. A grant-admitted caller is held to token
  # liveness; its grant narrowing is the read path's job.
  #
  # A member's login-session bearer (task-cc6ad07a8aa36338) is held to the same
  # two questions: does the bearer still verify as that user's session (logout,
  # expiry and the org session policy, through `Accounts.verify_user_session/1`,
  # #22764's resolver), and is the user still a member?
  defp arm_reauth(conn, workspace_id) do
    case conn.assigns[:api_token] || member_session_bearer(conn) do
      {:session, raw, user_id} ->
        put_private(conn, :listen_reauth, %{
          session: raw,
          user_id: user_id,
          workspace_id: workspace_id,
          checked_at: System.monotonic_time(:millisecond)
        })

      %Barkpark.Auth.ApiToken{} = token ->
        member? =
          is_binary(workspace_id) and
            Barkpark.Tenancy.Auth.authorize(token, workspace_id, :read) == :ok

        put_private(conn, :listen_reauth, %{
          token: token,
          workspace_id: workspace_id,
          member?: member?,
          checked_at: System.monotonic_time(:millisecond)
        })

      _ ->
        conn
    end
  end

  defp reauth_step(%Plug.Conn{private: %{listen_reauth: state}} = conn) do
    now = System.monotonic_time(:millisecond)

    cond do
      now - state.checked_at < reauth_interval_ms() ->
        {:ok, conn}

      still_authorized?(state) ->
        {:ok, put_private(conn, :listen_reauth, %{state | checked_at: now})}

      true ->
        case chunk(conn, "event: unauthorized\ndata: {}\n\n") do
          {:ok, c} -> {:revoked, c}
          _ -> {:revoked, conn}
        end
    end
  end

  defp reauth_step(conn), do: {:ok, conn}

  defp still_authorized?(%{session: raw, user_id: user_id, workspace_id: ws_id}) do
    case Barkpark.Accounts.verify_user_session(raw) do
      {%Barkpark.Accounts.User{id: ^user_id} = user, _session} ->
        is_binary(ws_id) and Barkpark.Tenancy.Auth.authorize(user, ws_id, :read) == :ok

      _ ->
        false
    end
  end

  defp still_authorized?(%{token: token, workspace_id: ws_id, member?: member?}) do
    Barkpark.Auth.token_live?(token) and
      (not member? or Barkpark.Tenancy.Auth.authorize(token, ws_id, :read) == :ok)
  end

  # Only the caller `RequireTokenOrMemberSession` admits by session: a member,
  # with the session as the bearer.
  defp member_session_bearer(%Plug.Conn{assigns: assigns} = conn) do
    with true <- assigns[:member_user] == true and assigns[:current_user_via] == :bearer,
         %Barkpark.Accounts.User{id: user_id} <- assigns[:current_user],
         ["Bearer " <> raw] <- get_req_header(conn, "authorization") do
      {:session, String.trim(raw), user_id}
    else
      _ -> nil
    end
  end

  defp reauth_interval_ms,
    do: Application.get_env(:barkpark, :listen_reauth_interval_ms, 2_000)

  defp start_event_forwarder(topic, listener, limit) do
    caller = self()

    pid =
      spawn_link(fn ->
        Phoenix.PubSub.subscribe(Barkpark.PubSub, topic)
        send(caller, {:sse_forwarder_ready, self()})
        event_forwarder(listener, limit)
      end)

    receive do
      {:sse_forwarder_ready, ^pid} -> pid
    end
  end

  defp event_forwarder(listener, limit) do
    receive do
      :stop ->
        :ok

      {:document_changed, _msg} = event ->
        case Process.info(listener, :message_queue_len) do
          {:message_queue_len, n} when n >= limit ->
            send(listener, :sse_overloaded)
            overloaded_forwarder()

          {:message_queue_len, _n} ->
            send(listener, event)
            event_forwarder(listener, limit)

          nil ->
            :ok
        end
    end
  end

  defp overloaded_forwarder do
    receive do
      :stop -> :ok
      {:document_changed, _msg} -> overloaded_forwarder()
    end
  end

  # One backpressure guard step: if the connection-process backlog is over the
  # limit, shed the slow consumer (emit a final `event: overloaded`, then
  # {:shed, conn} so the loop returns and the connection closes); otherwise
  # {:cont, conn} to keep streaming.
  #
  # Public (`@doc false`) so the policy is assertable against a real flooded
  # process mailbox without a live Bandit socket — the receive loop is otherwise
  # un-assertable, same testing-seam convention as `format_event/2`,
  # `forward_event?/2` and `redacted_result/4`.
  @doc false
  def backpressure_step(conn, limit) do
    if should_shed?(mailbox_len(), limit) do
      {:shed, shed(conn)}
    else
      {:cont, conn}
    end
  end

  # Pure backpressure decision — extracted so the threshold policy is unit
  # testable in isolation (no socket, no DB). `queue_len` is the current
  # message_queue_len; shed strictly ABOVE the limit so a burst that lands
  # exactly at the limit still streams.
  @doc false
  def should_shed?(queue_len, limit)
      when is_integer(queue_len) and is_integer(limit),
      do: queue_len > limit

  # task-04f37760a2598bbf: the listen filter passed a limit on an event (its
  # geo budget). As on Sanity, `channelError` ends the stream and
  # `@sanity/client` reports it as a ChannelError without reconnecting, so the
  # filter never answers a silent false.
  defp channel_error(conn, message) do
    case chunk(conn, "event: channelError\ndata: #{Jason.encode!(%{message: message})}\n\n") do
      {:ok, c} -> c
      _ -> conn
    end
  end

  # The final frame emitted before a slow consumer is shed. A distinct event so
  # the client can tell backpressure-close from a network drop and immediately
  # reconnect with Last-Event-ID to re-sync the missed events.
  @doc false
  def overloaded_frame, do: overloaded_frame("slow_consumer")

  defp overloaded_frame(reason),
    do: "event: overloaded\ndata: {\"type\":\"overloaded\",\"reason\":\"#{reason}\"}\n\n"

  defp shed(conn, reason \\ "slow_consumer") do
    case chunk(conn, overloaded_frame(reason)) do
      {:ok, c} -> c
      _ -> conn
    end
  end

  defp mailbox_len do
    case :erlang.process_info(self(), :message_queue_len) do
      {:message_queue_len, n} -> n
      _ -> 0
    end
  end

  # Backpressure tunables, overridable via `config :barkpark, ListenController`.
  # Defaults: shed a slow reader once >500 events back up; hard-kill a fully
  # stalled connection process at ~80 MB (10M words × 8 B) before it can OOM
  # the node.
  @default_mailbox_limit 500
  @default_max_heap_words 10_000_000

  @doc false
  def sse_mailbox_limit,
    do: env(:mailbox_limit, @default_mailbox_limit)

  defp sse_max_heap_words,
    do: env(:max_heap_words, @default_max_heap_words)

  defp env(key, default),
    do: Application.get_env(:barkpark, __MODULE__, [])[key] || default

  # Live-leg result for a broadcast `msg`, with an admin fast-path that ELIDES
  # the per-event `Content.get_document` round-trip `redacted_result/4` runs.
  #
  # EFFICIENCY (task-4469f80374b0bd24): the broadcast already carries
  # `msg.document = Envelope.render(doc, nil, :internal)` — the UNREDACTED render
  # of the just-committed doc (broadcast.ex), current as of THIS event. For an
  # admin caller both gates `redacted_result/4` exists to enforce are provable
  # no-ops:
  #   * field visibility — `Envelope.render`/`redact` return the envelope
  #     UNCHANGED for `is_admin: true` (envelope.ex), so re-rendering the fetched
  #     doc yields bytes identical to the `:internal` snapshot already in hand
  #     (the base envelope is schema/caller-independent); and
  #   * owner-row ACL — `Content.Scope.scope_to_owner` leaves an admin query
  #     UNTOUCHED (scope.ex), so `get_document` never denies an admin a present
  #     row and the `:drop` leg is unreachable for an admin.
  # So the fetch is pure overhead for admins: N subscribers × M mutations/s stops
  # implying N*M redundant DB round-trips during a burst. Forward `msg.document`.
  #
  # FAIL CLOSED ([[field-visibility-read-paths]]): ONLY `is_admin: true` forwards.
  # EVERY other caller — including a non-admin api_token that bypasses owner
  # scoping but STILL redacts `private`/`owner_only` fields, plus every anonymous
  # / user / nil caller — falls through to `redacted_result/4`'s re-render +
  # re-seal path. When in doubt, re-fetch. This optimizes the LIVE leg only; the
  # REPLAY leg keeps calling `redacted_result/4` directly so it still re-renders
  # the CURRENT document (a privacy/content change since a replayed old event is
  # honoured there, where the snapshot is NOT current-as-of-now).
  #
  # Public (`@doc false`) as a testing seam — the live `receive` loop is
  # otherwise un-assertable, same convention as `redacted_result/4`,
  # `format_event/2` and `forward_event?/2`.
  @doc false
  def live_result(msg, _dataset, %CallerContext{is_admin: true}, _scope) do
    if Barkpark.Content.DocumentAccess.generic?(msg), do: msg.document, else: :drop
  end

  def live_result(msg, dataset, caller_context, scope),
    do: redacted_result(msg, dataset, caller_context, scope)

  # The field-visibility + row-ACL chokepoint for the SSE stream. `event` is
  # either a live broadcast `msg` or a stored `%MutationEvent{}` — both carry
  # `doc_id`, `type` and a frozen `document` snapshot. Re-render from the CURRENT
  # document (which also supplies `owner_id` for `owner_only`).
  #
  # A real anonymous SSE subscriber arrives as a `%CallerContext{}` (anonymous),
  # NOT nil — `scope_opts/1` → `CallerContext.from_conn/1` always falls back to
  # `anonymous()`, never nil — and is fail-closed through the `%CallerContext{}`
  # clause below (re-render under the anonymous principal ⇒ public-only). There
  # is NO `nil` clause: a caller-less call has no request-path origin, and the
  # fail-OPEN verbatim-forward it used to do was REMOVED (ctx-s3). The seam now
  # has exactly two shapes — the admin fast-path and the fail-closed re-render.
  #
  # When the live document is UNREADABLE for this caller, distinguish the two
  # causes the bare `not_found` conflated:
  #   * row GONE (a genuine delete) → redact + forward the frozen snapshot, as
  #     before — the delete leg.
  #   * row STILL EXISTS but denied by the owner-row ACL (an `owner_scoped` doc
  #     owned by another user) → return `:drop`. The frozen `event.document` is
  #     a full render of that owner's row, so forwarding it would defeat the
  #     row-level isolation `owner_scoped` exists to provide; the live loop and
  #     replay both skip emitting on `:drop`.
  #   * the caller is GRANT-DERIVED (`scope[:grant_scoped]`) and the read missed
  #     → return `:drop` (task-c9c962c3451fd831). See the decision below.
  #
  # ## DROP, NEVER REDACT, ON A GRANT-NARROWED MISS (task-c9c962c3451fd831)
  #
  # `Content.get_document/4` threads `Content.Scope.maybe_scope_to_grants/2`, so
  # for a grant-derived subscriber a row OUTSIDE her grant ladder comes back as
  # `{:error, :not_found}` — indistinguishable, at this seam, from a delete. The
  # fallback below then redacted and forwarded the FROZEN event-log snapshot, and
  # `Envelope.redact/3` only strips `private`/`owner_only` FIELDS: the frame still
  # shipped `documentId`, `_publishedId`, `_rev`, `_type`, `syncTags` and the
  # document's own public fields to a caller who cannot read that row on any other
  # surface. Both legs leaked it — replay and live — because `forward_event?/2`
  # filters on workspace only, and the grant ladder is a boundary INSIDE a
  # workspace.
  #
  # THE DECISION IS `:drop`, NOT A REDACTED FORWARD. A redacted frame is still an
  # existence oracle: the grantee learns a document of that type, with that id and
  # that rev, exists and just changed. The grant ladder is the whole of what she
  # is allowed to know about this workspace, so the only honest answer is silence.
  #
  # HOW THE MISS IS DETECTED, AND WHY THAT IS HONEST. The signal is the
  # conjunction of (a) `scope[:grant_scoped] == true` — the flag ONLY
  # `ResolveWorkspace` / `AssignGrantScope` / `LiveScope` set, and only for a
  # grant-derived caller, threaded here by `ScopeHelpers.scope_opts/1` — and (b)
  # `get_document/4` returned no row for the scope we just passed. It does NOT
  # re-derive the ladder here; there is no second copy of the grant gate. The two
  # causes it deliberately conflates are both correctly dropped:
  #
  #   * out of grant → drop (the leak this closes); and
  #   * genuinely DELETED → drop as well. A grantee has nothing to show for a row
  #     that no longer exists, and the delete tombstone's payload is the same
  #     frozen snapshot. Losing a delete frame narrows a grantee's cache to
  #     "stale", never to "reads another tenant's row"; that is the correct side
  #     to fail on.
  #
  # A MEMBER IS UNTOUCHED. Grants only ADD access, so a member's `scope` carries
  # no `:grant_scoped` key at all (`ScopeHelpers.maybe_grant_scoped/2` sets it
  # only on `grant_scoped_read: true`), the arm is opts-gated out, and her events
  # resolve through the `{:ok, doc}` branch above — unchanged by this arm.
  #
  # Public (`@doc false`) so the row-ACL leak-guard can assert the drop directly
  # — same testing seam as `replay_since/3`, `format_event/2` and
  # `forward_event?/2` (the live `receive` loop is otherwise un-assertable).
  @doc false
  # A SIBLING PROJECT's event is dropped first (r4a realtime authz sweep). The
  # topic and the replay are keyed by workspace + dataset NAME, which every
  # project in the workspace shares; the re-render below is scoped to the
  # listener's project, so a P2 event missed and fell through to redacting P2's
  # frozen snapshot with P1's schema (usually none) — P2's private fields went
  # out in clear. An event from another project is not this stream's business.
  def redacted_result(event, dataset, %CallerContext{} = ctx, scope) do
    if other_project?(event, scope) or not Barkpark.Content.DocumentAccess.generic?(event),
      do: :drop,
      else: render_or_redact(event, dataset, ctx, scope)
  end

  defp other_project?(event, scope) when is_list(scope) do
    case {Map.get(event, :project_id), Keyword.get(scope, :project_id)} do
      {ev_proj, listener_proj} when is_binary(ev_proj) and is_binary(listener_proj) ->
        ev_proj != listener_proj

      _ ->
        false
    end
  end

  defp other_project?(_event, _scope), do: false

  defp render_or_redact(event, dataset, %CallerContext{} = ctx, scope) do
    case Content.get_document(event.doc_id, event.type, dataset, scope) do
      {:ok, doc} ->
        Envelope.render(doc, fetch_schema(event.type, dataset, scope), ctx)

      _ ->
        if grant_scoped_miss?(scope) or owner_scoped_denied?(event, dataset, scope) do
          :drop
        else
          if is_map(event.document) do
            snapshot = %{
              content: event.document,
              doc_id: event.doc_id,
              paper_content_title: Map.get(event, :paper_content_title),
              type: event.type,
              dataset: dataset,
              workspace_id: Map.get(event, :workspace_id) || Keyword.get(scope, :workspace_id),
              project_id: Map.get(event, :project_id) || Keyword.get(scope, :project_id)
            }

            Envelope.redact_snapshot(snapshot, fetch_schema(event.type, dataset, scope), ctx)
          end
        end
    end
  end

  # True when the unreadable event belongs to a GRANT-DERIVED caller — the read
  # we just ran carried `maybe_scope_to_grants/2`'s gate open, so the miss is a
  # grant denial (or a delete, which drops identically; see the decision above).
  # `scope` is a keyword list built by `ScopeHelpers.scope_opts/1`; the key is
  # absent for every member, token and anonymous listener.
  defp grant_scoped_miss?(scope) when is_list(scope),
    do: Keyword.get(scope, :grant_scoped, false) == true

  defp grant_scoped_miss?(_scope), do: false

  # True when the unreadable event is an owner-row ACL denial on an
  # `owner_scoped` type. Two shapes:
  #
  #   * the row is still present — `get_document` filtered it out for
  #     ownership, not because it is gone;
  #   * the row is GONE (a delete, a discard, or a draft folded into its
  #     published twin) and the caller may not see the owner the event
  #     recorded (barkpark#36447 R2). Before this, any member received another
  #     member's tombstone: type, id and, for a publish, the published id.
  #     `Scope.owner_visible?/3` is `scope_to_owner/2`'s rule for one row: a
  #     recorded nil owner is an unowned row every member sees; an event from
  #     before `mutation_events.owner_recorded` is owner-unknown and only a
  #     caller who sees every owner gets it.
  defp owner_scoped_denied?(event, dataset, scope) do
    Content.owner_scoped?(event.type, dataset, scope) and
      (EventLog.document_present?(event.doc_id, dataset) or
         not Barkpark.Content.Scope.owner_visible?(
           Keyword.get(scope, :caller_context),
           Map.get(event, :owner_id),
           Map.get(event, :owner_recorded, false) == true
         ))
  end

  defp fetch_schema(type, dataset, scope) do
    case Content.Schema.get_schema_for_redaction(type, dataset, scope) do
      {:ok, schema} -> schema
      _ -> nil
    end
  end

  # Workspace ownership gate for a live event. `:shared_only` (a REQUEST that
  # resolved no workspace) forwards ONLY shared-layer events — `workspace_id IS
  # NULL`; a literal `nil` scope still forwards everything (back-compat, and now
  # reachable only from an INTERNAL caller, never from an HTTP request — see the
  # `workspace_id =` derivation in `listen/2`). With a workspace, forward only
  # when the broadcast msg's own denormalised `workspace_id` matches; a
  # cross-workspace event is dropped.
  #
  # Reads `msg.workspace_id` (stamped from `doc.workspace_id` by `tap_broadcast`)
  # instead of a `Repo.exists?(Document …)` existence check. The existence check
  # silently DROPPED every delete tombstone: a delete's `documents` row is GONE
  # by the time the event fires, so the check matched nothing and the
  # tenant-scoped listener never learned of the delete (its cache served the
  # deleted doc forever). The msg's denormalised column survives the delete and
  # is the correct tenant discriminator here. Authz is unchanged —
  # `redacted_result/4` still governs field-visibility on what gets emitted.
  #
  # Public (`@doc false`) so the cross-tenant isolation contract can assert the
  # drop directly — same testing seam as `replay_since/3` and `format_event/2`.
  @doc false
  # Personal Dev Fleet listener presence NEVER rides the SSE fan-out — not even
  # to an unscoped (nil-workspace) subscriber, which the clause below would
  # otherwise forward. A listener heartbeat is per-machine truth, so it must not
  # reach a generic workspace SSE consumer (the live leak, eventId 70357).
  # Mirrors `Sync.Outbox`'s `type != "listener"` exclusion (#5626, PDF-D18).
  # Ordered FIRST so it beats the nil-workspace forward-everything clause.
  def forward_event?(%{type: "listener"}, _workspace_id), do: false

  # The empty-scope sentinel (`ScopeHelpers.scope_opts/1`, task-3e2a70930c6df723):
  # a REQUEST that resolved no workspace sees the SHARED layer only, so forward
  # a live event ONLY when the broadcast's own denormalised `workspace_id` is
  # itself NULL. This is the live-leg twin of `EventLog.replay_since/4`'s
  # `:shared_only` arm (`is_nil(e.workspace_id)`), and the reason the `nil`
  # clause below can keep its documented meaning for internal callers.
  # Ordered AFTER the listener exclusion so that exclusion still wins.
  def forward_event?(%{workspace_id: event_ws}, :shared_only), do: is_nil(event_ws)

  # Msg without a workspace_id key (defensive) — a shared-layer listener drops
  # it, matching the scoped clause's defensive drop further below.
  def forward_event?(_msg, :shared_only), do: false

  def forward_event?(_msg, nil), do: true

  def forward_event?(%{workspace_id: event_ws}, workspace_id)
      when is_binary(workspace_id),
      do: event_ws == workspace_id

  # Msg without a workspace_id key (defensive) — a scoped listener drops it.
  def forward_event?(_msg, workspace_id) when is_binary(workspace_id), do: false

  # Resolve the PubSub topic for the document-list stream. With a workspace,
  # use the additive workspace-scoped topic broadcast by content.ex; without
  # one, fall back to the bare global topic (flat/Default back-compat).
  #
  # `:shared_only` deliberately lands on the BARE topic and NOT on a
  # `documents:ws:shared_only:…` string: `tap_broadcast/5` only publishes a
  # `documents:ws:<id>:…` topic for a write that HAS a workspace, so a
  # shared-layer (workspace_id IS NULL) document is announced on the bare topic
  # alone — subscribing anywhere else would silence the stream entirely. The
  # bare topic still fans out every tenant's events; the DISCLOSURE half is
  # closed one layer down by `forward_event?/2`'s `:shared_only` arm, which
  # drops every event whose own `workspace_id` is non-NULL. Availability and
  # disclosure are separate halves here — do not "fix" this by narrowing the
  # topic and leaving the forward gate permissive.
  defp list_topic(dataset, workspace_id) when is_binary(workspace_id),
    do: "documents:ws:#{workspace_id}:#{dataset}"

  defp list_topic(dataset, _workspace_id), do: "documents:#{dataset}"

  defp preview_listener?(%Plug.Conn{assigns: assigns}),
    do: Map.has_key?(assigns, :preview_claims)

  defp parse_int(nil), do: nil

  defp parse_int(v) when is_binary(v) do
    case Integer.parse(v) do
      {n, _} -> n
      :error -> nil
    end
  end

  defp parse_int(n) when is_integer(n), do: n

  # Catch-all: a list param (`?lastEventId[]=1` → Plug parses to a list) or any
  # other non-scalar falls back to nil instead of raising FunctionClauseError → 500.
  defp parse_int(_), do: nil
end
