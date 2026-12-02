defmodule Barkpark.Webhooks.MediaWebhooksTest do
  # Dataset webhooks subscribe to media events through the real upload and
  # PATCH routes; `async: false` shares the sandbox with the delivery tasks.
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures

  alias Barkpark.{Auth, Media, Repo, Webhooks}
  alias Barkpark.Webhooks.{Delivery, Dispatcher}

  @ds "media-hooks-ds"
  @png "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNgAAIAAAUAAeImBZsAAAAASUVORK5CYII="

  setup %{conn: conn} do
    prev = Application.get_env(:barkpark, :media_webhooks, [])
    on_exit(fn -> Application.put_env(:barkpark, :media_webhooks, prev) end)
    Application.put_env(:barkpark, :media_webhooks, endpoints: [])

    ws = create_workspace!("media-hooks-#{System.unique_integer([:positive])}")
    proj = create_project!(ws, "default")
    ensure_default_scope!()
    raw = "media-hooks-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(raw, "media hooks", @ds, ["read", "write"], ws.id)

    conn =
      conn
      |> put_req_header("authorization", "Bearer " <> raw)
      |> put_req_header("x-requested-with", "bp-media-picker")

    {:ok, conn: conn, ws: ws, base: "/w/#{ws.slug}/p/#{proj.slug}/v1/media/#{@ds}"}
  end

  test "a webhook listing media.uploaded gets a signed delivery; another dataset's gets nothing; config still does",
       %{conn: conn, ws: ws, base: base} do
    {hook, hook_seen} = receiver()
    {other, other_seen} = receiver()
    {catch_all, catch_all_seen} = receiver()
    {config, config_seen} = receiver()

    wh = webhook!(ws, @ds, hook, ["media.uploaded"], "hook-secret")
    webhook!(ws, "another-dataset", other, ["media.uploaded"], "other-secret")
    webhook!(ws, @ds, catch_all, [], "all-secret")

    cfg = %{url: url(config), secret: "cfg-secret", dataset: @ds, events: ["media.uploaded"]}
    Application.put_env(:barkpark, :media_webhooks, endpoints: [cfg])

    file_id = upload!(conn, base)

    assert [{headers, body}] = seen(hook_seen)
    assert %{"event" => "media.uploaded", "media_file_id" => ^file_id} = Jason.decode!(body)
    assert_signed(headers, body, "hook-secret")

    row = Repo.get_by!(Delivery, endpoint_id: wh.id, source_kind: "media")
    assert row.status == "ok"
    refute Map.has_key?(row.payload_snapshot, "secret")

    assert seen(other_seen) == []
    # An empty `events` means every DOCUMENT event, never a media one.
    assert media_events(catch_all_seen) == []

    assert [{cfg_headers, cfg_body}] = seen(config_seen)
    assert Jason.decode!(cfg_body)["event"] == "media.uploaded"
    assert_signed(cfg_headers, cfg_body, "cfg-secret")
  end

  test "a PATCH of altText sends media.updated with the changed keys to the webhooks that list it",
       %{conn: conn, ws: ws, base: base} do
    {hook, hook_seen} = receiver()
    {upload_only, upload_only_seen} = receiver()
    webhook!(ws, @ds, hook, ["media.updated"], "hook-secret")
    webhook!(ws, @ds, upload_only, ["media.uploaded"], "upload-secret")

    file_id = upload!(conn, base)
    assert patch(conn, "#{base}/#{file_id}", %{"altText" => "a red square"}).status == 200
    settle()

    assert [{headers, body}] = seen(hook_seen)
    payload = Jason.decode!(body)
    assert payload["event"] == "media.updated"
    assert payload["media_file_id"] == file_id
    assert payload["changed"] == ["altText"]
    assert_signed(headers, body, "hook-secret")
    assert media_events(upload_only_seen) == ["media.uploaded"]

    # The same value again changes nothing, so nothing more is sent.
    patch(conn, "#{base}/#{file_id}", %{"altText" => "a red square"})
    settle()
    assert length(seen(hook_seen)) == 1
  end

  defp receiver do
    bypass = Bypass.open()
    {:ok, agent} = Agent.start_link(fn -> [] end)

    Bypass.stub(bypass, "POST", "/hook", fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      Agent.update(agent, &[{Map.new(conn.req_headers), body} | &1])
      Plug.Conn.resp(conn, 200, "")
    end)

    {bypass, agent}
  end

  defp seen(agent), do: agent |> Agent.get(& &1) |> Enum.reverse()

  defp media_events(agent) do
    for {_h, body} <- seen(agent),
        event = Jason.decode!(body)["event"],
        is_binary(event) and String.starts_with?(event, "media."),
        do: event
  end

  defp url(bypass), do: "http://127.0.0.1:#{bypass.port}/hook"

  defp webhook!(ws, dataset, bypass, events, secret) do
    attrs = %{"name" => "m", "url" => url(bypass), "dataset" => dataset, "events" => events}
    {:ok, wh} = Webhooks.create_webhook(Map.put(attrs, "secret", secret), workspace_id: ws.id)
    wh
  end

  defp assert_signed(headers, body, secret) do
    ts = String.to_integer(headers["x-barkpark-timestamp"])
    assert Dispatcher.verify_signature(body, ts, headers["x-barkpark-signature"], [secret])
  end

  defp upload!(conn, base) do
    path = Path.join(System.tmp_dir!(), "media-hooks-#{System.unique_integer([:positive])}.png")
    File.write!(path, Base.decode64!(@png))
    upload = %Plug.Upload{path: path, filename: "pixel.png", content_type: "image/png"}
    resp = post(conn, "#{base}/upload", %{"file" => upload})
    assert resp.status in [200, 201], resp.resp_body
    file_id = Jason.decode!(resp.resp_body)["result"]["id"]

    on_exit(fn ->
      with {:ok, file} <- Media.get_file(file_id, []),
           do: File.rm(Path.join(Media.upload_dir(), file.path))
    end)

    settle()
    file_id
  end

  # Deliveries run under WebhookDeliverySupervisor inside a TaskSupervisor task.
  defp settle(tries \\ 250) do
    busy =
      Task.Supervisor.children(Barkpark.TaskSupervisor) ++
        Task.Supervisor.children(Barkpark.WebhookDeliverySupervisor)

    if busy != [] and tries > 0 do
      Process.sleep(20)
      settle(tries - 1)
    end
  end
end
