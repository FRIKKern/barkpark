defmodule BarkparkWeb.Studio.SchemaWatch do
  @moduledoc """
  The schema table's version a connected Studio socket keys its kept schema
  work on: the desk's tree (`Desk.EditorBuild.key/3`) and the shell's picker
  words (`StudioLive`'s type labels), task-5ebd32518e2aaae4.

  Before, every callback read the version again (`SchemaCatalogCache.version/0`,
  one aggregate over the schema table): two per desk click, one per Studio
  patch. Now the socket reads it when it mounts and again only when:

    * a schema write announces itself (`Barkpark.Content.SchemaChanges`, on
      the workspace's topic or the shared one);
    * the socket moves to another workspace (its topics change with it);
    * a callback runs `@ttl_ms` or more after the last read. A write that
      announced nothing (raw SQL, a seed, a lost broadcast) is caught there:
      a missed message can leave the version old for that long, never longer.

  A socket with no watch (the dead render, a caller off the Studio) reads the
  version through the per-callback memo, as before (`version/1`).
  """

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1]

  alias Barkpark.Content.SchemaCatalogCache
  alias Barkpark.Content.SchemaChanges
  alias Barkpark.Content.WriteScope

  @ttl_ms 60_000

  @doc "Start watching on a connected socket. Once per socket."
  def attach(socket) do
    if connected?(socket) and not Map.has_key?(socket.assigns, :schema_watch) do
      socket
      |> assign(:schema_watch, nil)
      |> watch()
      |> attach_hook(:schema_watch_params, :handle_params, &on_params/3)
      |> attach_hook(:schema_watch_event, :handle_event, &on_event/3)
      |> attach_hook(:schema_watch_info, :handle_info, &on_info/2)
    else
      socket
    end
  end

  @doc """
  The version for `assigns`: the watched one, else one read through the
  per-callback memo under `scope`.
  """
  def version(assigns, scope) do
    case assigns[:schema_watch] do
      %{version: version} ->
        version

      _none ->
        WriteScope.request_memo(scope, {:schema_catalog_version}, &SchemaCatalogCache.version/0)
    end
  end

  defp on_params(_params, _uri, socket) do
    if workspace_id(socket) == socket.assigns.schema_watch.workspace_id,
      do: {:cont, fresh(socket)},
      else: {:cont, watch(socket)}
  end

  defp on_event(_event, _params, socket), do: {:cont, fresh(socket)}

  defp on_info(:schema_catalog_changed, socket), do: {:halt, read(socket)}
  defp on_info(_message, socket), do: {:cont, fresh(socket)}

  # Listen to the topics of the workspace the socket is in now, and read.
  defp watch(socket) do
    workspace_id = workspace_id(socket)
    previous = socket.assigns.schema_watch

    if previous do
      Enum.each(
        SchemaChanges.topics(previous.workspace_id),
        &Phoenix.PubSub.unsubscribe(Barkpark.PubSub, &1)
      )
    end

    Enum.each(SchemaChanges.topics(workspace_id), &Phoenix.PubSub.subscribe(Barkpark.PubSub, &1))
    socket |> assign(:schema_watch, %{workspace_id: workspace_id}) |> read()
  end

  defp fresh(socket) do
    if now() - socket.assigns.schema_watch.read_at < @ttl_ms, do: socket, else: read(socket)
  end

  defp read(socket) do
    watch =
      Map.merge(socket.assigns.schema_watch, %{
        version: SchemaCatalogCache.version(),
        read_at: now()
      })

    assign(socket, :schema_watch, watch)
  end

  defp workspace_id(socket) do
    case socket.assigns[:current_workspace] do
      %{id: id} when is_binary(id) -> id
      _none -> nil
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
end
