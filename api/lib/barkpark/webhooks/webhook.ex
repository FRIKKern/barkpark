defmodule Barkpark.Webhooks.Webhook do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}

  schema "webhooks" do
    field :name, :string
    field :url, :string
    field :dataset, :string, default: "production"
    field :events, {:array, :string}, default: []
    field :types, {:array, :string}, default: []
    field :secret, :string
    field :previous_secret, :string
    field :previous_secret_expires_at, :utc_datetime_usec
    field :active, :boolean, default: true

    # Auto-disable substrate (server-managed; NEVER client-castable). The
    # dispatcher increments `consecutive_failures` on a TRUE terminal give-up and
    # resets it to 0 on any successful delivery; when it crosses the configured
    # threshold the row is auto-disabled (`active=false`) and stamped here. The
    # console panel renders these; a PUT `{active: true}` clears them via
    # `Webhooks.update_webhook/2`'s re-enable fold (D55). Writes go through
    # `Webhooks` (raw update_all / change), never the public changeset — so a
    # client can never forge or clear the disable state directly.
    field :consecutive_failures, :integer, default: 0
    field :auto_disabled_at, :utc_datetime
    field :disable_reason, :string

    # Auth-event subscription (era-w7). A non-empty `audit_categories` makes this
    # an AUDIT-event webhook (auth/membership/token/…) rather than a content one;
    # `audit_actions` optionally narrows within them (empty = all actions).
    field :audit_categories, {:array, :string}, default: []
    field :audit_actions, {:array, :string}, default: []

    # Herd-layer chat_blocked subscription (charter D59h). A non-NULL
    # `blocked_threshold_s` makes this a CHAT_BLOCKED webhook: a workspace-scoped
    # session blocked on a pending ask for longer than this many seconds fires
    # ONE debounced notification here. It DOUBLES as the subscription flag AND
    # the per-workspace threshold — NULL (the default) = OFF, so enabling is a
    # pure config insert (a workspace-scoped row with a threshold), zero code.
    # Orthogonal to `audit_categories`: content fan-out excludes rows with a
    # threshold, audit fan-out already excludes rows with empty categories, so
    # the three channels never cross.
    field :blocked_threshold_s, :integer

    belongs_to :organization, Barkpark.Tenancy.Organization, type: :binary_id
    belongs_to :workspace, Barkpark.Tenancy.Workspace, type: :binary_id
    belongs_to :project, Barkpark.Tenancy.Project, type: :binary_id

    # W2 additive seam. `:dataset_entity` — the legacy `dataset` STRING field
    # still owns `:dataset` (dual presence). FK column is `dataset_id`.
    belongs_to :dataset_entity, Barkpark.Tenancy.Dataset,
      foreign_key: :dataset_id,
      type: :binary_id

    timestamps(type: :utc_datetime_usec)
  end

  # `patch` is deliberately ABSENT (task-2195336df2daf576): the dispatcher
  # never emits it. A patch mutation lands in Content.Writer exactly like any
  # other document save and is reported with the generic storage-shaped
  # action it actually took — "update" for an existing draft, "create" for a
  # fresh fork — never a verb naming the API-level mutation that caused it
  # (see `active_webhooks_for/4`'s exact `events @> ARRAY[event]` match and
  # the Studio API playground's own note that the revision `action` field
  # "reflects the underlying storage operation, not the API mutation").
  # A hook subscribed to `events: ["patch"]` was therefore accepted and could
  # never fire — refusing it at creation surfaces that dead configuration
  # instead of silently swallowing deliveries forever.
  # Media lifecycle events (`Media.Delivery.Events`). A content webhook gets one
  # only when it lists it by name: an empty `events` ("every event") keeps
  # meaning every DOCUMENT event, so a hook written for document payloads never
  # starts receiving a media payload it was not built to read.
  @media_events ~w(media.uploaded media.processed media.processing_failed media.deleted media.updated)
  @valid_events ~w(create update publish unpublish delete discardDraft) ++ @media_events
  # Mirrors Barkpark.Audit.Event.categories/0 — kept in sync so a subscription
  # can't name a category the audit bus never emits.
  @valid_audit_categories ~w(content_mutation auth membership secret plugin_settings token)

  @doc "The media lifecycle events a content webhook may list in `events`."
  def media_events, do: @media_events

  def changeset(webhook, attrs) do
    webhook
    # NOTE: :previous_secret / :previous_secret_expires_at are intentionally NOT
    # castable — the previous-secret rotation window is established ONLY by
    # Webhooks.rotate_secret/3, never from client-supplied attrs (which could
    # reinstate a stale secret with a far-future TTL and defeat rotation).
    # :workspace_id / :project_id ARE cast here (the publish/inherit paths and
    # the scope-stamp in Webhooks.create_webhook set them from server-resolved
    # opts), but Webhooks.create_webhook/update_webhook strip any CLIENT-supplied
    # scope keys before this runs — the tenant is never chosen by request body.
    |> cast(attrs, [
      :name,
      :url,
      :dataset,
      :events,
      :types,
      :secret,
      :active,
      :audit_categories,
      :audit_actions,
      :blocked_threshold_s,
      :organization_id,
      :workspace_id,
      :project_id
    ])
    |> validate_required([:name, :url])
    |> validate_change(:url, &validate_outbound_url/2)
    |> validate_subset(:events, @valid_events)
    |> validate_subset(:audit_categories, @valid_audit_categories)
    # A threshold must be a positive number of seconds — 0/negative would fire
    # immediately (or never), which is never a meaningful debounce window.
    |> validate_number(:blocked_threshold_s, greater_than: 0)
  end

  # Defense-in-depth shape check: require an http(s) URL with a host and no
  # userinfo. This is NOT the SSRF fix — the runtime guard
  # (`Barkpark.Net.SafeOutbound`) owns host resolution and rebind protection;
  # we deliberately do not DNS-resolve at changeset time.
  defp validate_outbound_url(:url, url) do
    case URI.new(url) do
      {:ok, %URI{scheme: s, host: h, userinfo: nil}}
      when s in ["http", "https"] and is_binary(h) and h != "" ->
        []

      {:ok, %URI{userinfo: ui}} when not is_nil(ui) ->
        [url: "must not contain userinfo"]

      _ ->
        [url: "must be an http(s) URL with a host"]
    end
  end

  @doc """
  Returns the list of secrets that should be considered valid right now.
  Always includes the primary `secret` (when set). Includes `previous_secret`
  if it exists and `previous_secret_expires_at` is in the future.
  """
  def effective_secrets(%__MODULE__{} = wh, now \\ DateTime.utc_now()) do
    primary = if is_binary(wh.secret) and wh.secret != "", do: [wh.secret], else: []

    previous =
      cond do
        not is_binary(wh.previous_secret) or wh.previous_secret == "" -> []
        is_nil(wh.previous_secret_expires_at) -> []
        DateTime.compare(wh.previous_secret_expires_at, now) == :gt -> [wh.previous_secret]
        true -> []
      end

    primary ++ previous
  end
end
