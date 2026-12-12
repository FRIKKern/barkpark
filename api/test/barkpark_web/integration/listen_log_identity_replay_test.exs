defmodule BarkparkWeb.Integration.ListenLogIdentityReplayTest do
  @moduledoc """
  #27410. A listen stream says which event log it reads and when the replay of
  missed events is over:

    * the welcome frame's `eventLogId` is the same on every reconnect to one
      log and differs for another log (a reset database here);
    * one `replay-finished` frame follows the replay, before any live event,
      carrying the newest event id the replay read. It is sent when the replay
      sent this reader nothing as well.

  Driven through the real HTTP door (`ConnTest`) and, for "arrives while the
  stream is open", over a real socket (Bandit + `:gen_tcp`).
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures

  alias Barkpark.{Auth, Repo, Tenancy}

  @type_name "post"

  setup do
    ws = create_workspace!("listen-log-#{System.unique_integer([:positive])}")
    proj = create_project!(ws)
    ds = "listen-log-ds-#{System.unique_integer([:positive])}"
    {:ok, _} = Tenancy.get_or_create_dataset(proj, ds)

    raw = "listen-log-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "listen-log-member", ds, ["read"], ws.id)

    {:ok, ws: ws, proj: proj, ds: ds, raw: raw}
  end

  defp path(ctx), do: "/w/#{ctx.ws.slug}/p/#{ctx.proj.slug}/v1/data/listen/#{ctx.ds}"

  # Opens the stream; `before_shed` messages reach the connection process
  # first (a live broadcast), then `:sse_overloaded` ends it.
  defp capture(ctx, params, before_shed \\ []) do
    conn = put_req_header(ctx.conn, "authorization", "Bearer " <> ctx.raw)
    task = Task.async(fn -> get(conn, path(ctx), params) end)
    Enum.each(before_shed, &send(task.pid, &1))
    send(task.pid, :sse_overloaded)
    conn = Task.await(task, 20_000)
    assert conn.status == 200
    conn.resp_body
  end

  # Every frame as {event, data}, in stream order. Comments are skipped.
  defp frames(body) do
    body
    |> String.split("\n\n", trim: true)
    |> Enum.map(fn frame ->
      lines = String.split(frame, "\n", trim: true)
      event = Enum.find_value(lines, &field(&1, "event: "))
      data = Enum.find_value(lines, &field(&1, "data: "))
      {event, data && Jason.decode!(data)}
    end)
    |> Enum.reject(fn {event, _} -> is_nil(event) end)
  end

  defp field(line, prefix),
    do: if(String.starts_with?(line, prefix), do: String.replace_prefix(line, prefix, ""))

  defp names(body), do: Enum.map(frames(body), &elem(&1, 0))

  defp only!(body, name) do
    matching_data = for {^name, data} <- frames(body), do: data

    assert match?([_], matching_data),
           "expected exactly one #{name} frame in:\n#{body}"

    [data] = matching_data
    data
  end

  defp log_id(ctx), do: only!(capture(ctx, %{}), "welcome")["eventLogId"]

  defp write!(ctx, title) do
    {:ok, doc} = create_document_in!(ctx.ws, ctx.proj, @type_name, %{"title" => title}, ctx.ds)
    doc
  end

  defp event_ids(body), do: for({"mutation", d} <- frames(body), do: d["eventId"])

  describe "eventLogId on the welcome frame" do
    test "is the same on every reconnect to the same log", ctx do
      first = log_id(ctx)
      write!(ctx, "between connects")

      assert is_binary(first)
      assert {:ok, _} = Ecto.UUID.cast(first)
      assert log_id(ctx) == first
      assert log_id(ctx) == first
    end

    test "differs once the database is another log (reset)", ctx do
      before = log_id(ctx)

      # A reset database starts with no identity row; the next read makes one.
      Repo.query!("DELETE FROM event_log_identity")

      after_reset = log_id(ctx)
      assert is_binary(after_reset)
      refute after_reset == before
      assert log_id(ctx) == after_reset
    end

    test "differs once the database is a restored copy (another database oid)", ctx do
      before = log_id(ctx)
      Repo.query!("UPDATE event_log_identity SET database_oid = database_oid + 1")

      restored = log_id(ctx)
      refute restored == before
      assert log_id(ctx) == restored
    end
  end

  describe "replay-finished" do
    test "comes once, after the replayed events, carrying the last id read", ctx do
      write!(ctx, "zero")
      since = only!(capture(ctx, %{}), "replay-finished")["lastEventId"]
      write!(ctx, "one")
      write!(ctx, "two")

      body = capture(ctx, %{"lastEventId" => Integer.to_string(since)})
      replayed = event_ids(body)

      assert length(replayed) == 2
      assert names(body) == ["welcome", "mutation", "mutation", "replay-finished", "overloaded"]

      assert only!(body, "replay-finished") == %{
               "type" => "replay-finished",
               "lastEventId" => List.last(replayed)
             }

      # The frame moves no client cursor: it has no id: line.
      refute body =~ ~r/^id: [^\n]*\nevent: replay-finished/m

      # The bytes, `type` first, as every frame here begins.
      log = only!(body, "welcome")["eventLogId"]
      assert body =~ ~s(event: welcome\ndata: {"type":"welcome","eventLogId":"#{log}"}\n\n)

      assert body =~
               ~s(\n\nevent: replay-finished\ndata: {"type":"replay-finished","lastEventId":#{List.last(replayed)}}\n\n)
    end

    test "comes before a live event that arrived during the replay", ctx do
      Phoenix.PubSub.subscribe(Barkpark.PubSub, "documents:ws:#{ctx.ws.id}:#{ctx.ds}")
      doc = write!(ctx, "live")

      msg =
        receive do
          {:document_changed, %{doc_id: id} = m} when id == doc.doc_id -> m
        after
          2_000 -> flunk("no broadcast for #{doc.doc_id}")
        end

      body = capture(ctx, %{"lastEventId" => "0"}, [{:document_changed, msg}])

      assert names(body) ==
               ["welcome", "mutation", "replay-finished", "mutation", "overloaded"]
    end

    test "comes when the replay held events this reader may not see", ctx do
      write!(ctx, "zero")
      since = only!(capture(ctx, %{}), "replay-finished")["lastEventId"]
      write!(ctx, "one")
      write!(ctx, "two")

      # `post` events only; this reader asked for another type.
      body = capture(ctx, %{"lastEventId" => Integer.to_string(since), "types" => "page"})
      everything = event_ids(capture(ctx, %{"lastEventId" => Integer.to_string(since)}))

      assert event_ids(body) == []
      assert names(body) == ["welcome", "replay-finished", "overloaded"]
      assert only!(body, "replay-finished")["lastEventId"] == List.last(everything)
      assert List.last(everything) > since
    end

    test "comes when there was nothing to replay: lastEventId is the cursor sent", ctx do
      write!(ctx, "zero")
      since = only!(capture(ctx, %{}), "replay-finished")["lastEventId"]

      body = capture(ctx, %{"lastEventId" => Integer.to_string(since)})
      assert names(body) == ["welcome", "replay-finished", "overloaded"]
      assert only!(body, "replay-finished")["lastEventId"] == since
    end

    test "without a Last-Event-ID it carries the welcome head, null on an empty log", ctx do
      empty = capture(ctx, %{})
      assert names(empty) == ["welcome", "replay-finished", "overloaded"]
      assert only!(empty, "replay-finished")["lastEventId"] == nil

      write!(ctx, "one")
      body = capture(ctx, %{})
      [_, head] = Regex.run(~r/^id: (\d+)\nevent: welcome\n/m, body)
      assert only!(body, "replay-finished")["lastEventId"] == String.to_integer(head)
    end

    test "resuming from it reads only what was written after the previous replay", ctx do
      write!(ctx, "zero")
      first = only!(capture(ctx, %{"lastEventId" => "0", "types" => "page"}), "replay-finished")
      later = write!(ctx, "later")

      body = capture(ctx, %{"lastEventId" => Integer.to_string(first["lastEventId"])})
      assert [%{"documentId" => id}] = for({"mutation", d} <- frames(body), do: d)
      assert id == later.doc_id
    end
  end

  describe "over a real socket" do
    setup ctx do
      server = start_supervised!({Bandit, plug: BarkparkWeb.Endpoint, port: 0, ip: :loopback})
      {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
      Map.put(ctx, :port, port)
    end

    test "replay-finished arrives while the stream stays open", ctx do
      write!(ctx, "one")
      {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", ctx.port, [:binary, active: false])

      :ok =
        :gen_tcp.send(
          socket,
          "GET #{path(ctx)}?lastEventId=0 HTTP/1.1\r\nhost: localhost\r\n" <>
            "authorization: Bearer #{ctx.raw}\r\naccept: text/event-stream\r\n\r\n"
        )

      got = read_until(socket, "event: replay-finished", "")
      :gen_tcp.close(socket)

      assert got =~ "event: welcome"
      assert got =~ "event: mutation"
      assert got =~ "event: replay-finished"
      assert :binary.match(got, "event: mutation") < :binary.match(got, "event: replay-finished")
    end
  end

  defp read_until(socket, marker, acc) do
    if String.contains?(acc, marker) do
      acc
    else
      case :gen_tcp.recv(socket, 0, 5_000) do
        {:ok, data} -> read_until(socket, marker, acc <> data)
        {:error, _} -> acc
      end
    end
  end
end
