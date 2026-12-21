defmodule Barkpark.Auth.ApiToken do
  @moduledoc """
  The API-token schema (`api_tokens`) — bearer tokens for the HTTP API. The raw
  token is never stored, only its SHA-256 hash (`hash_token/1`). Each token
  carries a `permissions` list (default `["read"]`), optional `expires_at` /
  `revoked_at`, and tenant scope (workspace + dataset). `share_scope` marks the
  P5 scoped-share EDIT tokens — inert everywhere except a live `:edit-share` at
  that exact scope (enforced by `RequireShareEditToken`).
  """
  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query, only: [from: 2]

  @primary_key {:id, :binary_id, autogenerate: true}

  schema "api_tokens" do
    field :token_hash, :string
    field :token_class, :string
    belongs_to :project, Barkpark.Tenancy.Project, type: :binary_id
    field :label, :string
    field :dataset, :string, default: "production"
    # true only when the mint request NAMED `dataset` (task-4418b517649a58ce).
    # `dataset` defaults to "production" on every row, so the string alone
    # cannot say whether the minter asked for a binding. NULL/false = unbound:
    # the token keeps cross-dataset access within its workspace, as before.
    # true = refused on any other dataset (`RequireToken.dataset_off_binding?/2`).
    field :dataset_bound, :boolean
    field :permissions, {:array, :string}, default: ["read"]
    field :revoked_at, :utc_datetime
    field :expires_at, :utc_datetime

    # Token tier (Barkpark Tickets). "api" is every normal bearer — the
    # fail-closed `Auth.verify_token/1` WHERE clause (`t.kind == "api"`) resolves
    # ONLY these, so every existing consumer rejects a ticket key by
    # construction. "ticket" marks a low-trust ticket key, resolvable solely by
    # `Barkpark.Plugins.Tickets.Keys.verify/1`. `paused_at` mutes a ticket key
    # (→ 403 "key paused") WITHOUT the finality of `revoked_at` (→ 401).
    field :kind, :string, default: "api"
    field :paused_at, :utc_datetime

    # PAT fast-follow fields (additive). `name` is the user-facing description
    # (distinct from the internal `label`); `last_used_at` is the throttled
    # liveness stamp from RequireToken; `created_by` is the audit breadcrumb of
    # the admin who minted a self-service Studio token.
    field :name, :string
    field :last_used_at, :utc_datetime_usec
    field :created_by, :string

    # The last expiry warning step sent for this `expires_at`, in days ahead
    # (14, 7 or 1). NULL = none sent. Written only by
    # `Barkpark.Auth.TokenExpiryWarningWorker`; rotation sets 0 on the retiring
    # token so its grace window does not warn.
    field :expiry_warned_days, :integer

    # P5 scoped-share EDIT tokens: the one "ws/project/dataset" this token may
    # write, NULL for every normal token. The OPAQUE `share-edit-*` permission +
    # NO membership row keep the token inert everywhere except a live :edit-share
    # at exactly this scope (enforced by RequireShareEditToken).
    field :share_scope, :string
    field :seat_scope, :string

    # ag-bp-user-identity-auth: optional USER identity for a token. NULL for
    # every existing/machine token (they authenticate exactly as before —
    # verify_token never reads this column). When set (only via the
    # session-gated self-mint, HARD-BOUND to current_user.id), the token
    # resolves to this %User{} on the grantee claim/mine surface, so a terminal
    # `bp access claim` / `bp access mine` carries a user identity.
    belongs_to :owner_user, Barkpark.Accounts.User, type: :binary_id

    # True only when `owner_user` minted this token for itself, through a
    # credential of its own (`Barkpark.Auth.SelfMinted`). Set from the base
    # struct when the row is written, never cast, so no request param can set
    # it; a workspace bundle never carries it. Rows from before the column
    # read false.
    field :self_minted, :boolean, default: false

    belongs_to :workspace, Barkpark.Tenancy.Workspace, type: :binary_id

    # W2 additive seam. Association is `:dataset_entity` because the legacy
    # `dataset` STRING field still occupies the `:dataset` name (dual presence).
    # FK column is `dataset_id`; the string stays authoritative for now.
    belongs_to :dataset_entity, Barkpark.Tenancy.Dataset,
      foreign_key: :dataset_id,
      type: :binary_id

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(token, attrs) do
    token
    |> cast(attrs, [
      :token_hash,
      :label,
      :dataset,
      :dataset_bound,
      :permissions,
      :workspace_id,
      :revoked_at,
      :expires_at,
      :share_scope,
      :seat_scope,
      :name,
      :last_used_at,
      :created_by,
      :kind,
      :paused_at,
      :owner_user_id
    ])
    |> validate_required([:token_hash])
    |> unique_constraint(:token_hash)
    |> check_constraint(:token_class, name: :proposal_session_scope)
    |> foreign_key_constraint(:project_id)
    |> check_constraint(:seat_scope, name: :api_tokens_seat_scope_check)
    # FK-abort containment (Felix W18, the W13 changeset-FK-abort scar-class —
    # sibling of MediaFile/Event/SchemaDefinition/Document). Both columns are
    # real Postgres FKs with `on_delete: :nilify_all` (migrations
    # 20260527110100_add_tenancy_columns + 20260708130000_add_owner_user_id_to_api_tokens,
    # default-derived names `api_tokens_<col>_fkey`). Without these, a mint that
    # references a workspace/user deleted concurrently RAISES Ecto.ConstraintError
    # out of Repo.insert (a 500) instead of returning {:error, changeset}.
    |> foreign_key_constraint(:workspace_id)
    |> foreign_key_constraint(:owner_user_id)
  end

  @type t :: %__MODULE__{}

  @doc """
  True for a token minted with an explicit dataset. Such a token is held to
  that one dataset, so it may not make a project or a workspace: each comes
  with datasets of its own, and the request that makes one names no dataset
  for the request-level fence to compare.
  """
  @spec dataset_bound?(term()) :: boolean()
  def dataset_bound?(%__MODULE__{dataset_bound: true, dataset: bound}) when is_binary(bound),
    do: true

  def dataset_bound?(_principal), do: false

  @doc """
  The dataset a dataset-bound token is held to, else nil. A surface that falls
  back to a default dataset when the request names none asks this first: the
  request-level fence only compares a dataset the request names.
  """
  @spec bound_dataset(term()) :: binary() | nil
  def bound_dataset(%__MODULE__{dataset_bound: true, dataset: bound}) when is_binary(bound),
    do: bound

  def bound_dataset(_principal), do: nil

  @doc "The active API bearer rows at the time of the check."
  def active_query do
    now = DateTime.utc_now()

    from(t in __MODULE__,
      where: t.kind == "api",
      where: is_nil(t.revoked_at),
      where: is_nil(t.expires_at) or t.expires_at > ^now
    )
  end

  @doc "Hash a raw token string for storage/lookup."
  def hash_token(raw_token) do
    :crypto.hash(:sha256, raw_token) |> Base.encode16(case: :lower)
  end
end
