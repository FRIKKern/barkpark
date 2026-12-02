defmodule Barkpark.Webhooks.MediaWebhookSubscriptionTest do
  @moduledoc """
  A dataset webhook made in the Studio or through the API can subscribe to the
  media lifecycle events, and editing an asset's metadata sends `media.updated`.

  Every arm that proves a delivery is paired with a webhook that must get
  nothing: one in another dataset, one with an empty `events` (every DOCUMENT
  event, never a media one) and one listing a different media event. Config
  endpoints under `:media_webhooks` keep getting their events beside them.

  `async: false`: delivery fans out through `Task.Supervisor` onto real HTTP
  receivers (one Bypass each), and `:media_webhooks` is application-global.
  """

  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query

  alias Barkpark.Auth
  alias Barkpark.Media
  alias Barkpark.Media.Delivery.Events
  alias Barkpark.Media.Storage.MediaFile
  alias Barkpark.Repo
  alias Barkpark.Webhooks
  alias Barkpark.Webhooks.{Delivery, Dispatcher, PayloadRebuild, Webhook}

  @admin "media-webhook-subscription-admin"
  @secret "media-hook-secret"
  @dataset "production"

  # 1x1 transparent PNG (mirrors media_deleted_webhook_witness_test.exs).
  @png_b64 "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNgAAIAAAUAAeImBZsAAAAASUVORK5CYII="

  setup do
    prev = Application.get_env(:barkpark, :media_webhooks)
    Application.delete_env(:barkpark, :media_webhooks)

    on_exit(fn ->
      if prev,
        do: Application.put_env(:barkpark, :media_webhooks, prev),
        else: Application.delete_env(:barkpark, :media_webhooks)
    end)

    :ok
  end

  test "a webhook listing media.uploaded gets a signed delivery; other datasets, all-events hooks and other media events get nothing; config endpoints still get theirs" do
    hook = webhook!(%{"url" => receiver(:subscribed), "events" => ["media.uploaded"]})

    webhook!(%{
      "url" => receiver(:other_dataset),
      "dataset" => "staging",
      "events" => ["media.uploaded"]
    })

    webhook!(%{"url" => receiver(:all_events), "events" => []})
    webhook!(%{"url" => receiver(:processed_only), "events" => ["media.processed"]})

    Application.put_env(:barkpark, :media_webhooks,
      endpoints: [%{url: receiver(:config), secret: "config-secret", events: ["media.uploaded"]}]
    )

    file = media_file()
    Events.dispatch(@dataset, "media.uploaded", file, nil)

    {body, headers} = delivery!(:subscribed, file, "media.uploaded")
    assert signed_with?(body, headers, @secret)

    {config_body, config_headers} = delivery!(:config, file, "media.uploaded")
    assert signed_with?(config_body, config_headers, "config-secret")

    drain_tasks()
    refute_received {:hook, :other_dataset, _, _, _}
    refute_received {:hook, :all_events, _, _, _}
    refute_received {:hook, :processed_only, _, _, _}

    # The webhook's row names its endpoint and keeps the secret OUT of the
    # snapshot: a retry signs with the live webhook row instead.
    row =
      Repo.one!(from d in Delivery, where: d.source_kind == "media" and d.endpoint_id == ^hook.id)

    assert row.status == "ok"
    refute Map.has_key?(row.payload_snapshot, "secret")
  end

  test "a resumed webhook media delivery signs with the live row and stops once a person disabled it" do
    hook = webhook!(%{"url" => "https://hooks.example.test/media", "events" => ["media.updated"]})
    snapshot = %{"url" => hook.url, "body" => ~s({"event":"media.updated"})}

    assert {:ok, row} = Webhooks.create_media_delivery(snapshot, hook.id)
    assert {:ok, %Webhook{id: id, secret: @secret}, _body} = PayloadRebuild.rebuild(row)
    assert id == hook.id

    {:ok, _} = Webhooks.update_webhook(hook, %{"active" => false})
    assert {:disabled, _reason} = PayloadRebuild.rebuild(row)
  end

  test "two edits of one file are two media.updated deliveries, not a repeat" do
    file = media_file()

    snapshot = fn ->
      payload =
        Events.build_payload("media.updated", @dataset, file, nil, %{changed: ["altText"]})

      %{"url" => "https://hooks.example.test/media", "body" => Jason.encode!(payload)}
    end

    first = snapshot.()
    second = snapshot.()

    assert Jason.decode!(first["body"])["changed"] == ["altText"]
    refute Webhooks.media_dedupe_key(first) == Webhooks.media_dedupe_key(second)
    assert {:ok, _} = Webhooks.create_media_delivery(first)
    assert {:ok, _} = Webhooks.create_media_delivery(second)
  end

  # Plugins-off: the media plugin fires media.uploaded and backs the /v1/media doors.
  @tag :requires_plugins
  test "an upload reaches a webhook listing media.uploaded, and a PATCH of altText sends media.updated with the changed keys" do
    {:ok, _} = Auth.create_token(@admin, "media-webhook-sub", "test", ["read", "write", "admin"])

    # The first upload only reads the scope the upload door stamps, so the
    # webhooks below sit in the same tenant as the file under test.
    scope = MediaFile.scope_opts(upload!())
    drain_tasks()

    events = ["media.uploaded", "media.updated"]
    webhook!(%{"url" => receiver(:subscribed), "events" => events}, scope)

    webhook!(
      %{"url" => receiver(:other_dataset), "dataset" => "staging", "events" => events},
      scope
    )

    file = upload!()
    {body, headers} = delivery!(:subscribed, file, "media.uploaded")
    assert signed_with?(body, headers, @secret)

    admin(scoped_conn())
    |> patch("/v1/media/#{@dataset}/#{file.id}", %{"altText" => "A grey cat"})
    |> json_response(200)

    {body, headers} = delivery!(:subscribed, file, "media.updated")
    payload = Jason.decode!(body)
    assert payload["changed"] == ["altText"]
    assert is_binary(payload["update_id"])
    assert signed_with?(body, headers, @secret)

    drain_tasks()
    refute_received {:hook, :other_dataset, _, _, _}
  end

  # ── helpers ────────────────────────────────────────────────────────────────

  defp webhook!(attrs, opts \\ []) do
    base = %{"name" => "media hook", "secret" => @secret, "dataset" => @dataset}
    {:ok, webhook} = Webhooks.create_webhook(Map.merge(base, attrs), opts)
    webhook
  end

  # One Bypass per receiver, so "got nothing" is a fact about that endpoint.
  defp receiver(name) do
    bypass = Bypass.open()
    test = self()

    Bypass.stub(bypass, "POST", "/hook", fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:hook, name, Jason.decode!(body), body, conn.req_headers})
      Plug.Conn.resp(conn, 200, "")
    end)

    "http://127.0.0.1:#{bypass.port}/hook"
  end

  defp delivery!(name, %{id: id}, event) do
    receive do
      {:hook, ^name, %{"media_file_id" => ^id, "event" => ^event}, body, headers} ->
        {body, headers}
    after
      5_000 -> flunk("no #{event} delivered to #{name} for media_file_id=#{id}")
    end
  end

  defp signed_with?(body, headers, secret) do
    {_, signature} = List.keyfind(headers, "x-barkpark-signature", 0)
    {_, timestamp} = List.keyfind(headers, "x-barkpark-timestamp", 0)
    Dispatcher.verify_signature(body, String.to_integer(timestamp), signature, [secret])
  end

  defp admin(conn), do: put_req_header(conn, "authorization", "Bearer " <> @admin)

  defp upload! do
    tmp = Path.join(System.tmp_dir!(), "media-hook-#{System.unique_integer([:positive])}.png")
    File.write!(tmp, Base.decode64!(@png_b64))
    upload = %Plug.Upload{path: tmp, filename: "cat.png", content_type: "image/png"}

    created =
      admin(scoped_conn())
      |> post("/v1/media/#{@dataset}/upload", %{"file" => upload})
      |> json_response(201)

    file = Repo.get!(MediaFile, created["result"]["id"])
    # The sandbox rolls the row back; the BYTES on disk outlive the test.
    on_exit(fn -> File.rm(Path.join(Media.upload_dir(), file.path)) end)
    file
  end

  defp media_file do
    %MediaFile{
      id: Ecto.UUID.generate(),
      dataset: @dataset,
      path: "2026/05/a.png",
      mime_type: "image/png",
      filename: "a.png",
      original_name: "a.png"
    }
  end

  # First attempts run under Barkpark.WebhookDeliverySupervisor, wrapped by an
  # outer Task on Barkpark.TaskSupervisor: wait for both to empty, so every
  # POST that is going to happen has happened before a refute.
  defp drain_tasks(deadline \\ System.monotonic_time(:millisecond) + 5_000) do
    children =
      Task.Supervisor.children(Barkpark.TaskSupervisor) ++
        Task.Supervisor.children(Barkpark.WebhookDeliverySupervisor)

    if children != [] and System.monotonic_time(:millisecond) < deadline do
      Process.sleep(20)
      drain_tasks(deadline)
    else
      :ok
    end
  end
end
