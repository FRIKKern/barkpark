defmodule BarkparkWeb.Studio.DeskDefault do
  @moduledoc """
  Which Studio a caller lands on: the desk (`/_desk`) or the old Studio.

  Owner, 2026-12-06: the desk becomes the Studio people land on, and the old
  Studio stays behind a link until it is deleted. The switch is per
  workspace, `workspace.settings["desk_default"]`. It is off unless it holds
  the JSON `true`, so every workspace, and every test, lands where it did
  before.

  With the switch on, a caller the desk admits lands on the desk. The desk
  admits a workspace admin only (`DeskLive` mount, `shares_admin?`), so the
  test here is the same one: `Caps.admin_seat?/1`. Everyone else still lands
  on the old Studio root.

  The landing redirects all ask here: `StudioRedirectController`
  (`/`, `/studio`, `/studio/:dataset`, post-login, `/w/:ws`),
  `GrantController` (grant claim) and `InvitationPageController` (accept).
  Only the root moves. A link to a document or a page under the root keeps its
  path.
  """

  alias Barkpark.Tenancy.Workspace
  alias BarkparkWeb.Studio.Caps

  @desk "/_desk"

  @doc "True when the workspace's `desk_default` setting is the JSON `true`."
  @spec on?(Workspace.t() | nil) :: boolean()
  def on?(%Workspace{settings: %{"desk_default" => true}}), do: true
  def on?(_workspace), do: false

  @doc """
  True when this caller lands on the desk in `workspace`: the switch is on and
  the caller holds an admin seat there. `assigns` is a conn's (or a socket's)
  assigns; only `:api_token` and `:current_user` are read. The switch is read
  first, so with it off no seat is loaded.
  """
  @spec desk?(Workspace.t() | nil, map()) :: boolean()
  def desk?(workspace, assigns) when is_map(assigns) do
    on?(workspace) and
      Caps.admin_seat?(%{
        current_workspace: workspace,
        api_token: assigns[:api_token],
        current_user: assigns[:current_user]
      })
  end

  @doc """
  The landing for `studio_root` (`/w/:ws/p/:proj/d/:ds/studio`): the desk
  under it when `desk?/2`, else `studio_root` unchanged.
  """
  @spec landing(String.t(), Workspace.t() | nil, map()) :: String.t()
  def landing(studio_root, workspace, assigns) when is_binary(studio_root) do
    if desk?(workspace, assigns), do: studio_root <> @desk, else: studio_root
  end
end
