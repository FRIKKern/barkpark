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

  import Phoenix.LiveView,
    only: [attach_hook: 4, connected?: 1, detach_hook: 3, push_navigate: 2, redirect: 2]

  alias Barkpark.Tenancy.Workspace
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.StudioLive.Paths

  @doc_hook :desk_default_doc
  @classic_key "desk_classic"
  @max_classic_workspaces 16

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
    if page_desk?(assigns) and not classic?(session, assigns[:current_workspace]),
      do: attach_hook(socket, @doc_hook, :handle_params, &doc_redirect/3),
      else: socket
  end

  def attach_doc_redirect(socket, _session), do: socket

  @doc "The session key that holds the per-workspace Classic Studio choices."
  @spec classic_key() :: String.t()
  def classic_key, do: @classic_key

  @doc "Maximum number of workspace IDs stored in the Classic Studio session list."
  @spec max_classic_workspaces() :: pos_integer()
  def max_classic_workspaces, do: @max_classic_workspaces

  @doc """
  True when the browser chose the old Studio (`?classic=1`) for `workspace`.

  Accepts a `%Workspace{}` (or map with `:id`) or a workspace ID string. Any
  legacy unscoped scalar stored under `#{@classic_key}` is ignored cleanly so it
  cannot leak across workspaces.
  """
  @spec classic?(map() | nil, Workspace.t() | map() | String.t() | nil) :: boolean()
  def classic?(session, workspace) when is_map(session),
    do: classic_for?(classic_workspaces(session), workspace)

  def classic?(_session, _workspace), do: false

  @doc "Normalized, bounded list of workspace IDs with Classic Studio enabled in `session`."
  @spec classic_workspaces(map() | nil) :: [String.t()]
  def classic_workspaces(%{@classic_key => list}) when is_list(list),
    do: normalize_classic_list(list)

  def classic_workspaces(_session), do: []

  @doc "True when `workspace` is in the normalized `workspaces` Classic list."
  @spec classic_for?([String.t()] | nil, Workspace.t() | map() | String.t() | nil) :: boolean()
  def classic_for?(workspaces, workspace) when is_list(workspaces) do
    case workspace_id(workspace) do
      id when is_binary(id) -> id in workspaces
      nil -> false
    end
  end

  def classic_for?(_workspaces, _workspace), do: false

  @doc """
  Adds `workspace`'s ID to the front of the bounded Classic list (MRU order,
  deduplicated, capped at `#{@max_classic_workspaces}`), migrating any legacy
  scalar cleanly. Returns `{:ok, list}` or `:error` if `workspace` has no ID.
  """
  @spec put_classic(term(), Workspace.t() | map() | String.t() | nil) ::
          {:ok, [String.t()]} | :error
  def put_classic(session_value, workspace) do
    case workspace_id(workspace) do
      id when is_binary(id) ->
        existing = normalize_classic_list(session_value)
        {:ok, [id | List.delete(existing, id)] |> Enum.take(@max_classic_workspaces)}

      nil ->
        :error
    end
  end

  @doc """
  Removes `workspace`'s ID from the Classic session value, returning
  `{:ok, :unchanged}` (leave session untouched), `{:ok, :delete}` (remove the
  session key), `{:ok, {:put, list}}` (update the session list), or `:error` if
  `workspace` has no ID. Any legacy scalar is cleaned up with `{:ok, :delete}`.
  """
  @spec drop_classic(term(), Workspace.t() | map() | String.t() | nil) ::
          {:ok, :unchanged | :delete | {:put, [String.t()]}} | :error
  def drop_classic(session_value, workspace) do
    case workspace_id(workspace) do
      nil ->
        :error

      id ->
        case session_value do
          nil ->
            {:ok, :unchanged}

          list when is_list(list) ->
            normalized = normalize_classic_list(list)
            updated = List.delete(normalized, id)

            cond do
              updated == [] and normalized == [] and list == [] -> {:ok, :delete}
              updated == normalized and updated == list -> {:ok, :unchanged}
              updated == [] -> {:ok, :delete}
              true -> {:ok, {:put, updated}}
            end

          _legacy_scalar ->
            {:ok, :delete}
        end
    end
  end

  @doc """
  Strips any `classic` query parameter from a raw query string while preserving
  all other parameters, encodings, duplicates, and ordering byte-for-byte.
  When `drop_desk?` is true, also strips `structure=desk`.
  """
  @spec strip_classic_query(String.t() | nil, boolean()) :: String.t() | nil
  def strip_classic_query(query, drop_desk? \\ false)
  def strip_classic_query(query, _drop_desk?) when query in [nil, ""], do: nil

  def strip_classic_query(query, drop_desk?) when is_binary(query) do
    case query
         |> String.split("&")
         |> Enum.reject(&classic_toggle_param?(&1, drop_desk?))
         |> Enum.join("&") do
      "" -> nil
      stripped -> stripped
    end
  end

  @doc false
  @spec with_query(String.t(), String.t() | nil) :: String.t()
  def with_query(path, query) when query in [nil, ""], do: path
  def with_query(path, query), do: path <> "?" <> query

  @doc """
  True when `path` is a safe origin-relative local path: starts with a single
  `/`, is not protocol-relative (`//`) or backslash-relative (`/\\`), and carries
  no `\\`, `?`, `#`, `/%09`, or ASCII control bytes (`0x00..0x1F`, `0x7F`).
  """
  @spec safe_local_path?(term()) :: boolean()
  def safe_local_path?(path) when is_binary(path) do
    Phoenix.URL.classify_local_path(path) == :ok and
      not String.contains?(path, ["?", "#"]) and
      no_control_bytes?(path)
  end

  def safe_local_path?(_), do: false

  @doc """
  True when `query` is a non-empty binary containing only printable ASCII query
  bytes (`0x21..0x7E`, excluding `#`, whitespace, CR/LF, control bytes, and
  non-ASCII bytes).
  """
  @spec safe_raw_query?(term()) :: boolean()
  def safe_raw_query?(query) when is_binary(query) and query != "" do
    printable_ascii_query?(query)
  end

  def safe_raw_query?(_), do: false

  @doc """
  Builds a validated origin-relative redirect target from `path` and an optional
  raw `query`. Returns `:error` when `path` is not a safe local path. When
  `query` fails strict printable ASCII validation, falls back cleanly to bare
  `path` instead of raising or emitting unsafe header bytes.
  """
  @spec safe_local_target(term(), String.t() | nil) :: {:ok, String.t()} | :error
  def safe_local_target(path, query) do
    if safe_local_path?(path) do
      cond do
        query in [nil, ""] -> {:ok, path}
        safe_raw_query?(query) -> {:ok, path <> "?" <> query}
        true -> {:ok, path}
      end
    else
      :error
    end
  end

  defp doc_redirect(params, uri, socket) do
    socket = detach_hook(socket, @doc_hook, :handle_params)

    with false <- params["classic"] == "1",
         false <- params["classic"] == "0" and head_dead_render?(socket),
         [_ | _] = segments <- params["path"],
         dataset when is_binary(dataset) <- params["dataset"],
         {:ok, to} <-
           Paths.desk_doc_path(
             socket.assigns[:scope_prefix],
             segments,
             dataset,
             &type?(&1, dataset, socket)
           ),
         {:ok, target} <- safe_local_target(to, strip_classic_query(raw_query(uri))) do
      {:halt, navigate_local(socket, target)}
    else
      _ -> {:cont, socket}
    end
  end

  defp head_dead_render?(socket),
    do: not connected?(socket) and BarkparkWeb.Plugs.Head.head_request?()

  defp navigate_local(socket, target) do
    if Phoenix.URL.classify_local_path(target) == :ok do
      push_navigate(socket, to: target)
    else
      # `target` has already passed `safe_local_target/2` (safe local path +
      # printable ASCII raw query). Phoenix's local-path classifier inspects the
      # whole assembled URL including the query string and rejects valid queries
      # containing `/%09` (e.g. `label=chapter/%09notes`), so emit a local 302
      # via `redirect(external:)` instead of raising ArgumentError.
      redirect(socket, external: target)
    end
  end

  defp raw_query(uri) when is_binary(uri), do: URI.parse(uri).query
  defp raw_query(_), do: nil

  defp no_control_bytes?(<<>>), do: true

  defp no_control_bytes?(<<b, rest::binary>>) when b >= 0x20 and b != 0x7F,
    do: no_control_bytes?(rest)

  defp no_control_bytes?(_), do: false

  defp printable_ascii_query?(<<>>), do: true

  defp printable_ascii_query?(<<b, rest::binary>>) when b in 0x21..0x7E and b != ?#,
    do: printable_ascii_query?(rest)

  defp printable_ascii_query?(_), do: false

  # A document type in this dataset, read in the page's scope.
  defp type?(type, dataset, socket) do
    match?(
      {:ok, _schema},
      Barkpark.Content.resolve_schema(type, dataset, BarkparkWeb.ScopeHelpers.scope_opts(socket))
    )
  end

  defp normalize_classic_list(list) when is_list(list) do
    list
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
    |> Enum.uniq()
    |> Enum.take(@max_classic_workspaces)
  end

  defp normalize_classic_list(_), do: []

  defp workspace_id(%{id: id}) when is_binary(id) and id != "", do: id
  defp workspace_id(id) when is_binary(id) and id != "", do: id
  defp workspace_id(_), do: nil

  defp classic_toggle_param?(segment, drop_desk?) do
    [key | values] = :binary.split(segment, "=")

    case {URI.decode_www_form(key), values} do
      {"classic", _} -> true
      {"structure", [value]} when drop_desk? -> URI.decode_www_form(value) == "desk"
      _ -> false
    end
  rescue
    ArgumentError -> false
  end
end
