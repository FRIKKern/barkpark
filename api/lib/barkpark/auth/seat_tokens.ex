defmodule Barkpark.Auth.SeatTokens do
  @moduledoc false

  import Ecto.Query

  alias Barkpark.Auth.{ApiToken, TokenExpiry}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @workspace_admin "workspace_admin"

  # A workspace-admin seat token carries exactly these. An admin seat publishes,
  # so the token does too (gh-36046). `api_tokens_seat_scope_check` admits this
  # set and the older `read,write` one (20261212120000).
  @workspace_admin_permissions ~w(read write publish)

  def permissions(@workspace_admin, _requested), do: @workspace_admin_permissions
  def permissions(_seat_scope, requested), do: requested

  def authorize_mint(nil, _opts), do: :ok

  def authorize_mint(@workspace_admin, opts) do
    if TenancyAuth.workspace_admin?(opts[:owner_user_id], opts[:workspace_id], :user),
      do: :ok,
      else: {:error, :forbidden}
  end

  def authorize_mint(_seat_scope, _opts), do: {:error, :forbidden}

  def mint_expiry(opts) do
    case opts[:expires_at] do
      %DateTime{} = expiry -> TokenExpiry.resolve(:workspace_admin, expiry)
      _ -> {:error, :expiry_required}
    end
  end

  def membership_role(@workspace_admin, _permissions), do: "admin"
  def membership_role(_seat_scope, permissions), do: TenancyAuth.role_for_permissions(permissions)

  def authorize_rotation(%ApiToken{seat_scope: @workspace_admin}), do: {:error, :forbidden}
  def authorize_rotation(_actor), do: :ok

  def expiry_class(%ApiToken{seat_scope: @workspace_admin}), do: :workspace_admin

  def expiry_class(%ApiToken{permissions: permissions}),
    do: TokenExpiry.class_for_permissions(permissions)

  def live_api_tokens(now) do
    ApiToken
    |> where([t], t.kind == "api" and is_nil(t.revoked_at))
    |> where([t], is_nil(t.expires_at) or t.expires_at > ^now)
    |> where([t], is_nil(t.seat_scope) or not is_nil(t.owner_user_id))
  end

  def admin_seat?(
        %ApiToken{seat_scope: @workspace_admin, workspace_id: ws_id, owner_user_id: uid},
        "admin",
        ws_id
      )
      when is_binary(ws_id) and is_binary(uid),
      do: TenancyAuth.workspace_admin?(uid, ws_id, :user)

  def admin_seat?(_token, _role, _workspace_id), do: false
end
