defmodule Barkpark.Webhooks.MediaWebhooksTest do
  @moduledoc """
  A dataset webhook can LIST media events: an upload and a metadata PATCH
  through the real scoped routes reach it, signed with its own secret. A
  webhook of another dataset, and a catch-all webhook (empty `events`), get no
  media event, and the `:media_webhooks` config endpoints still get theirs.

  Outbound POSTs go through the `:webhook_http_adapter` seam to a recorder, so
  no socket is opened. `async: false` shares the sandbox with the delivery tasks.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures

  alias Barkpark.{Auth, Media, Repo, Webhooks}
  alias Barkpark.Webhooks.{Delivery, Dispatcher, PayloadRebuild, Webhook}

  @ds "media-hooks-ds"
  @png_b64 "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNgAAIAAAUAAeImBZsAAAAASUVORK5CYII="

  @saved_env [:webhook_http_adapter, :media_webhooks]

  defmodule RecordingHTTP do
    def post(url, body, headers) do
      pid = Application.get_env(:barkpark, :media_hooks_test_pid)
      if pid, do: send(pid, {:hook_post, url, body, Map.new(headers)})
      {:ok, 200}
    end
  end

  setup %{conn: conn} do
    prev = Map.new(@saved_env, &{&1, Application.fetch_env(:barkpark, &1)})

    on_exit(fn ->
      Application.delete_env(:barkpark, :media_hooks_test_pid)

      for {key, value} <- prev do
        case value do
          {:ok, v} -> Application.put_env(:barkpark, key, v)
          :error -> Application.delete_env(:barkpark, key)
        end
      end
    end)

    Application.put_env(:barkpark, :webhook_http_adapter, RecordingHTTP)
    Application.put_env(:barkpark, :media_hooks_test_pid, self())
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

  # Plugins-off: the media plugin's upload hook dispatches media.uploaded
  @tag :requires_plugins
  test "a webhook listing media.uploaded gets a signed delivery; another dataset's gets nothing; config still does",
       %{conn: conn, ws: ws, base: base} do
    hook = webhook!(ws, @ds, "http://hook.test/m", ["media.uploaded"], "hook-secret")
    webhook!(ws, "another-dataset", "http://other.test/m", ["media.uploaded"], "other-secret")
    webhook!(ws, @ds, "http://all.test/m", [], "all-secret")

    Application.put_env(:barkpark, :media_webhooks,
      endpoints: [
        %{
          url: "http://config.test/m",
          secret: "cfg-secret",
          dataset: @ds,
          events: ["media.uploaded"]
        }
      ]
    )

    file_id = upload!(conn, base)

    assert [{headers, body}] = posts("http://hook.test/m")
    assert %{"event" => "media.uploaded", "media_file_id" => ^file_id} = Jason.decode!(body)
    assert signed?(headers, body, "hook-secret")
    refute signed?(headers, body, "cfg-secret")

    row = Repo.get_by!(Delivery, endpoint_id: hook.id, source_kind: "media")
    assert row.status == "ok"
    refute Map.has_key?(row.payload_snapshot, "secret")

    # A retry re-signs with the LIVE webhook row, never a snapshotted secret.
    assert {:ok, %Webhook{id: id}, ^body} = PayloadRebuild.rebuild(row)
    assert id == hook.id

    assert posts("http://other.test/m") == []
    # An empty `events` means every DOCUMENT event, never a media one.
    assert media_events("http://all.test/m") == []

    assert [{cfg_headers, cfg_body}] = posts("http://config.test/m")
    assert %{"event" => "media.uploaded", "media_file_id" => ^file_id} = Jason.decode!(cfg_body)
    assert signed?(cfg_headers, cfg_body, "cfg-secret")
  end

  # Plugins-off: the media plugin's upload hook dispatches media.uploaded
  @tag :requires_plugins
  test "a PATCH of altText sends media.updated with the changed keys to the webhooks that list it",
       %{conn: conn, ws: ws, base: base} do
    webhook!(ws, @ds, "http://updated.test/m", ["media.updated"], "upd-secret")
    webhook!(ws, @ds, "http://uploaded.test/m", ["media.uploaded"], "up-secret")
    webhook!(ws, "another-dataset", "http://other.test/m", ["media.updated"], "other-secret")

    file_id = upload!(conn, base)
    assert media_events("http://uploaded.test/m") == ["media.uploaded"]
    assert posts("http://updated.test/m") == []

    assert patch(conn, "#{base}/#{file_id}", %{"altText" => "a red square"}).status == 200
    settle()

    assert [{headers, body}] = posts("http://updated.test/m")
    payload = Jason.decode!(body)
    assert payload["event"] == "media.updated"
    assert payload["media_file_id"] == file_id
    assert payload["changed"] == ["altText"]
    assert signed?(headers, body, "upd-secret")
    assert posts("http://uploaded.test/m") == []
    assert posts("http://other.test/m") == []

    # The same value again changes nothing, so nothing is sent.
    assert patch(conn, "#{base}/#{file_id}", %{"altText" => "a red square"}).status == 200
    settle()
    assert posts("http://updated.test/m") == []

    # Each edit is its own event: a second change is not deduplicated away.
    assert patch(conn, "#{base}/#{file_id}", %{"caption" => "new caption"}).status == 200
    settle()
    assert [{_headers, body}] = posts("http://updated.test/m")
    assert Jason.decode!(body)["changed"] == ["caption"]
  end

  test "a webhook may list the media events; an unknown event is still refused" do
    valid = ~w(media.uploaded media.processed media.processing_failed media.updated media.deleted)
    attrs = %{"name" => "m", "url" => "https://ok.example", "events" => valid}
    assert Webhook.changeset(%Webhook{}, attrs).valid?
    refute Webhook.changeset(%Webhook{}, %{attrs | "events" => ["media.renamed"]}).valid?
  end

  defp webhook!(ws, dataset, url, events, secret) do
    attrs = %{
      "name" => "m",
      "url" => url,
      "dataset" => dataset,
      "events" => events,
      "secret" => secret
    }

    {:ok, wh} = Webhooks.create_webhook(attrs, workspace_id: ws.id)
    wh
  end

  # Drain every POST recorded for `url` so far, oldest first.
  defp posts(url, acc \\ []) do
    receive do
      {:hook_post, ^url, body, headers} -> posts(url, [{headers, body} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp media_events(url) do
    for {_headers, body} <- posts(url),
        event = Jason.decode!(body)["event"],
        is_binary(event) and String.starts_with?(event, "media."),
        do: event
  end

  defp signed?(headers, body, secret) do
    ts = String.to_integer(headers["x-barkpark-timestamp"])
    Dispatcher.verify_signature(body, ts, headers["x-barkpark-signature"], [secret])
  end

  defp upload!(conn, base) do
    path = Path.join(System.tmp_dir!(), "media-hooks-#{System.unique_integer([:positive])}.png")
    File.write!(path, Base.decode64!(@png_b64))
    upload = %Plug.Upload{path: path, filename: "pixel.png", content_type: "image/png"}

    resp = post(conn, "#{base}/upload", %{"file" => upload})
    assert resp.status in [200, 201], resp.resp_body
    file_id = Jason.decode!(resp.resp_body)["result"]["id"]

    on_exit(fn ->
      case Media.get_file(file_id, []) do
        {:ok, file} -> File.rm(Path.join(Media.upload_dir(), file.path))
        _ -> :ok
      end
    end)

    settle()
    file_id
  end

  # Deliveries run under WebhookDeliverySupervisor inside a TaskSupervisor task;
  # wait until both are idle so an absent POST means none was sent.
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
