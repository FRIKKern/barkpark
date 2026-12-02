defmodule Barkpark.Media.Delivery.Events do
  @moduledoc """
  Outbound webhooks for the media lifecycle (`media.uploaded`, `media.processed`,
  `media.processing_failed`, `media.deleted`, `media.updated`).

  Two kinds of endpoint get them: the config endpoints under
  `:media_webhooks, :endpoints`, and the dataset's content webhooks that list
  the event by name in `events` (`Webhooks.media_webhooks_for/3`, the same
  tenant envelope as document fan-out). A webhook endpoint is signed with its
  own live secret and its delivery row carries its `endpoint_id`.

  ## Converged onto the shared durable-row retry machinery

  A media delivery is NOT retried by an in-task `Process.sleep` anymore. Each
  configured endpoint gets a durable `webhook_deliveries` row (`source_kind:
  "media"`) whose `payload_snapshot` carries the url/secret/body, and the FIRST
  attempt runs through `Dispatcher.deliver_media/3` — the SAME state machine as
  document webhooks. On a retryable failure the dispatcher SCHEDULES the next
  attempt (`RetryWorker`) and RETURNS, freeing the bounded
  `WebhookDeliverySupervisor` slot instead of parking it in a backoff sleep (the
  old head-of-line-blocking twin). A crashed / BEAM-restarted attempt is recovered
  by the `StuckDeliverySweeper`, which rebuilds the media payload FROM the snapshot
  (media's source event is gone by design — `media.deleted` passes the file struct
  at delete time, nothing persists it). Media therefore inherits the SAME retry
  policy as document webhooks (`:webhook_retry_delays_ms` / `:webhook_max_attempts`)
  and the SAME lifecycle (`pending → ok / failed_giveup`).
  """

  require Logger
  alias Barkpark.Media.Delivery.Cdn
  alias Barkpark.Tenancy
  alias Barkpark.Webhooks
  alias Barkpark.Webhooks.{Dispatcher, Webhook}

  @doc """
  Dispatch a media lifecycle event to configured webhook endpoints.

  `override` is the where-used OVERRIDE WITNESS (task-303e3b171435d767) on a
  forced `media.deleted`, `%{changed: keys}` on `media.updated`, and `nil`
  otherwise. See `build_payload/5`.
  """
  @spec dispatch(String.t(), String.t(), struct(), struct() | nil, map() | nil) :: :ok
  def dispatch(dataset, event, file, doc \\ nil, override \\ nil)
      when is_binary(dataset) and is_binary(event) do
    body = Jason.encode!(build_payload(event, dataset, file, doc, override))

    # Bounded fan-out: one outer supervised Task keeps the caller non-blocking;
    # inside it, async_stream_nolink on the dedicated WebhookDeliverySupervisor
    # runs at most `delivery_concurrency()` FIRST attempts at once and
    # BACKPRESSURES beyond that (queues, never drops). Each first attempt persists
    # a durable row and (on a retryable failure) SCHEDULES its retry off-slot, so
    # the pool is never saturated by sleeping tasks under a retry storm.
    endpoints = endpoints(dataset, event, file)

    Task.Supervisor.start_child(Barkpark.TaskSupervisor, fn ->
      Barkpark.WebhookDeliverySupervisor
      |> Task.Supervisor.async_stream_nolink(
        endpoints,
        fn endpoint ->
          deliver(endpoint, body)
        end,
        max_concurrency: delivery_concurrency(),
        timeout: :infinity,
        ordered: false
      )
      |> Stream.run()
    end)

    :ok
  end

  defp delivery_concurrency do
    Application.get_env(:barkpark, :webhook_delivery_concurrency, 100)
  end

  @doc """
  Build webhook payload map.

  `override` carries the where-used census the DOOR computed before it called
  `Media.delete_file/2` on a `?force=true` delete (`WhereUsed.witness_forced_delete/2`
  returns `%{forced: true, referencedByCount: n}`). It is threaded down rather
  than re-derived: the census is a PRE-delete fact, and a scan run from here —
  after the row and its asset doc are gone — would answer a different question.

  Absent it, the payload is byte-for-byte what it has always been. The webhook
  serves a consumer that was not present for the request and cannot read the
  box's logs (a link-graph rebuilder, a reindexer, a downstream cache), so a
  contested delete used to be indistinguishable from an uncontested one.
  """
  @spec build_payload(String.t(), String.t(), struct(), struct() | nil, map() | nil) :: map()
  def build_payload(event, dataset, file, doc, override \\ nil) do
    # Scope the sync-tags to the file's workspace/project so tenancy-correct
    # cache revalidation fires (mirrors dispatcher.ex build_payload). The legacy
    # `bp:ds:*` tags are retained for back-compat. resolve_scope_slugs handles
    # nil ids without a DB hit, falling back to the "default" slug.
    {ws_slug, project_slug} = Tenancy.resolve_scope_slugs(file.workspace_id, file.project_id)
    scoped = "bp:ws:#{ws_slug}:p:#{project_slug}:ds:#{dataset}"

    %{
      event: event,
      dataset: dataset,
      media_file_id: file.id,
      asset_doc_id: doc && doc.doc_id,
      mime_type: file.mime_type,
      filename: file.filename,
      original_name: file.original_name,
      paths: Cdn.invalidation_paths(file),
      cdn_urls: Cdn.url_map(file),
      sync_tags: [
        "#{scoped}:media",
        "#{scoped}:media:#{file.id}",
        "bp:ds:#{dataset}:media",
        "bp:ds:#{dataset}:media:#{file.id}"
      ],
      timestamp: DateTime.utc_now() |> DateTime.to_iso8601()
    }
    |> put_override_witness(override)
  end

  # ADDITIVE, and only on the forced path. An unforced delete's payload keeps
  # exactly the keys it had, so a consumer that branches on the existing shape
  # (or validates it strictly) is untouched, and `forced` is a positive signal
  # rather than a field that is always there and usually false.
  #
  # The two keys are listed EXPLICITLY rather than merged wholesale: the witness
  # map is an internal return value, and a third field added to it later must
  # not join a PUBLISHED wire contract without somebody deciding to publish it.
  #
  # `referencedByCount` is camelCase against this payload's snake_case because
  # it is the SAME field name the 200 receipt already ships for the same census
  # (`WhereUsed.witness_forced_delete/2`); one census, one spelling, everywhere
  # an operator might compare the two.
  defp put_override_witness(payload, %{forced: true, referencedByCount: count}) do
    Map.merge(payload, %{forced: true, referencedByCount: count})
  end

  # `media.updated` names the metadata keys the edit changed, and an `update_id`
  # of its own: one file is edited many times, and the delivery dedup key folds
  # the id in so the second edit is not refused as a repeat of the first.
  defp put_override_witness(payload, %{changed: keys}) when is_list(keys) do
    Map.merge(payload, %{changed: keys, update_id: Ecto.UUID.generate()})
  end

  defp put_override_witness(payload, _override), do: payload

  @doc """
  The asset metadata keys whose value differs between the asset document
  before an edit and after it, in `Media.metadata_fields/0` order.
  """
  @spec changed_keys(struct() | nil, struct() | nil) :: [String.t()]
  def changed_keys(before_doc, after_doc) do
    Enum.filter(Barkpark.Media.metadata_fields(), fn key ->
      asset_field(before_doc, key) != asset_field(after_doc, key)
    end)
  end

  defp asset_field(%{title: title}, "title"), do: title
  defp asset_field(%{content: %{} = content}, key), do: Map.get(content, key)
  defp asset_field(_doc, _key), do: nil

  # Config endpoints first, then the dataset's webhooks that list the event,
  # inside the file's workspace/project (a file with no workspace selects only
  # webhooks with none, as document fan-out does).
  defp endpoints(dataset, event, file) do
    config_endpoints(dataset, event) ++ subscribed_webhooks(dataset, event, file)
  end

  # Runs in the caller (an upload, an edit, a delete that already committed): a
  # failed lookup is logged and costs only these deliveries, never the caller's
  # request, and the config endpoints still get the event.
  defp subscribed_webhooks(dataset, event, file) do
    scope = [workspace_id: Map.get(file, :workspace_id), project_id: Map.get(file, :project_id)]
    Webhooks.media_webhooks_for(dataset, event, scope)
  rescue
    error ->
      Logger.warning(
        "Media webhook: could not select subscribed webhooks for #{event} " <>
          "(#{Exception.message(error)}); config endpoints only"
      )

      []
  end

  defp config_endpoints(dataset, event) do
    Application.get_env(:barkpark, :media_webhooks, [])
    |> Keyword.get(:endpoints, [])
    |> Enum.filter(fn endpoint ->
      endpoint_dataset = Map.get(endpoint, :dataset) || Map.get(endpoint, "dataset")
      events = Map.get(endpoint, :events) || Map.get(endpoint, "events") || []

      endpoint_dataset in [nil, "", dataset] and event in List.wrap(events)
    end)
  end

  # Persist a durable media delivery row (snapshotting url/secret/body — media's
  # source event is gone by design), then run the FIRST attempt through the shared
  # dispatcher. A retryable failure is SCHEDULED off-slot by the dispatcher; a
  # crash is recovered by the StuckDeliverySweeper. No in-task sleep.
  #
  # A dataset webhook (a `%Webhook{}` row) is named by its `endpoint_id` and its
  # secret stays OUT of the snapshot: a resumed attempt signs with the live row
  # (`PayloadRebuild.rebuild/1`). A config endpoint has no row, so its snapshot
  # carries the secret, as before.
  defp deliver(endpoint, body) do
    url = Map.get(endpoint, :url) || Map.get(endpoint, "url")

    if is_binary(url) and url != "" do
      secret = Map.get(endpoint, :secret) || Map.get(endpoint, "secret") || ""
      endpoint_id = webhook_id(endpoint)
      snapshot = snapshot(url, secret, body, endpoint_id)

      case Webhooks.create_media_delivery(snapshot, endpoint_id) do
        {:ok, delivery} ->
          webhook = %Webhook{id: endpoint_id, name: "media", url: url, secret: secret}
          _ = Dispatcher.deliver_media(webhook, body, delivery)
          :ok

        {:error, :already_delivered} ->
          # THE DEDUP ARM, and it must sit ABOVE the catch-all below.
          # `create_media_delivery/2` refuses a second row for the same logical
          # media event via the partial UNIQUE index on `dedupe_key`. That
          # refusal is a SUCCESS: the event has already been delivered, so the
          # only correct action is to do nothing.
          #
          # Falling through to the `{:error, reason}` arm would POST the
          # duplicate anyway through `single_shot/3`, which is the exact
          # behaviour the dedup exists to stop — the durable row would be
          # deduplicated while the endpoint still received the event twice.
          # A guard that dedupes the record and not the effect is worse than
          # none, because it reads as protection.
          :ok

        {:error, reason} ->
          # Durable row couldn't be persisted (rare DB hiccup). Don't strand the
          # event: fall back to a SINGLE best-effort signed attempt (no retry, no
          # in-slot sleep — the twin sleep path is gone). Degraded, but not silent.
          Logger.warning(
            "Media webhook: could not persist durable delivery row " <>
              "(#{inspect(reason)}); single best-effort attempt"
          )

          single_shot(url, secret, body)
          :ok
      end
    else
      :ok
    end
  end

  defp webhook_id(%Webhook{id: id}), do: id
  defp webhook_id(_config_endpoint), do: nil

  defp snapshot(url, _secret, body, endpoint_id) when is_binary(endpoint_id),
    do: %{"url" => url, "body" => body}

  defp snapshot(url, secret, body, nil), do: %{"url" => url, "secret" => secret, "body" => body}

  # Degraded fallback ONLY when the durable row can't be inserted: one best-effort
  # POST through the shared adapter seam, no retry loop, no sleep. Matches the media
  # wire format (content-type + combined signature + x-barkpark-timestamp) — the
  # signature pair is OMITTED when the secret is blank (see `Dispatcher.signature_headers/3`).
  defp single_shot(url, secret, body) do
    timestamp = System.system_time(:second)

    # OMIT the signature on a blank secret — an empty-key HMAC is fake
    # authenticity. An absent header honestly signals "unsigned" to the consumer.
    if Dispatcher.blank_secret?(secret) do
      Logger.warning(
        "Media webhook #{url} has a blank/nil secret — single best-effort " <>
          "attempt delivered UNSIGNED (x-barkpark-signature omitted)."
      )
    end

    headers =
      [
        {"content-type", "application/json"}
        | Dispatcher.signature_headers(body, timestamp, secret)
      ]

    _ = Dispatcher.http_post_resp(url, body, headers)
    :ok
  end
end
