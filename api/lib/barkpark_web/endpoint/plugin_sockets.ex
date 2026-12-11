defmodule BarkparkWeb.Endpoint.PluginSockets do
  @moduledoc """
  Mounts the realtime sockets that enabled plugins declare
  (`c:Barkpark.Plugin.sockets/0`), so `BarkparkWeb.Endpoint` names no plugin.

  ## Why it is not `socket/3`

  Phoenix's `socket/3` is a compile-time macro. A plugin cannot add a line to
  the endpoint, and a line compiled in cannot be taken out by
  `BARKPARK_PLUGINS`, which `config/runtime.exs` reads at boot. Before this
  module the Pulse and Quiz sockets were written into `endpoint.ex` by hand
  and stayed mounted with their plugin off.

  ## How

  `use Phoenix.Endpoint` defines two functions that carry the sockets:

    * `__sockets__/0`, which `Phoenix.Endpoint.Supervisor` reads when the
      endpoint boots, to start each socket's channel supervisor;
    * `socket_dispatch/2`, the first plug of every request, which hands a
      socket path to its transport.

  `__before_compile__/1` wraps both. Each keeps what `socket/3` compiled in
  and adds the sockets of the plugins that are on, read from
  `Barkpark.Plugins.Registry.collect_sockets/0`, the same plugin list that
  decides plugin workers and routes. The transport config is built the way
  `socket/3` builds it, so a plugin socket answers exactly as the hand-written
  line did.

  ## When it is decided

  At boot. The endpoint starts a plugin socket's channel supervisor only when
  the plugin is on as it boots, so turning a plugin on or off takes a restart,
  the same as its workers. Requests read the same list, memoised in
  `:persistent_term` and keyed on `Application.fetch_env(:barkpark, :plugins)`
  like `BarkparkWeb.Plugs.PluginRouteGuard`. A plugin that is off mounts
  nothing: its paths fall through to the router and get its 404.

  A declared socket is skipped, with a warning, when its path has a `:param`
  or `*` segment, when its module is not a loaded `Phoenix.Socket`, when a
  core socket or an earlier plugin already holds its path, or when its
  transport options do not load.
  """

  require Logger

  alias Barkpark.Plugins.Registry

  @transports [websocket: Phoenix.Transports.WebSocket, longpoll: Phoenix.Transports.LongPoll]

  defmacro __before_compile__(env) do
    core_paths =
      env.module
      |> Module.get_attribute(:phoenix_sockets)
      |> Enum.map(fn {path, _socket, _opts} -> path end)

    quote do
      defoverridable __sockets__: 0, socket_dispatch: 2

      @doc false
      def __sockets__ do
        super() ++ BarkparkWeb.Endpoint.PluginSockets.sockets(__MODULE__, unquote(core_paths))
      end

      @doc false
      def socket_dispatch(conn, opts) do
        case super(conn, opts) do
          %Plug.Conn{halted: true} = conn ->
            conn

          conn ->
            BarkparkWeb.Endpoint.PluginSockets.dispatch(conn, __MODULE__, unquote(core_paths))
        end
      end
    end
  end

  @doc """
  The `{path, socket, opts}` of every socket the enabled plugins mount on
  `endpoint`, in plugin load order, in the shape `__sockets__/0` returns.
  """
  @spec sockets(module(), [String.t()]) :: [Barkpark.Plugin.socket_spec()]
  def sockets(endpoint, core_paths), do: mounted(endpoint, core_paths).sockets

  @doc """
  Hands `conn` to a plugin socket's transport and halts when its path is a
  mounted plugin socket. Any other request passes through untouched.
  """
  @spec dispatch(Plug.Conn.t(), module(), [String.t()]) :: Plug.Conn.t()
  def dispatch(%Plug.Conn{path_info: path_info} = conn, endpoint, core_paths) do
    case List.keyfind(mounted(endpoint, core_paths).paths, path_info, 0) do
      {_path_info, transport, plug_opts} -> Plug.Conn.halt(transport.call(conn, plug_opts))
      nil -> conn
    end
  end

  # ── The mounted set ─────────────────────────────────────────────────

  defp mounted(endpoint, core_paths) do
    key = {__MODULE__, endpoint}
    snapshot = Application.fetch_env(:barkpark, :plugins)

    case :persistent_term.get(key, nil) do
      {^snapshot, mounted} ->
        mounted

      _ ->
        mounted = build(endpoint, core_paths)
        :persistent_term.put(key, {snapshot, mounted})
        mounted
    end
  end

  defp build(endpoint, core_paths) do
    {sockets, paths, _taken} =
      Enum.reduce(Registry.collect_sockets(), {[], [], core_paths}, fn spec, acc ->
        add(spec, endpoint, acc)
      end)

    %{sockets: Enum.reverse(sockets), paths: Enum.reverse(paths)}
  end

  defp add({path, socket, opts} = spec, endpoint, {sockets, paths, taken} = acc) do
    with :ok <- check(spec, taken),
         {:ok, new_paths} <- transport_paths(endpoint, path, socket, opts) do
      {[spec | sockets], Enum.reverse(new_paths, paths), [path | taken]}
    else
      {:error, reason} ->
        Logger.warning("[PluginSockets] skipping #{inspect(spec)}: #{reason}")
        acc
    end
  end

  defp add(spec, _endpoint, acc) do
    Logger.warning("[PluginSockets] skipping #{inspect(spec)}: not a {path, socket, opts} tuple")
    acc
  end

  defp check({path, socket, opts}, taken) do
    cond do
      not (is_binary(path) and String.starts_with?(path, "/")) ->
        {:error, "the path must be a string that starts with /"}

      Enum.any?(String.split(path, "/"), &String.starts_with?(&1, [":", "*"])) ->
        {:error, "the path must be literal, with no :param or * segment"}

      path in taken ->
        {:error, "#{path} is already mounted"}

      not (is_atom(socket) and Code.ensure_loaded?(socket) and
               function_exported?(socket, :child_spec, 1)) ->
        {:error, "#{inspect(socket)} is not a loaded Phoenix.Socket"}

      not Keyword.keyword?(opts) ->
        {:error, "the options must be a keyword list"}

      true ->
        :ok
    end
  end

  # Mirrors `Phoenix.Endpoint.socket_paths/4` (private in Phoenix 1.8): a
  # transport is on when its option is `true` or a keyword list. WebSocket is
  # on by default, long-polling off, exactly as `socket/3` has it.
  defp transport_paths(endpoint, path, socket, opts) do
    paths =
      for {key, transport} <- @transports,
          transport_opts = Keyword.get(opts, key, key == :websocket),
          transport_opts not in [false, nil] do
        config =
          transport_opts
          |> put_socket_opts(opts)
          |> Phoenix.Socket.Transport.load_config(transport)

        path_info = String.split(path <> "/" <> Keyword.fetch!(config, :path), "/", trim: true)
        {path_info, transport, {endpoint, socket, config}}
      end

    {:ok, paths}
  rescue
    e -> {:error, Exception.message(e)}
  end

  # Mirrors `Phoenix.Endpoint.put_socket_opts/2`: the top-level socket options
  # a transport passes on to the socket.
  defp put_socket_opts(true, opts), do: put_socket_opts([], opts)

  defp put_socket_opts(transport_opts, opts) do
    transport_opts
    |> Keyword.put(:auth_token, opts[:auth_token])
    |> Keyword.merge(Keyword.take(opts, [:max_channels_per_transport, :max_parse_heap_size]))
  end
end
