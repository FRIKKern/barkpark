defmodule BarkparkWeb.ListenPreviousRevisionTest do
  @moduledoc """
  `listen(…, {includePreviousRevision: true})`: `previous` at `previousRev`, and
  `resultRev`, `timestamp`, `visibility` on every event. The stream runs in a
  Task; `:retire` ends it and the test reads every frame it wrote.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tenancy}
  alias BarkparkWeb.ListenController

  @dataset "listen_prev_ds"

  setup do
    {:ok, ws} = Tenancy.create_workspace(%{slug: "listen-prev", name: "Listen previous"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "site", name: "Site"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    fields = [
      %{"name" => "title", "type" => "string"},
      %{"name" => "secret", "type" => "string", "private" => true}
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "post", "title" => "post", "visibility" => "public", "fields" => fields},
        @dataset,
        scope
      )

    put!(scope, "post", "p1", %{"title" => "One", "secret" => "s1"})

    token = "listen-prev-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(token, "listen prev", @dataset, ["read", "write"], ws.id)
    %{token: token, scope: scope, ws: ws}
  end

  defp put!(scope, type, id, fields) do
    {:ok, _} = Content.upsert_document(type, Map.merge(%{"_id" => id}, fields), @dataset, scope)
  end

  defp stream(token, query, during) do
    task =
      Task.async(fn ->
        scoped_conn()
        |> put_req_header("authorization", "Bearer " <> token)
        |> put_req_header("accept", "text/event-stream")
        |> get("/w/listen-prev/p/site/v2025-02-19/data/listen/#{@dataset}", query)
      end)

    Process.sleep(300)
    during.()
    Process.sleep(300)
    send(task.pid, :retire)
    conn = Task.await(task, 5_000)

    conn.resp_body
    |> String.split("\n\n", trim: true)
    |> Enum.filter(&String.contains?(&1, "event: mutation"))
    |> Enum.map(fn block ->
      [_, data] = Regex.run(~r/^data: (.*)$/m, block)
      Jason.decode!(data)
    end)
  end

  @flag %{"includePreviousRevision" => "true"}

  test "an update carries previous at previousRev; a create carries previous null", %{
    token: t,
    scope: scope
  } do
    [update, create] =
      stream(t, @flag, fn ->
        put!(scope, "post", "p1", %{"title" => "One, edited"})
        put!(scope, "post", "p9", %{"title" => "Nine"})
      end)

    assert update["documentId"] == "drafts.p1"
    assert is_binary(update["previousRev"])
    assert update["previous"]["_rev"] == update["previousRev"]
    assert update["previous"]["title"] == "One"
    assert update["result"]["title"] == "One, edited"

    assert {create["documentId"], create["previousRev"]} == {"drafts.p9", nil}
    assert Map.has_key?(create, "previous") and create["previous"] == nil

    for e <- [update, create] do
      assert e["resultRev"] == e["rev"]
      assert e["visibility"] == "query"
      assert {:ok, _, 0} = DateTime.from_iso8601(e["timestamp"])
    end
  end

  test "without the flag every event has resultRev, timestamp and visibility, and no previous",
       %{token: t, scope: scope} do
    [e] = stream(t, %{}, fn -> put!(scope, "post", "p1", %{"title" => "Plain"}) end)

    refute Map.has_key?(e, "previous")
    assert e["resultRev"] == e["rev"]
    assert e["visibility"] == "query"
    assert is_binary(e["timestamp"])
  end

  test "a field the caller may not read is redacted in previous as in result", %{
    scope: scope,
    ws: ws
  } do
    reader = "listen-prev-read-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(reader, "reader", @dataset, ["read"], ws.id)

    [e] =
      stream(reader, @flag, fn ->
        put!(scope, "post", "p1", %{"title" => "R", "secret" => "s2"})
      end)

    assert e["previous"]["title"] == "One"
    refute Map.has_key?(e["result"], "secret")
    refute Map.has_key?(e["previous"], "secret")

    # The control: an admin reads the field in both.
    admin = "listen-prev-admin-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(admin, "admin", @dataset, ["read", "write", "admin"], ws.id)

    [a] =
      stream(admin, @flag, fn ->
        put!(scope, "post", "p1", %{"title" => "A", "secret" => "s3"})
      end)

    assert {a["previous"]["secret"], a["result"]["secret"]} == {"s2", "s3"}
  end

  test "the Last-Event-ID replay gives the live leg's frame", %{token: t, scope: scope} do
    [live] = stream(t, @flag, fn -> put!(scope, "post", "p1", %{"title" => "Live"}) end)

    replayed =
      stream(t, Map.put(@flag, "lastEventId", "#{live["eventId"] - 1}"), fn -> :ok end)
      |> Enum.find(&(&1["eventId"] == live["eventId"]))

    assert replayed == live
    assert live["previous"]["title"] == "One"
  end

  test "an event the filter drops reads no revision; one it sends reads one", %{
    token: t,
    scope: scope
  } do
    {[], dropped_reads} =
      revision_reads(fn ->
        stream(t, Map.put(@flag, "types", "author"), fn ->
          put!(scope, "post", "p1", %{"title" => "Dropped"})
        end)
      end)

    assert dropped_reads == 0

    {[sent], sent_reads} =
      revision_reads(fn ->
        stream(t, Map.put(@flag, "types", "post"), fn ->
          put!(scope, "post", "p1", %{"title" => "Sent"})
        end)
      end)

    assert sent["previous"]["title"] == "Dropped"
    assert sent_reads >= 1
  end

  test "a previous over the size cap is sent as null", %{token: t, scope: scope} do
    old = Application.get_env(:barkpark, ListenController)

    Application.put_env(
      :barkpark,
      ListenController,
      Keyword.put(old || [], :previous_max_bytes, 10)
    )

    on_exit(fn ->
      if old,
        do: Application.put_env(:barkpark, ListenController, old),
        else: Application.delete_env(:barkpark, ListenController)
    end)

    [e] = stream(t, @flag, fn -> put!(scope, "post", "p1", %{"title" => "Big"}) end)

    assert is_binary(e["previousRev"])
    assert Map.has_key?(e, "previous") and e["previous"] == nil
  end

  @mendoza %{"effectFormat" => "mendoza"}

  # A whole-value Mendoza patch: opcode 0 (`Value`) outputs its operand.
  defp mendoza_apply([0, value], _doc), do: value

  test "effectFormat=mendoza: apply turns previous into result, revert gives previous back", %{
    token: t,
    scope: scope
  } do
    [update, create] =
      stream(t, Map.merge(@mendoza, @flag), fn ->
        put!(scope, "post", "p1", %{"title" => "One, edited"})
        put!(scope, "post", "p9", %{"title" => "Nine"})
      end)

    assert %{"apply" => apply, "revert" => revert} = update["effects"]
    assert update["previous"]["title"] == "One"
    assert mendoza_apply(apply, update["previous"]) == update["result"]
    assert mendoza_apply(revert, update["result"]) == update["previous"]

    assert create["effects"] == %{"apply" => [0, create["result"]], "revert" => [0, nil]}
  end

  test "effectFormat=mendoza without includePreviousRevision reads previous for revert only",
       %{token: t, scope: scope} do
    [e] = stream(t, @mendoza, fn -> put!(scope, "post", "p1", %{"title" => "Alone"}) end)

    refute Map.has_key?(e, "previous")
    assert [0, %{"title" => "One"} = previous] = e["effects"]["revert"]
    assert previous["_rev"] == e["previousRev"]
    assert e["effects"]["apply"] == [0, e["result"]]
  end

  test "without effectFormat no event has effects; another effectFormat is 400", %{
    token: t,
    scope: scope
  } do
    [e] = stream(t, @flag, fn -> put!(scope, "post", "p1", %{"title" => "Plain"}) end)
    refute Map.has_key?(e, "effects")

    conn =
      scoped_conn()
      |> put_req_header("authorization", "Bearer " <> t)
      |> get("/w/listen-prev/p/site/v2025-02-19/data/listen/#{@dataset}", %{
        "effectFormat" => "x"
      })

    assert conn.status == 400
  end

  test "effects are null when previous is over the size cap", %{token: t, scope: scope} do
    old = Application.get_env(:barkpark, ListenController)

    Application.put_env(
      :barkpark,
      ListenController,
      Keyword.put(old || [], :previous_max_bytes, 10)
    )

    on_exit(fn ->
      if old,
        do: Application.put_env(:barkpark, ListenController, old),
        else: Application.delete_env(:barkpark, ListenController)
    end)

    [e] = stream(t, @mendoza, fn -> put!(scope, "post", "p1", %{"title" => "Big"}) end)

    assert is_binary(e["previousRev"])
    assert Map.has_key?(e, "effects") and e["effects"] == nil
  end

  # Counts `revisions` reads from the stream's process only: the Task's
  # `$callers` names this test, and the writes run in the test process itself.
  defp revision_reads(fun) do
    {:ok, counter} = Agent.start_link(fn -> 0 end)
    test_pid = self()
    handler_id = {__MODULE__, make_ref()}

    :telemetry.attach(
      handler_id,
      [:barkpark, :repo, :query],
      fn _event, _measurements, meta, _config ->
        if Map.get(meta, :source) == "revisions" and self() != test_pid and
             test_pid in (Process.get(:"$callers") || []) and
             String.starts_with?(Map.get(meta, :query, ""), "SELECT") do
          Agent.update(counter, &(&1 + 1))
        end
      end,
      nil
    )

    try do
      result = fun.()
      {result, Agent.get(counter, & &1)}
    after
      :telemetry.detach(handler_id)
      Agent.stop(counter)
    end
  end
end
