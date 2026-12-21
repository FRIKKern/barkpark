defmodule Barkpark.Plugins.Quiz do
  @moduledoc """
  Hyperquiz — thin plugin wiring for the live-quiz engine in `Barkpark.Quiz.*`
  (the split-surface game: `/quiz/host/:pin` projector + `/quiz/play/:pin` phone
  input, server-authoritative realtime over per-room GenServers; design epic
  `hyperquiz-epic`, charter `.claude/workflows/bp-hyperquiz-charter.md`).

  The tasks.ex / bulldocs.ex / pulse.ex precedent — core owns the machinery
  (`Barkpark.Quiz.*` engine, `BarkparkWeb.Quiz{Host,Play}Live` surfaces,
  `BarkparkWeb.Quiz{Socket,Channel}`), the plugin owns the MOUNTING. Charter
  Decision D: the branch hardwired its supervision children into
  `application.ex` and its routes into `router.ex` — exactly the
  plugins-off-doctrine violation. This module absorbs both through the plugin
  callbacks, and since 2.2b of the core and add-ons plan its socket too:
  `endpoint.ex` names no plugin.

  What this module contributes:

    * `register_workers/1` — the three supervision children the game needs: a
      unique Registry over room-PIN keys, the DynamicSupervisor rooms start
      under (lazily on first join; a `max_children` DoS backstop), and the P4
      live-edit `Barkpark.Quiz.Bridge`. Precedent: pulse.ex:75. Started at boot
      for every INSTALLED plugin (disk-discovered) regardless of per-workspace
      surfacing — see `Barkpark.Plugins.Enablement` moduledoc.
    * `register_routes/1` — the two public, anonymous LiveViews on the
      `:public_root` bucket with the quiz root layout (no Studio chrome). The
      host router auto-injects these via `plugin_routes(scope: :public_root)`
      (router.ex ~:883), so ZERO router.ex edits. Precedent: bulldocs.ex:116.
    * `sockets/0` — the anonymous player socket at `/quiz`, mounted by
      `BarkparkWeb.Endpoint.PluginSockets` only while this plugin is on.
    * `register_schemas/1` — the private `quiz` document type, so
      `Plugins.Bootstrap` upserts it at boot and quizzes are authored in the
      generic Studio editor. This REPLACES the branch's dead
      `Barkpark.Quiz.Content.register_schema/1` (never wired to boot).

  With the plugin off, nothing of it is left: no workers, no routes and no
  `/quiz` socket.
  """

  use Barkpark.Plugin, manifest_path: "../../../priv/plugins/quiz/plugin.json"

  alias Barkpark.Content.SchemaDefinition
  alias Barkpark.Quiz.Content

  # A live-quiz surface is a demo the workspace WANTS visible — surface it in the
  # main structure by default (unlike the ops/integration plugins that default
  # OFF). Routes/workers/schemas mount regardless of this flag (it only gates
  # per-workspace SURFACING — Enablement moduledoc); this keeps the `quiz` schema
  # node in front of authors without an admin toggle.
  @impl Barkpark.Plugin
  def default_enabled?, do: true

  # The three children the branch hardwired into application.ex, moved here so a
  # disabled/absent quiz plugin supervises nothing. Order matters: the Registry
  # and RoomSupervisor must exist before the Bridge (which drives rooms). NOTE:
  # application.ex splices plugin workers BEFORE the host Phoenix.PubSub child,
  # so the Bridge defers its PubSub subscribe (see bridge.ex init/1).
  @impl Barkpark.Plugin
  def register_workers(_ctx) do
    [
      # Per-room in-memory sessions keyed by room PIN. Rooms register here on
      # first join and self-stop when idle (Barkpark.Quiz.Room @empty_idle_ms).
      {Registry, keys: :unique, name: Barkpark.Quiz.RoomRegistry},
      # Rooms start lazily under this supervisor (restart: :temporary — a crashed
      # room is gone, the next join starts fresh). max_children is a memory-DoS
      # backstop: an anonymous join can start a room for any PIN.
      {DynamicSupervisor,
       name: Barkpark.Quiz.RoomSupervisor, strategy: :one_for_one, max_children: 10_000},
      # P4 live-edit bridge: subscribes to document mutations and re-applies a
      # changed quiz into the rooms bound to it.
      Barkpark.Quiz.Bridge
    ]
  end

  # The public, anonymous split-surface LiveViews. `:public_root` gives each its
  # own quiz root layout at the host top-level scope with no Studio chrome —
  # players join a room by PIN, no auth on_mount. The `:index` action is nominal
  # (the LiveViews read `:pin` in mount, not the action).
  @impl Barkpark.Plugin
  def register_routes(_ctx) do
    [
      {:live, "/quiz/host/:pin", BarkparkWeb.QuizHostLive, :index,
       auth: :public_root, root_layout: {BarkparkWeb.Layouts, :quiz}},
      {:live, "/quiz/play/:pin", BarkparkWeb.QuizPlayLive, :index,
       auth: :public_root, root_layout: {BarkparkWeb.Layouts, :quiz}}
    ]
  end

  # The player socket: ANONYMOUS (no token; players join a room by PIN with a
  # nickname) and carrying QuizChannel on "quiz:room:<pin>". It takes the
  # endpoint's check_origin allowlist (no per-socket override, Past-Mistake-#11).
  @impl Barkpark.Plugin
  def sockets, do: [{"/quiz", BarkparkWeb.QuizSocket, websocket: true, longpoll: false}]

  # The desk entry that keeps quizzes authorable. Without it a workspace with no
  # quiz yet had NO way to create one: the …Rest census only lists types that
  # already hold documents, and the generic Content group rejects plugin-owned
  # types. Gated on the schema existing in the dataset (tickets.ex precedent).
  @impl Barkpark.Plugin
  def desk_items(dataset), do: desk_items_for(schema_present?("quiz", dataset))

  # A workspace-scoped desk build skips the unscoped presence probe, which
  # asks whether ANY workspace has a `quiz` schema in the dataset. The host
  # gate (`Structure.scope_plugin_nodes/4`) decides `quiz` against the
  # caller's own catalog. Same rule as `Barkpark.Plugins.Tasks`
  # (task-90c3a512181b8537). With no scope this is exactly `desk_items/1`.
  @impl Barkpark.Plugin
  def resolve_desk_items(prev, ctx) do
    items =
      if workspace_scoped?(ctx),
        do: desk_items_for(true),
        else: desk_items(Map.get(ctx, :dataset, "production"))

    prev ++ items
  end

  # Same truthiness test as the host gate (`Keyword.get(opts, :workspace_id)`).
  defp workspace_scoped?(%{scope: scope}) when is_list(scope),
    do: Keyword.get(scope, :workspace_id) not in [nil, false]

  defp workspace_scoped?(_ctx), do: false

  defp desk_items_for(true),
    do: [%{type: :document_list, label: "Quizzes", doc_type: "quiz", icon: "help-circle"}]

  defp desk_items_for(false), do: []

  # Failure-safe probe: no DB sandbox / no Repo (boot, registration-time
  # fingerprint) must never crash the desk — no schema reachable, no entry.
  defp schema_present?(name, dataset) do
    match?({:ok, _}, Barkpark.Content.get_schema(name, dataset))
  rescue
    _ -> false
  catch
    _, _ -> false
  end

  # "Host this quiz" in the Studio editor header (owner ruling #23,
  # task-f5d0ce5677e1c1d0). `/quiz/host` binds a stored quiz only with a host
  # link minted here (or a signed-in author session), so Studio is where a
  # host link comes from. Rendered only for a quiz in the Default workspace —
  # the one workspace the anonymous host door reads quizzes from — and opened
  # in a new tab so the editor stays put.
  @impl Barkpark.Plugin
  def resolve_doc_actions(prev, %{doc_type: "quiz", doc: %{doc_id: doc_id}} = ctx)
      when is_binary(doc_id) do
    if default_workspace?(Map.get(ctx, :workspace_id)) do
      prev ++
        [
          %{
            "name" => "quiz_host",
            "label" => "Host this quiz",
            "kind" => "link",
            "scope" => "editor_header",
            "opts" => %{
              "href" => Barkpark.Quiz.HostLink.path(doc_id),
              "class" => "btn btn-ghost btn-sm",
              "icon" => "external-link",
              "target" => "_blank",
              "rel" => "noopener"
            }
          }
        ]
    else
      prev
    end
  end

  def resolve_doc_actions(prev, _ctx), do: prev

  # nil = a flat (unscoped) Studio, which reads the Default workspace.
  defp default_workspace?(nil), do: true

  defp default_workspace?(ws_id) do
    match?(%{id: ^ws_id}, Barkpark.Tenancy.get_default_workspace())
  rescue
    _ -> false
  end

  # The `quiz` document type. PRIVATE visibility: the doc stores the correct
  # answer inline, so it must NOT be anonymously readable via the public content
  # API (the Room loads it server-side and broadcasts an answer-stripped
  # question). `Plugins.Bootstrap.register_all_schemas/0` upserts this at boot,
  # idempotent on (name, dataset).
  @impl Barkpark.Plugin
  def register_schemas(_opts) do
    s = Content.schema()

    [
      %SchemaDefinition{
        name: s.name,
        title: s.title,
        icon: s.icon,
        visibility: s.visibility,
        fields: s.fields,
        dataset: "production"
      }
    ]
  end
end
