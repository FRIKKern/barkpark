defmodule BarkparkWeb.ChatSendNamesRowTest do
  @moduledoc """
  `POST /v1/chat/sessions/:id/messages` names the row it stored
  (task-24937c842104d1a4).

  The 202 said only `accepted: true`, so a client had to find its own message
  among the session's rows by the words. Now it also carries the row's `id` and
  `seq`:

    * the row is the one THIS request stored, also when another sender's row
      with the same words landed at the same time;
    * a resend whose turn was already stored names that row, not a newer one;
    * a row found by its key is named only when it holds this send's words and
      attachments;
    * a turn that runs without a stored row answers `accepted: true` alone, never
      another row's id.
  """
  use BarkparkWeb.ConnCase, async: false

  import ExUnit.CaptureLog

  @moduletag :requires_plugins

  alias Barkpark.Auth
  alias Barkpark.ChatHosts
  alias Barkpark.Repo
  alias Barkpark.StudioChat
  alias Barkpark.Tenancy
  alias BarkparkWeb.ChatUserTurn

  @dataset "production"
  @fixture Path.expand("../../support/fixtures/chat_host_go_capabilities.json", __DIR__)
  @metadata %{"origin" => "api"}

  setup do
    prev_demo = Application.get_env(:barkpark, :public_demo_studio)
    Application.put_env(:barkpark, :public_demo_studio, false)

    on_exit(fn ->
      reap_recorders()
      Application.put_env(:barkpark, :public_demo_studio, prev_demo)
    end)

    suffix = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "snr-#{suffix}", name: "SNR #{suffix}"})
    raw = "snr-member-#{suffix}"
    {:ok, _} = Auth.create_token(raw, "snr-member", @dataset, ["read", "write", "admin"], ws.id)

    %{sid: create_host_session!(raw, enroll_host!(ws, "go-host-#{suffix}")), raw: raw}
  end

  describe "the answer" do
    test "carries the id and seq of the stored row", %{sid: sid, raw: raw} do
      {:ok, _} = StudioChat.append_message(sid, %{role: "assistant", source_markdown: "hi"})

      body = send_message(raw, sid, "hello") |> json_response(202)

      assert [_, row] = StudioChat.list_messages(sid, :global)
      assert row.source_markdown == "hello"
      assert body == %{"accepted" => true, "id" => row.id, "seq" => row.seq}
    end

    test "names each sender's own row when several send at once", %{sid: sid, raw: raw} do
      answers =
        1..6
        |> Enum.map(fn n ->
          Task.async(fn ->
            {"sender #{n}", send_message(raw, sid, "sender #{n}") |> json_response(202)}
          end)
        end)
        |> Task.await_many(30_000)

      rows = Map.new(StudioChat.list_messages(sid, :global), &{&1.id, &1})
      assert map_size(rows) == 6

      for {words, body} <- answers do
        row = Map.fetch!(rows, body["id"])
        assert row.source_markdown == words
        assert row.seq == body["seq"]
      end
    end

    test "a resend of a stored turn names the first row, not a newer one",
         %{sid: sid, raw: raw} do
      first = send_message(raw, sid, "same words", "snr-key") |> json_response(202)
      other = send_message(raw, sid, "same words") |> json_response(202)
      assert other["id"] != first["id"]

      # The first request died before its answer was recorded, so the resend
      # reaches the controller instead of the stored answer.
      reopen_completed_claims!()

      assert send_message(raw, sid, "same words", "snr-key") |> json_response(202) == first
      assert length(StudioChat.list_messages(sid, :global)) == 2
    end

    test "a turn that runs without a stored row names no row", %{sid: sid, raw: raw} do
      {:ok, _} = StudioChat.append_message(sid, %{role: "user", source_markdown: "unsaved"})

      # The row cannot be stored and the lease cannot be ended: the host runs it.
      fail_inserts!("chat_messages", "NEW.role = 'user'")
      fail_inserts!("chat_execution_events", "true")

      capture_log(fn ->
        assert send_message(raw, sid, "unsaved") |> json_response(202) == %{"accepted" => true}
      end)
    end
  end

  # Another sender's row with the same words lands right after this one, before
  # `persist_sent/5` returns: the newest row is not this request's row.
  describe "persist_sent/5 when another row follows at once" do
    test "returns the row it stored", %{sid: sid} do
      append = fn session_id, attrs ->
        stored = StudioChat.append_message(session_id, attrs)
        append_other!(session_id, attrs)
        stored
      end

      assert_names_first_row(sid, append)
    end

    test "returns the row of an insert that committed and then raised", %{sid: sid} do
      append = fn session_id, attrs ->
        {:ok, _} = StudioChat.append_message(session_id, attrs)
        append_other!(session_id, attrs)
        raise DBConnection.ConnectionError, "ssl recv: closed (the reply to COMMIT was lost)"
      end

      capture_log(fn -> assert_names_first_row(sid, append) end)
    end
  end

  # After a failed insert `persist_sent/5` reads the row under the turn's key.
  # Only a row with this turn's words and attachments is this turn's row.
  describe "persist_sent/5 when the insert fails and the key already has a row" do
    test "names the row when words and attachments are the same", %{sid: sid} do
      for {words, metadata} <- [
            {"same", @metadata},
            {"same", with_attachment("a")},
            # Blank text, as an attachment-only turn has, is stored as NULL.
            {"", with_attachment("a")}
          ] do
        {key, row} = append_under_new_key!(sid, words, metadata)
        assert persist_failing(sid, words, metadata, key) == {:ok, %{id: row.id, seq: row.seq}}
      end
    end

    test "names no row when the words differ", %{sid: sid} do
      {key, _row} = append_under_new_key!(sid, "first words", @metadata)
      assert persist_failing(sid, "other words", @metadata, key) == {:ok, nil}
    end

    test "names no row when the attachments differ", %{sid: sid} do
      {key, _row} = append_under_new_key!(sid, "same", with_attachment("a"))
      assert persist_failing(sid, "same", with_attachment("b"), key) == {:ok, nil}
      assert persist_failing(sid, "same", @metadata, key) == {:ok, nil}
    end
  end

  defp with_attachment(char) do
    sha = String.duplicate(char, 64)

    pointer = %{
      "path" => "session/#{sha}",
      "media_type" => "image/png",
      "sha256" => sha,
      "byte_size" => 8
    }

    Map.put(@metadata, "attachments", [pointer])
  end

  defp append_under_new_key!(sid, words, metadata) do
    key = Ecto.UUID.generate()

    {:ok, row} =
      StudioChat.append_message(sid, %{
        role: "user",
        source_markdown: words,
        metadata: Map.put(metadata, "command_key", key)
      })

    {key, row}
  end

  defp persist_failing(sid, words, metadata, key) do
    append = fn _session_id, _attrs ->
      raise DBConnection.ConnectionError, "connection not available"
    end

    {result, _log} =
      with_log(fn ->
        ChatUserTurn.persist_sent(StudioChat.get_session(sid), words, metadata, key, append)
      end)

    result
  end

  defp assert_names_first_row(sid, append) do
    session = StudioChat.get_session(sid)
    key = Ecto.UUID.generate()

    result = ChatUserTurn.persist_sent(session, "same", @metadata, key, append)

    assert [mine, _other] = StudioChat.list_messages(sid, :global)
    assert mine.metadata["command_key"] == key
    assert result == {:ok, %{id: mine.id, seq: mine.seq}}
  end

  defp append_other!(session_id, attrs) do
    other = put_in(attrs, [:metadata, "command_key"], Ecto.UUID.generate())
    {:ok, _} = StudioChat.append_message(session_id, other)
  end

  # ── helpers ────────────────────────────────────────────────────────────────

  # Refuses the insert inside the test's sandbox transaction; the rollback at
  # the end of the test drops the trigger.
  defp fail_inserts!(table, condition) do
    name = "snr_fail_#{table}"

    Repo.query!("""
    CREATE FUNCTION #{name}() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      IF #{condition} THEN RAISE EXCEPTION 'injected store fault on #{table}'; END IF;
      RETURN NEW;
    END $$
    """)

    Repo.query!(
      "CREATE TRIGGER #{name} BEFORE INSERT ON #{table} FOR EACH ROW EXECUTE FUNCTION #{name}()"
    )
  end

  defp reopen_completed_claims! do
    Repo.query!("""
    UPDATE idempotency_keys
    SET state = 'pending', status_code = NULL, response_body = NULL,
        inserted_at = inserted_at - interval '1 hour'
    WHERE state = 'completed'
    """)
  end

  defp enroll_host!(ws, name) do
    {:ok, issued} =
      ChatHosts.issue_enrollment(ws.id, %{name: name, approved_roots: [System.tmp_dir!()]})

    caps = @fixture |> File.read!() |> Jason.decode!()

    {:ok, %{credential: credential}} =
      ChatHosts.enroll(issued.enrollment_token, %{"protocol_version" => 1, "capabilities" => caps})

    {:ok, host} = ChatHosts.authenticate(credential)
    {:ok, _} = ChatHosts.heartbeat(host, %{"protocol_version" => 1, "capabilities" => caps})
    issued.host.id
  end

  defp json_conn(raw) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{raw}")
    |> put_req_header("content-type", "application/json")
  end

  defp create_host_session!(raw, host_id) do
    json_conn(raw)
    |> post(
      "/v1/chat/sessions",
      Jason.encode!(%{
        provider: "claude",
        execution_target: "registered_host",
        execution_host_id: host_id
      })
    )
    |> json_response(201)
    |> Map.fetch!("id")
  end

  defp send_message(raw, sid, content, key \\ nil) do
    conn = json_conn(raw)
    conn = if key, do: put_req_header(conn, "idempotency-key", key), else: conn
    post(conn, "/v1/chat/sessions/#{sid}/messages", Jason.encode!(%{content: content}))
  end

  defp reap_recorders do
    if pid = Process.whereis(Barkpark.StudioChat.RuntimeSupervisor) do
      for {_, child, _, _} <- DynamicSupervisor.which_children(pid), is_pid(child) do
        DynamicSupervisor.terminate_child(pid, child)
      end
    end
  catch
    :exit, _ -> :ok
  end
end
