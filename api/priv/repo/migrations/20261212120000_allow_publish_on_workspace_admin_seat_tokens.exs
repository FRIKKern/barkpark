defmodule Barkpark.Repo.Migrations.AllowPublishOnWorkspaceAdminSeatTokens do
  @moduledoc """
  A workspace-admin seat token may carry `publish` (gh-36046).

  `publish` became its own token permission. An admin seat publishes, so its
  seat token is minted `read,write,publish`. The check still admits the older
  `read,write` set, so tokens minted before this keep verifying and the
  previous release can still mint.

  Expand only. `down` restores the narrow check `NOT VALID`: rows minted with
  `publish` stay readable, and only new rows are held to the old set.
  """
  use Ecto.Migration

  @narrow """
  seat_scope IS NULL OR (
    seat_scope = 'workspace_admin'
    AND permissions IS NOT NULL
    AND permissions = ARRAY['read', 'write']::varchar[]
    AND expires_at IS NOT NULL
  )
  """

  @wide """
  seat_scope IS NULL OR (
    seat_scope = 'workspace_admin'
    AND permissions IS NOT NULL
    AND (
      permissions = ARRAY['read', 'write']::varchar[]
      OR permissions = ARRAY['read', 'write', 'publish']::varchar[]
    )
    AND expires_at IS NOT NULL
  )
  """

  def up do
    drop constraint(:api_tokens, :api_tokens_seat_scope_check)
    create constraint(:api_tokens, :api_tokens_seat_scope_check, check: @wide)
  end

  def down do
    drop constraint(:api_tokens, :api_tokens_seat_scope_check)
    create constraint(:api_tokens, :api_tokens_seat_scope_check, check: @narrow, validate: false)
  end
end
