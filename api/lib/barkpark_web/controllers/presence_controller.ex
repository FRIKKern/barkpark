defmodule BarkparkWeb.PresenceController do
  @selection_max_bytes 512
  # task-936472b77285df5b — shortened from 15_000: the probabilistic half of
  # expiry (see moduledoc) now bounds its OWN worst case tighter, independent
  # of whether `leave` below was called. A tiny `": keepalive\n\n"` comment
  # every 5s is negligible bandwidth for an open editing session. The
  # DEFAULT only — `keepalive_ms/0` reads `:barkpark, :presence_keepalive_ms`
  # first, so a test can shrink the interval without waiting out this one.
  # Defined here (before @moduledoc) so the doc string below can interpolate
  # it.
  @keepalive_ms 5_000

  @moduledoc """
  Editor presence over HTTP for clients that are not the LiveView Studio
  (task-32b73e85f89d4be7, Studio parity journey J07).

      GET    /w/:ws/p/:proj/v1/data/presence/:dataset?sessionId=&name=&documentId=&staleAfter=
      POST   /w/:ws/p/:proj/v1/data/presence/:dataset/focus
             {"sessionId": "…", "documentId": "…", "field": "seo.metaTitle",
              "selection": {"anchor": Point, "head": Point} | null}
      DELETE /w/:ws/p/:proj/v1/data/presence/:dataset/leave?sessionId=

  The GET is a Server-Sent Events stream. While it is open, the connection
  process is TRACKED in the same Phoenix.Presence room the LiveView Studio
  joins (`Studio.PresenceState.topic/3`: workspace + project + dataset), so
  API clients and Studio users see each other. It sends:

    * `event: session` once, `{"sessionId": …}` — the id to send focus with;
    * `event: presence` with the full room list (`{"presences": [...]}`, narrowed
      to one document by `?documentId=`), first on connect and then on every
      change, each entry `{sessionId, name, color, documentId, field, client}`
      plus `selection` while that session has one;
    * `: keepalive` comments.

  The POST moves that session's focus (document + field path) and, optionally,
  its text selection (task-d47c05259837093f, shared carets): the canvas
  `bp-canvas-selection` detail, `Point = {blockId, path?, offset}`. A focus
  without `selection` clears it. Over #{@selection_max_bytes} bytes of JSON is
  a 413; any other shape is a 422. It answers 404 unless the session is live
  AND was opened by the same API token, so one caller cannot steer another's
  cursor.

  ## Leaving (task-936472b77285df5b)

  `DELETE .../leave?sessionId=` untracks the caller's OWN session from the
  room at once — same ownership check as `focus` (404 unless the session is
  live and was opened by the same API token), so a session can only remove
  itself, never another's. Idempotent: the session is gone after the first
  call, so a SECOND leave finds no live session and answers the SAME 404 as
  the first call would have before the session ever existed — "nothing to
  do" is not an error. The stream behind the removed session exits right
  after untracking (its own `receive` loop, not this request's), so the SSE
  connection itself closes too, not just the room entry.

  WHY THIS EXISTS, GIVEN THE EXPIRY BELOW ALREADY CLAIMS TO COVER IT. Found
  live on guerrilla.barkpark.cloud (task-936472b77285df5b): a closed stream's
  entry lingered 20-40s instead of leaving "at the latest on the next
  keepalive write" as the paragraph below promises. Two candidate causes were
  checked, not assumed. Candidate 1, moot: a handled `presence_diff` already
  calls `chunk/2` whenever the VISIBLE entries change (`send_snapshot/4`), so
  a write failure there finds a dead socket just as fast as a keepalive would
  — a busy room with visible churn was never the slow case. Candidate 2,
  confirmed and FIXED here: the keepalive used to be a plain `receive ...
  after` timeout, and an `after` clause's clock restarts on every message
  that `receive` handles — including a `presence_diff` for a document this
  stream's `?documentId=` filter does NOT show, which recomputes `entries/2`,
  finds no visible change, writes nothing, and still resets the clock. A busy
  room whose other activity stayed off-filter could starve the keepalive
  indefinitely. Fixed by scheduling it with `Process.send_after/3` instead
  (see `schedule_keepalive/0`): a timer fired by `self()` keeps its own
  schedule no matter what else lands in the mailbox. The reverse proxy's
  handling of a closed downstream connection remains unverified from here —
  an explicit leave sidesteps it either way, by having the client state its
  own departure instead of waiting to be inferred. `pagehide` cannot use
  `navigator.sendBeacon` for this: a beacon can only POST, and cannot carry
  the bearer `Authorization` header this route requires. Use
  `fetch(url, {method: "DELETE", keepalive: true, headers: {Authorization: …}})`
  instead — `keepalive: true` is what lets it outlive the unloading page.

  Expiry (the fallback for a client that cannot or does not call leave — a
  crash, a network cut, an older client): Phoenix.Presence drops an entry
  when its tracking process exits. The stream process exits when the client
  disconnects, and at the latest on the next keepalive write (every
  #{div(@keepalive_ms, 1000)} s — shortened from the original 15s, and now on
  its own timer rather than a resettable `after`, both for exactly this
  reason, task-936472b77285df5b) that finds the socket closed. This remains
  probabilistic wherever the proxy's own half-close detection is slower than
  that; `leave` is the deterministic path and clients SHOULD call it whenever
  they can.

  ## A client that went to sleep (`staleAfter`)

  A laptop that sleeps, or a tab the browser freezes, neither leaves nor
  closes its socket: the keepalive writes land in TCP buffers until the
  kernel gives up on the peer, up to about 15 minutes later, and all that
  time the room shows the sleeper as present. A client that asks for
  `?staleAfter=<seconds>` (at least 1) promises a focus POST at least that
  often, re-sending its current focus when nothing moved; a stream that
  hears none for that long leaves the room and ends on its next keepalive
  tick. The client, once awake, opens a new stream with its `sessionId` and
  is back. A focus POST that repeats the session's focus only marks it as
  heard: nothing in the room changes, so nothing is broadcast. Without the
  parameter a stream never expires this way (the LiveView Studio, older
  clients).

  Identity is the client's to state: the Studio parity app proxies every
  browser user through one server token, so `?name=` carries the person and
  defaults to the token's label. A signed-in editor may also come with their
  own login session as the bearer (task-cc6ad07a8aa36338): then the session's
  user is the principal, owning its sessions and naming it by default. Only
  workspace members may join; a caller
  admitted by a narrow grant is refused, because the room shows which
  documents everyone in the project is editing.
  """

  use BarkparkWeb, :controller
  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  alias Barkpark.Content.DraftId
  alias Barkpark.Realtime.DrainSignal
  alias BarkparkWeb.{ErrorResponse, Presence}
  alias BarkparkWeb.Studio.PresenceState

  @session_re ~r/\A[A-Za-z0-9_-]{1,64}\z/

  def stream(conn, %{"dataset" => dataset} = params) do
    with {:ok, topic, token} <- room(conn, dataset),
         {:ok, sid} <- session_id(params["sessionId"]) do
      key = presence_key(sid)
      doc_filter = blank_to_nil(params["documentId"])
      stale_ms = stale_after_ms(params["staleAfter"])
      # This stream's own identity, kept in its room entry and Registry tag,
      # so a waiting leave/focus can tell which of a session's streams ended.
      stream_ref = make_ref()

      meta = %{
        doc_id: doc_filter && DraftId.published_id(doc_filter),
        type: nil,
        dataset: dataset,
        project_id: Keyword.get(scope_opts(conn), :project_id),
        name: display_name(params["name"], token),
        color: PresenceState.pick_color(sid),
        joined_at: System.system_time(:second),
        field: nil,
        client: "api",
        session_id: sid,
        owner: owner_ref(token),
        # Internal, like `owner`: entry/2 copies neither into a frame.
        stream: stream_ref,
        node: node()
      }

      Phoenix.PubSub.subscribe(Barkpark.PubSub, topic)
      # Tagged, so a waiting leave/focus can tell this stream from another
      # request subscribed to the same topic (see `ask_stream/3`).
      Phoenix.PubSub.subscribe(Barkpark.PubSub, session_topic(topic, sid),
        metadata: {:presence_stream, stream_ref}
      )

      # #23880 — however the stream ends, a raise included, it leaves the
      # room and drops all three subscriptions. Bandit keeps a keep-alive
      # connection's process for its next request, so an entry left tracked
      # (a `:retire`, a failed write) outlived the stream: leave/focus found
      # it "live", nobody was left to ack, and they answered 404 only after
      # the full ack wait. Untrack is a no-op after a leave or a stale exit,
      # which already untracked; a leave's ack was sent before this runs.
      try do
        {:ok, _} = Presence.track(self(), topic, key, meta)

        run_stream(conn, sid, %{
          topic: topic,
          key: key,
          doc_filter: doc_filter,
          last: nil,
          stale_ms: stale_ms,
          heard: nil,
          focus: nil
        })
      after
        Presence.untrack(self(), topic, key)
        DrainSignal.unsubscribe()
        # Tells a leave/focus waiting on this stream that nobody will ack.
        # Sent after the untrack, so a request that subscribed too late for
        # it already finds the session gone; and after any leave ack, so a
        # leave that worked never reads it as a 404.
        Phoenix.PubSub.broadcast_from(
          Barkpark.PubSub,
          self(),
          session_topic(topic, sid),
          {:presence_stream_gone, stream_ref}
        )

        Phoenix.PubSub.unsubscribe(Barkpark.PubSub, session_topic(topic, sid))
        Phoenix.PubSub.unsubscribe(Barkpark.PubSub, topic)
      end
    else
      {:error, status, code, message} ->
        ErrorResponse.emit_custom(conn, status, code, message, %{})
    end
  end

  def focus(conn, %{"dataset" => dataset} = params) do
    with {:ok, topic, token} <- room(conn, dataset),
         {:ok, sid} <- required_session(params["sessionId"]),
         {:ok, selection} <- selection(params["selection"]) do
      doc_id = blank_to_nil(params["documentId"])
      field = blank_to_nil(params["field"])

      want = doc_id && DraftId.published_id(doc_id)
      focus = %{doc_id: want, field: field, selection: selection}

      # The answer is the room entry READ BACK after the stream applied it,
      # never the request echoed: a 200 means the room now says this.
      with :ok <-
             ask_stream(
               {topic, sid, token},
               &{:presence_focus, focus, &1},
               :presence_focus_applied
             ),
           %{} = entry <- read_entry(topic, sid, want, field, selection) do
        json(conn, %{result: entry})
      else
        _ ->
          {:error, status, code, message} = not_live()
          ErrorResponse.emit_custom(conn, status, code, message, %{})
      end
    else
      {:error, status, code, message} ->
        ErrorResponse.emit_custom(conn, status, code, message, %{})
    end
  end

  @doc """
  DELETE /w/:ws/p/:proj/v1/data/presence/:dataset/leave?sessionId= — untrack
  the caller's OWN session at once. 404 unless the session is live and was
  opened by the SAME API token as `focus`/`stream` require — a session can
  remove only itself. Idempotent: once untracked, a second call finds no
  live session and answers the same 404, which IS the no-op (nothing to
  remove, not an error).
  """
  def leave(conn, %{"dataset" => dataset} = params) do
    with {:ok, topic, token} <- room(conn, dataset),
         {:ok, sid} <- required_session(params["sessionId"]),
         :ok <- ask_stream({topic, sid, token}, &{:presence_leave, &1}, :presence_left) do
      json(conn, %{left: true, sessionId: sid})
    else
      {:error, status, code, message} ->
        ErrorResponse.emit_custom(conn, status, code, message, %{})
    end
  end

  # ── The stream loop ──────────────────────────────────────────────────────

  defp run_stream(conn, sid, state) do
    conn =
      conn
      |> put_resp_content_type("text/event-stream")
      |> put_resp_header("cache-control", "no-cache")
      |> put_resp_header("connection", "keep-alive")
      |> send_chunked(200)

    with {:ok, conn} <- chunk(conn, frame("session", %{sessionId: sid})),
         {:ok, conn, last} <- send_snapshot(conn, state.topic, state.doc_filter, nil) do
      schedule_keepalive()
      # task-2bcada0faa01ebb2 — see Barkpark.Realtime.DrainSignal.
      DrainSignal.subscribe()

      loop(conn, %{state | last: last, heard: now_ms()})
    else
      _ -> conn
    end
  end

  defp loop(conn, state) do
    receive do
      :sse_overloaded ->
        conn

      {:presence_focus, focus, {from, ref}} ->
        # The same focus again is a `staleAfter` beat: it moves nothing.
        if focus != state.focus,
          do: Presence.update(self(), state.topic, state.key, &Map.merge(&1, focus))

        send(from, {:presence_focus_applied, ref})
        loop(conn, %{state | focus: focus, heard: now_ms()})

      # task-936472b77285df5b — an explicit leave. untrack/3 MUST run from
      # THIS process (the one `track/4` named in `stream/2`): the leave
      # HTTP request is a different, short-lived process that cannot
      # untrack on this stream's behalf directly, which is why it is a
      # broadcast + ack here, the same shape `:presence_focus` already uses.
      # Does NOT recurse: the session is gone, so the stream ends with it —
      # exactly what the client wanted (one less thing to clean up later),
      # not a room entry surviving its own removal request.
      {:presence_leave, {from, ref}} ->
        Presence.untrack(self(), state.topic, state.key)
        send(from, {:presence_left, ref})
        conn

      %Phoenix.Socket.Broadcast{event: "presence_diff"} ->
        case send_snapshot(conn, state.topic, state.doc_filter, state.last) do
          {:ok, conn, last} -> loop(conn, %{state | last: last})
          _ -> conn
        end

      # task-936472b77285df5b — scheduled with `Process.send_after/3`, NOT a
      # `receive ... after` timeout: an `after` clause's clock restarts on
      # EVERY message this `receive` handles, so a `?documentId=`-filtered
      # stream in a busy room (other sessions' diffs on OTHER documents keep
      # arriving, matching `presence_diff` above and re-entering `receive`,
      # but never writing — see `send_snapshot/4`) could starve it
      # indefinitely. A timer fired by `self()` is independent of whatever
      # else lands in this mailbox, so it keeps its own schedule regardless.
      :keepalive ->
        if stale?(state) do
          # A client that asked for `staleAfter` and went quiet: asleep, or gone
          # without a word. It leaves now, not when TCP gives up on it.
          Presence.untrack(self(), state.topic, state.key)
          conn
        else
          case chunk(conn, ": keepalive\n\n") do
            {:ok, conn} ->
              schedule_keepalive()
              loop(conn, state)

            _ ->
              conn
          end
        end

      # task-2bcada0faa01ebb2 — this slot is retiring (DeployController.
      # retire_sse/2, called by instance-deploy.sh right after the Caddy
      # flip). End now with a distinguishable final frame instead of
      # sitting alive-but-deaf until systemd's drain/SIGKILL — see
      # Barkpark.Realtime.DrainSignal. MUST STAY ABOVE `_other` below: a
      # bare wildcard clause matches EVERYTHING, including `:retire`
      # itself. Does NOT recurse: returning conn ends loop/2 (and the
      # controller action).
      :retire ->
        case chunk(conn, DrainSignal.retire_frame()) do
          {:ok, c} -> c
          _ -> conn
        end

      _other ->
        loop(conn, state)
    end
  end

  defp schedule_keepalive, do: Process.send_after(self(), :keepalive, keepalive_ms())

  defp keepalive_ms, do: Application.get_env(:barkpark, :presence_keepalive_ms, @keepalive_ms)

  defp stale?(%{stale_ms: nil}), do: false
  defp stale?(%{stale_ms: ms, heard: heard}), do: now_ms() - heard > ms

  defp now_ms, do: System.monotonic_time(:millisecond)

  # `?staleAfter=` in whole seconds, at least 1; anything else means no expiry.
  defp stale_after_ms(v) when is_binary(v) do
    case Integer.parse(v) do
      {s, ""} when s >= 1 -> s * 1_000
      _ -> nil
    end
  end

  defp stale_after_ms(_), do: nil

  # One frame per CHANGE of the visible list: a diff for another document, or
  # one that only moved `joined_at`, sends nothing.
  defp send_snapshot(conn, topic, doc_filter, last) do
    entries = entries(topic, doc_filter)

    if entries == last do
      {:ok, conn, last}
    else
      case chunk(conn, frame("presence", %{presences: entries})) do
        {:ok, conn} -> {:ok, conn, entries}
        error -> error
      end
    end
  end

  defp entries(topic, doc_filter) do
    topic
    |> Presence.list()
    # Newest meta first, so a session open twice (a reconnect racing its old
    # stream's exit, or one Studio user in two tabs) shows once, as it is now.
    |> Enum.flat_map(fn {key, %{metas: metas}} ->
      metas |> Enum.reverse() |> Enum.map(&entry(key, &1))
    end)
    |> Enum.filter(&(is_nil(doc_filter) or &1.documentId == DraftId.published_id(doc_filter)))
    |> Enum.uniq_by(& &1.sessionId)
    |> Enum.sort_by(&{&1.name || "", &1.sessionId})
  end

  # Studio LiveView metas carry no session id or field; their presence key is
  # the Studio user id, which plays the same role.
  # `selection` is present only while set, so an entry without one keeps the
  # six keys it always had.
  defp entry(key, meta) do
    entry = %{
      sessionId: Map.get(meta, :session_id) || key,
      name: Map.get(meta, :name),
      color: Map.get(meta, :color),
      documentId: Map.get(meta, :doc_id),
      field: Map.get(meta, :field),
      client: Map.get(meta, :client, "studio")
    }

    case Map.get(meta, :selection) do
      nil -> entry
      selection -> Map.put(entry, :selection, selection)
    end
  end

  defp frame(event, data), do: "event: #{event}\ndata: #{Jason.encode!(data)}\n\n"

  @focus_apply_ms 2_000

  # Hands `msg` (built around `{self(), ref}`) to the session's stream(s)
  # and waits for the `tag` ack: `:ok`, else the 404 tuple. The ownership
  # check runs AFTER subscribing to the session topic, so a stream that ends
  # from here on is heard ending (#23880). The wait counts the streams the
  # room listed, by identity: an entry of THIS node with no live subscriber
  # is already gone (killed; the tracker has not caught up), and each
  # `{:presence_stream_gone, stream}`, or a local monitor's `:DOWN`, crosses
  # one off. When none is left it answers 404 at once, without asking the
  # room again: another node's untrack reaches this node's Presence later
  # than its broadcast. The room itself is heard too: another node's entry
  # leaving in a `presence_diff` crosses it off, so a stream that ended
  # there before this request subscribed (its gone broadcast missed, the
  # tracker not yet caught up) still answers 404 the moment the room learns.
  # A process already in the room keeps its own subscription and diffs
  # untouched; it only waits on the session topic.
  defp ask_stream({topic, sid, _token} = session, build_msg, tag) do
    st = session_topic(topic, sid)
    room = topic not in Registry.keys(Barkpark.PubSub, self())
    if room, do: Phoenix.PubSub.subscribe(Barkpark.PubSub, topic)
    Phoenix.PubSub.subscribe(Barkpark.PubSub, st)

    try do
      with {:ok, metas} <- live_session(session) do
        local =
          for {pid, {:presence_stream, s}} <- Registry.lookup(Barkpark.PubSub, st),
              into: %{},
              do: {s, pid}

        expected =
          metas
          |> Enum.reject(&(Map.get(&1, :node) == node() and not is_map_key(local, &1.stream)))
          |> MapSet.new(&stream_identity/1)

        if MapSet.size(expected) == 0,
          do: not_live(),
          else:
            broadcast_and_wait(
              st,
              build_msg,
              tag,
              %{session: session, expected: expected, room: room},
              local
            )
      end
    after
      Phoenix.PubSub.unsubscribe(Barkpark.PubSub, st)
      if room, do: Phoenix.PubSub.unsubscribe(Barkpark.PubSub, topic)
      flush_stream_gone(room && topic)
    end
  end

  defp broadcast_and_wait(st, build_msg, tag, wait, local) do
    mons =
      for {s, pid} <- local, MapSet.member?(wait.expected, s), into: %{} do
        {Process.monitor(pid), s}
      end

    # The monitors go whatever happens below, a raise included.
    try do
      ref = make_ref()
      Phoenix.PubSub.broadcast_from(Barkpark.PubSub, self(), st, build_msg.({self(), ref}))

      case await_ack(tag, ref, Map.put(wait, :mons, mons), now_ms() + @focus_apply_ms) do
        :ok -> :ok
        _ -> not_live()
      end
    after
      Enum.each(Map.keys(mons), &Process.demonitor(&1, [:flush]))
    end
  end

  # An entry from a node still running an older build has no `stream`; only
  # the room (a `presence_diff`, or `:presence_stream_gone` without one and
  # a fresh read) or the timeout ends it.
  defp stream_identity(%{stream: s}), do: s
  defp stream_identity(meta), do: {:untagged, Map.get(meta, :phx_ref)}

  defp await_ack(tag, ref, wait, deadline) do
    mons = wait.mons
    room = wait.room

    receive do
      {^tag, ^ref} ->
        :ok

      # One of the session's streams ended. Its ack, had it acked, came first.
      {:presence_stream_gone, s} ->
        stream_ended(tag, ref, wait, deadline, s)

      {:DOWN, mon, :process, _pid, _reason} when is_map_key(mons, mon) ->
        stream_ended(tag, ref, %{wait | mons: Map.delete(mons, mon)}, deadline, mons[mon])

      # From a node on an older build: no identity, so ask the room, and
      # keep only the streams it still lists (the one that ended among them).
      :presence_stream_gone ->
        case live_session(wait.session) do
          {:ok, metas} ->
            still = MapSet.new(metas, &stream_identity/1)
            next_or_gone(tag, ref, wait, deadline, MapSet.intersection(wait.expected, still))

          _ ->
            acked_or_gone(tag, ref)
        end

      %Phoenix.Socket.Broadcast{event: "presence_diff", payload: payload} when room ->
        expected = room_left(wait.expected, payload, wait.session)

        if MapSet.size(expected) == 0,
          do: acked_or_gone(tag, ref),
          else: await_ack(tag, ref, %{wait | expected: expected}, deadline)
    after
      max(deadline - now_ms(), 0) -> :timeout
    end
  end

  defp stream_ended(tag, ref, wait, deadline, s),
    do: next_or_gone(tag, ref, wait, deadline, MapSet.delete(wait.expected, s))

  defp next_or_gone(tag, ref, wait, deadline, expected) do
    if MapSet.size(expected) == 0,
      do: acked_or_gone(tag, ref),
      else: await_ack(tag, ref, %{wait | expected: expected}, deadline)
  end

  # Every way the wait ends empty-handed checks the mailbox first: the diff
  # comes from the tracker, not the stream, so it can overtake an ack the
  # stream sent just before it left, and a reread or a gone notice can land
  # behind one already queued. An ack already here still counts.
  defp acked_or_gone(tag, ref) do
    receive do
      {^tag, ^ref} -> :ok
    after
      0 -> :gone
    end
  end

  # `expected` less the session's entries this diff removed. Only another
  # node's (or an older build's, which has no `node`): this node's streams
  # are crossed off by their own gone broadcast or `:DOWN`, which follow
  # their ack. A meta update leaves and joins in the same diff, so a stream
  # that also joined stays; an untagged one is followed to its new `phx_ref`.
  defp room_left(expected, payload, {_topic, sid, _token}) do
    key = presence_key(sid)
    joins = diff_metas(payload, :joins, key)
    leaves = diff_metas(payload, :leaves, key)

    moved =
      for %{phx_ref_prev: prev} = meta <- joins,
          not is_map_key(meta, :stream),
          MapSet.member?(expected, {:untagged, prev}),
          do: {{:untagged, prev}, stream_identity(meta)}

    expected =
      Enum.reduce(moved, expected, fn {from, to}, acc ->
        acc |> MapSet.delete(from) |> MapSet.put(to)
      end)

    stayed = MapSet.new(joins, &stream_identity/1)
    moved_from = MapSet.new(moved, &elem(&1, 0))

    leaves
    |> Enum.reject(&(Map.get(&1, :node) == node()))
    |> Enum.map(&stream_identity/1)
    |> Enum.reject(&(MapSet.member?(stayed, &1) or MapSet.member?(moved_from, &1)))
    |> Enum.reduce(expected, &MapSet.delete(&2, &1))
  end

  defp diff_metas(payload, side, key) do
    case payload |> Map.get(side, %{}) |> Map.get(key) do
      %{metas: metas} when is_list(metas) -> metas
      _ -> []
    end
  end

  defp flush_stream_gone(topic) do
    receive do
      {:presence_stream_gone, _} -> flush_stream_gone(topic)
      :presence_stream_gone -> flush_stream_gone(topic)
      %Phoenix.Socket.Broadcast{topic: ^topic} when is_binary(topic) -> flush_stream_gone(topic)
    after
      0 -> :ok
    end
  end

  # The session's entry as the Presence store holds it now, picked by the
  # values just applied (a session open twice carries one meta per stream).
  defp read_entry(topic, sid, doc_id, field, selection) do
    case Presence.get_by_key(topic, presence_key(sid)) do
      %{metas: metas} ->
        metas
        |> Enum.map(&entry(presence_key(sid), &1))
        |> Enum.find(
          &(&1.documentId == doc_id and &1.field == field and
              Map.get(&1, :selection) == selection)
        )

      _ ->
        nil
    end
  end

  # ── Scope, identity, ownership ───────────────────────────────────────────

  # The room is the Studio's: workspace + project + dataset. A caller with no
  # resolved workspace, or one admitted by a grant rather than membership, is
  # refused before anything is tracked.
  defp room(conn, dataset) do
    scope = scope_opts(conn)
    ws = Keyword.get(scope, :workspace_id)

    cond do
      not is_binary(ws) ->
        {:error, 403, "forbidden", "presence needs a workspace-scoped URL (/w/:ws/p/:proj/…)"}

      Keyword.get(scope, :grant_scoped) == true ->
        {:error, 403, "forbidden", "presence is for workspace members; a grant does not admit it"}

      true ->
        {:ok, PresenceState.topic(ws, Keyword.get(scope, :project_id), dataset), principal(conn)}
    end
  end

  defp session_id(nil), do: {:ok, PresenceState.generate_user_id()}
  defp session_id(""), do: {:ok, PresenceState.generate_user_id()}
  defp session_id(sid), do: required_session(sid)

  defp required_session(sid) when is_binary(sid) do
    if Regex.match?(@session_re, sid),
      do: {:ok, sid},
      else: {:error, 422, "validation_failed", "sessionId must be 1-64 of A-Z a-z 0-9 _ -"}
  end

  defp required_session(_),
    do:
      {:error, 422, "validation_failed",
       "sessionId is required (the id the stream's session event sent)"}

  # ── Selection (shared carets) ────────────────────────────────────────────

  # `nil` (absent or JSON null) is the blurred state. Size is checked on the
  # re-encoded value, before the shape, so an oversized body is a 413 whatever
  # it holds.
  defp selection(nil), do: {:ok, nil}

  defp selection(sel) do
    cond do
      byte_size(Jason.encode!(sel)) > @selection_max_bytes ->
        {:error, 413, "payload_too_large",
         "selection must be at most #{@selection_max_bytes} bytes of JSON"}

      BarkparkWeb.Studio.PresenceState.selection_shape?(sel) ->
        {:ok, sel}

      true ->
        {:error, 422, "validation_failed",
         "selection must be null or {anchor, head}, each {blockId, path?, offset}"}
    end
  end

  # `{:ok, metas}`, one meta per stream tracked under the session id, when
  # one of them was opened by this token; else the 404 tuple.
  defp live_session({topic, sid, token}) do
    case Presence.get_by_key(topic, presence_key(sid)) do
      %{metas: metas} when is_list(metas) ->
        if Enum.any?(metas, &(Map.get(&1, :owner) == owner_ref(token))),
          do: {:ok, metas},
          else: not_live()

      _ ->
        not_live()
    end
  end

  defp not_live,
    do: {:error, 404, "not_found", "no open presence stream with this sessionId for this token"}

  defp presence_key(sid), do: "api:" <> sid
  defp session_topic(topic, sid), do: topic <> ":session:" <> sid

  # The API token, else the member's login-session user that
  # `RequireTokenOrMemberSession` admitted (it lets no other user through).
  defp principal(conn), do: conn.assigns[:api_token] || conn.assigns[:current_user]

  # Compared, never shown: entries/2 does not copy it into a frame. A user is
  # tagged so its id can never stand for a token's.
  defp owner_ref(%Barkpark.Accounts.User{id: id}) when is_binary(id),
    do: :erlang.phash2({:user, id})

  defp owner_ref(%{id: id}) when is_binary(id), do: :erlang.phash2(id)
  defp owner_ref(_), do: nil

  defp display_name(name, _token) when is_binary(name) and name != "",
    do: String.slice(String.trim(name), 0, 80)

  defp display_name(_name, %Barkpark.Accounts.User{email: email}) when is_binary(email),
    do: email

  defp display_name(_name, %{label: label}) when is_binary(label) and label != "", do: label
  defp display_name(_name, %{name: name}) when is_binary(name) and name != "", do: name
  defp display_name(_name, _token), do: "API client"

  defp blank_to_nil(v) when is_binary(v), do: if(String.trim(v) == "", do: nil, else: v)
  defp blank_to_nil(_), do: nil
end
