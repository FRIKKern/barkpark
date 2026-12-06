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
  Only the root moves. A link to a page under the root keeps its path.

  A link to a document in the old shape (`…/studio/<type>/<id>`,
  `…/studio/<list>/<type>/<id>`) opens the same document on the desk for a
  caller who would land there: `attach_doc_redirect/2`, on `StudioLive`'s
  mount. It looks at the URL the page opened with, never at a move inside
  the old Studio, so the old Studio stays usable behind its link. The
  "Classic Studio" link sets a choice in the browser's session that turns it
  off until "Try the new desk" clears it.
  """

  import Phoenix.LiveView, only: [attach_hook: 4, detach_hook: 3, push_navigate: 2]

  alias Barkpark.Tenancy.Workspace
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.StudioLive.Paths

  @doc_hook :desk_default_doc
  @classic_key "desk_classic"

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

  @doc """
  True when a mounted page's Structure tab and studio root open the desk: the
  mounted workspace's switch is on and the page's admin seat holds
  (`shares_admin?`, the desk's own gate, already read at mount).
  """
  @spec page_desk?(map()) :: boolean()
  def page_desk?(assigns) when is_map(assigns),
    do: on?(assigns[:current_workspace]) and assigns[:shares_admin?] == true

  @doc """
  On `StudioLive`'s own mount (not the desk's, which mounts it too): when the
  workspace's switch is on and the page's admin seat holds (`shares_admin?`,
  the desk's own gate), the first `handle_params` sends an old-shape document
  URL to the same document on the desk, query kept (`Paths.desk_doc_path/4`).
  The hook then takes itself off, so a move inside the old Studio stays there.

  The Classic Studio choice turns it off. The browser's session holds it
  (`BarkparkWeb.Plugs.DeskClassic`: `?classic=1` sets it, `?classic=0`
  clears it), and a URL reached without a page load that carries
  `?classic=1` counts too.
  """
  @spec attach_doc_redirect(Phoenix.LiveView.Socket.t(), map()) :: Phoenix.LiveView.Socket.t()
  def attach_doc_redirect(
        %{view: BarkparkWeb.Studio.StudioLive, assigns: assigns} = socket,
        session
      ) do
    if page_desk?(assigns) and not classic?(session),
      do: attach_hook(socket, @doc_hook, :handle_params, &doc_redirect/3),
      else: socket
  end

  def attach_doc_redirect(socket, _session), do: socket

  @doc "The session key that holds the Classic Studio choice."
  @spec classic_key() :: String.t()
  def classic_key, do: @classic_key

  @doc "True when the browser chose the old Studio (`?classic=1`)."
  @spec classic?(map() | nil) :: boolean()
  def classic?(%{@classic_key => true}), do: true
  def classic?(_session), do: false

  defp doc_redirect(params, uri, socket) do
    socket = detach_hook(socket, @doc_hook, :handle_params)

    with false <- params["classic"] == "1",
         [_ | _] = segments <- params["path"],
         dataset when is_binary(dataset) <- params["dataset"],
         {:ok, to} <-
           Paths.desk_doc_path(
             socket.assigns[:scope_prefix],
             segments,
             dataset,
             &type?(&1, dataset, socket)
           ) do
      {:halt, push_navigate(socket, to: with_query(to, URI.parse(uri).query))}
    else
      _ -> {:cont, socket}
    end
  end

  # A document type in this dataset, read in the page's scope.
  defp type?(type, dataset, socket) do
    match?(
      {:ok, _schema},
      Barkpark.Content.resolve_schema(type, dataset, BarkparkWeb.ScopeHelpers.scope_opts(socket))
    )
  end

  defp with_query(path, query) when query in [nil, ""], do: path
  defp with_query(path, query), do: path <> "?" <> query
end
