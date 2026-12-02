defmodule Barkpark.Webhooks.MediaEventSubscriptionTest do
  @moduledoc """
  A dataset webhook (a `webhooks` row) can subscribe to the media lifecycle
  events, and a metadata PATCH fires `media.updated` with the changed keys.

  Driven through the real doors (`POST /v1/media/:dataset/upload`,
  `PATCH /v1/media/:dataset/:id`). Every hook posts to one Bypass under its own
  path, so an absence arm (`refute_received`) names exactly the hook that must
  stay silent: a webhook of another dataset, a catch-all content webhook with
  empty `events`, and a webhook listing a different media event.
  """
  use BarkparkWeb.ConnCase, async: false

  # The media plugin's after-upload hook is what fires media.uploaded.
  @moduletag :requires_plugins

  alias Barkpark.Auth
  alias Barkpark.Media
  alias Barkpark.Media.Storage.MediaFile
  alias Barkpark.Repo
  alias Barkpark.Webhooks
  alias Barkpark.Webhooks.{Dispatcher, Webhook}

  @token "media-event-subscription-token"
  @secret "dataset-hook-secret"
  @hooks ~w(listed otherds catchall deleted config)

  setup do
    {:ok, _} = Auth.create_token(@token, "media-events", "test", ["read", "write", "admin"])

    prev = Application.get_env(:barkpark, :media_webhooks)
    bypass = Bypass.open()
    test = self()

    for hook <- @hooks do
      Bypass.stub(bypass, "POST", "/#{hook}", fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        [sig] = Plug.Conn.get_req_header(conn, "x-barkpark-signature")
        send(test, {:hit, hook, Jason.decode!(body), body, sig})
        Plug.Conn.resp(conn, 200, "")
      end)
    end

    on_exit(fn ->
      if prev,
        do: Application.put_env(:barkpark, :media_webhooks, prev),
        else: Application.delete_env(:barkpark, :media_webhooks)
    end)

    # The tenant a flat upload lands in, read from a real upload rather than
    # assumed: each hook is stamped with it, as a Studio-made hook would be.
    probe = Repo.get!(MediaFile, upload!())
    {:ok, bypass: bypass, scope: [workspace_id: probe.workspace_id]}
  end

  test "webhook events accept the media events and refuse an unknown one" do
    ok = Webhook.changeset(%Webhook{}, attrs("x", ["media.uploaded", "media.updated"]))
    assert ok.valid?

    refute Webhook.changeset(%Webhook{}, attrs("x", ["media.bogus"])).valid?
  end

  test "a webhook listing media.uploaded gets a signed delivery on upload; others get nothing",
       %{bypass: bypass, scope: scope} do
    hook!(bypass, scope, "listed", "production", ["media.uploaded"])
    hook!(bypass, scope, "otherds", "staging", ["media.uploaded"])
    hook!(bypass, scope, "catchall", "production", [])
    hook!(bypass, scope, "deleted", "production", ["media.deleted"])
    config_endpoint!(bypass, ["media.uploaded"])

    id = upload!()

    {payload, body, sig} = hit!("listed", "media.uploaded", id)
    assert payload["dataset"] == "production"
    assert_signed(body, sig, @secret)

    # Config endpoints keep working beside dataset webhooks.
    {_payload, body, sig} = hit!("config", "media.uploaded", id)
    assert_signed(body, sig, "config-secret")

    settle()
    refute_received {:hit, "otherds", _, _, _}
    refute_received {:hit, "catchall", _, _, _}
    refute_received {:hit, "deleted", _, _, _}
  end

  test "a PATCH of altText sends media.updated with the changed keys",
       %{bypass: bypass, scope: scope} do
    hook!(bypass, scope, "listed", "production", ["media.updated"])
    hook!(bypass, scope, "otherds", "staging", ["media.updated"])
    config_endpoint!(bypass, ["media.updated"])

    id = upload!()
    patch!(id, %{"altText" => "A grey cat"})

    {payload, body, sig} = hit!("listed", "media.updated", id)
    assert payload["changed_keys"] == ["altText"]
    assert_signed(body, sig, @secret)

    {payload, _body, _sig} = hit!("config", "media.updated", id)
    assert payload["changed_keys"] == ["altText"]

    # A second edit of the same file is its own event, not a duplicate.
    patch!(id, %{"altText" => "A black cat", "tags" => ["cat"]})
    {payload, _body, _sig} = hit!("listed", "media.updated", id)
    assert payload["changed_keys"] == ["altText", "tags"]

    # The same value again changes nothing, so nothing is sent.
    patch!(id, %{"altText" => "A black cat"})

    settle()
    refute_received {:hit, "listed", %{"event" => "media.updated"}, _, _}
    refute_received {:hit, "otherds", _, _, _}
  end

  # ── fixtures ──────────────────────────────────────────────────────────────

  defp attrs(path, events) do
    %{"name" => path, "url" => "https://hooks.example.test/#{path}", "events" => events}
  end

  defp hook!(bypass, scope, path, dataset, events) do
    {:ok, hook} =
      %{attrs(path, events) | "url" => "http://127.0.0.1:#{bypass.port}/#{path}"}
      |> Map.merge(%{"dataset" => dataset, "secret" => @secret})
      |> Webhooks.create_webhook(scope)

    hook
  end

  defp config_endpoint!(bypass, events) do
    Application.put_env(:barkpark, :media_webhooks,
      endpoints: [
        %{url: "http://127.0.0.1:#{bypass.port}/config", secret: "config-secret", events: events}
      ]
    )
  end

  defp upload! do
    tmp = Path.join(System.tmp_dir!(), "media-sub-#{System.unique_integer([:positive])}.png")
    File.write!(tmp, png(System.unique_integer([:positive])))
    upload = %Plug.Upload{path: tmp, filename: "cat.png", content_type: "image/png"}

    created =
      scoped_conn()
      |> put_req_header("authorization", "Bearer " <> @token)
      |> post("/v1/media/production/upload", %{"file" => upload})
      |> json_response(201)

    %{"id" => id, "path" => path} = created["result"]
    on_exit(fn -> File.rm(Path.join(Media.upload_dir(), path)) end)
    id
  end

  # A valid 1x1 RGB PNG whose one pixel is coloured from `n`: an upload of bytes
  # already stored answers with that asset and fires nothing, so each upload
  # here must be new bytes.
  defp png(n) do
    <<r, g, b>> = <<rem(n, 0x1000000)::24>>
    ihdr = <<1::32, 1::32, 8, 2, 0, 0, 0>>

    IO.iodata_to_binary([
      <<137, 80, 78, 71, 13, 10, 26, 10>>,
      png_chunk("IHDR", ihdr),
      png_chunk("IDAT", :zlib.compress(<<0, r, g, b>>)),
      png_chunk("IEND", "")
    ])
  end

  defp png_chunk(type, data),
    do: <<byte_size(data)::32>> <> type <> data <> <<:erlang.crc32(type <> data)::32>>

  defp patch!(id, body) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> @token)
    |> patch("/v1/media/production/#{id}", body)
    |> json_response(200)
  end

  # Wait for the delivery of `event` for this file at `path`, skipping any other
  # event the same hook may receive (an upload also fires media.processed).
  defp hit!(path, event, id) do
    receive do
      {:hit, ^path, %{"event" => ^event, "media_file_id" => ^id} = payload, body, sig} ->
        {payload, body, sig}
    after
      5_000 -> flunk("no #{event} delivered to /#{path} for media_file_id=#{id}")
    end
  end

  defp assert_signed(body, sig, secret) do
    ["t=" <> ts, v1] = String.split(sig, ",")
    assert v1 == Dispatcher.sign_payload(body, String.to_integer(ts), secret)
  end

  # Let every fan-out task finish before an absence arm reads the mailbox.
  defp settle do
    deadline = System.monotonic_time(:millisecond) + 5_000

    Stream.repeatedly(fn ->
      Process.sleep(50)

      Task.Supervisor.children(Barkpark.TaskSupervisor) ++
        Task.Supervisor.children(Barkpark.WebhookDeliverySupervisor)
    end)
    |> Enum.find(fn children ->
      children == [] or System.monotonic_time(:millisecond) >= deadline
    end)
  end
end
