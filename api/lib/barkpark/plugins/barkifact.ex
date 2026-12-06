defmodule Barkpark.Plugins.Barkifact do
  @moduledoc """
  Barkifact: web pages an agent or a person publishes into a project and opens
  through a link (plan: `claude-shared/lead/barkifact/P1.md`).

  A page is a document of the plugin-owned type `barkifact`. Every publish is
  a revision, so the version list IS the revision list. The page's code runs
  only inside a sandboxed frame on its own origin, the sandbox host
  (`BarkparkWeb.SandboxHost`), and never on the Studio host.

  ## What this plugin owns (the product-era contract)

    * `priv/plugins/barkifact/` — the manifest and the `barkifact` schema.
    * `lib/barkpark/plugins/barkifact.ex` and `lib/barkpark/plugins/barkifact/`
      — this module and everything it calls.
    * `test/barkpark/plugins/barkifact/` — its tests, including the contract
      test that checks the five product-era rules.

  Core calls none of it by name. It talks to core only through
  `Barkpark.Plugin` callbacks.

  ## Off by default

  `default_enabled?/0` is `false`: no workspace surfaces Barkifacts until an
  admin turns them on (`Barkpark.Plugins.Enablement`). `Config.enabled_for?/1`
  is the one predicate every Barkifact route will ask. It also refuses a box
  whose Studio session cookie is not `Secure` (no `PHX_SCHEME=https`): the
  `__Host-` cookie is a condition of serving pages on the same site.

  ## Private, and written only by the plugin

    * The schema is `owner_scoped`: the row ACL (`Content.Scope.scope_to_owner`)
      hides another person's pages from query, search, edges, export,
      analytics and listen. The title is stored as `pageTitle`, because
      `title` is a column every caller may filter on.
    * Every content field is `visibility: "private"`, so even an owned row a
      non-admin reads through the generic API comes back redacted.
    * `Barkifact.Guard` refuses every write, delete and unpublish of type
      `barkifact` that the plugin itself did not start: the raw mutate door,
      the generic writer, Studio's desk and `bp doc` all get a refusal. Delete
      is a one-way door, done only from the Studio pane by a person.
  """

  use Barkpark.Plugin, manifest_path: "../../../priv/plugins/barkifact/plugin.json"

  alias Barkpark.Content.SchemaDefinition
  alias Barkpark.Plugins.Barkifact.Guard

  @type_name "barkifact"

  @doc "The document type this plugin owns."
  def type_name, do: @type_name

  @impl Barkpark.Plugin
  def default_enabled?, do: false

  @impl Barkpark.Plugin
  def owned_schema_types, do: [@type_name]

  @impl Barkpark.Plugin
  def register_schemas(_opts) do
    raw =
      schemas_dir()
      |> Path.join("barkifact.json")
      |> File.read!()
      |> Jason.decode!()

    [
      %SchemaDefinition{
        name: Map.fetch!(raw, "name"),
        title: Map.get(raw, "title"),
        icon: Map.get(raw, "icon"),
        visibility: Map.get(raw, "visibility", "private"),
        owner_scoped: Map.get(raw, "owner_scoped", true),
        fields: Map.get(raw, "fields", []),
        dataset: "production"
      }
    ]
  end

  @impl Barkpark.Plugin
  def register_routes(_ctx) do
    api = Barkpark.Plugins.Barkifact.Web.ApiController

    [
      {:post, "/barkifacts", api, :publish, auth: :token},
      {:get, "/barkifacts", api, :index, auth: :token},
      {:get, "/barkifacts/:id", api, :show, auth: :token},
      {:get, "/barkifacts/:id/versions", api, :versions, auth: :token},
      {:delete, "/barkifacts/:id", api, :delete, auth: :token},
      {:get, "/a/:id", Barkpark.Plugins.Barkifact.Web.ShellController, :show,
       auth: :browser_root},
      {:live, "/barkifacts", Barkpark.Plugins.Barkifact.Web.PaneLive, :index, auth: :none},
      {:live, "/barkifacts/:id", Barkpark.Plugins.Barkifact.Web.PaneLive, :show, auth: :none}
    ]
  end

  @impl Barkpark.Plugin
  def sandbox_host_handler, do: Barkpark.Plugins.Barkifact.Web.Frame

  @impl Barkpark.Plugin
  def cli_commands, do: Barkpark.Plugins.Barkifact.CLI.commands()

  @impl Barkpark.Plugin
  def mutate_door_fences do
    [
      {:before_rev, Guard, :refuse_raw_mutation},
      {:after_claim, Guard, :refuse_raw_mutation}
    ]
  end

  @impl Barkpark.Plugin
  def pre_write_fences, do: [{Guard, :refuse_foreign_write}]

  @impl Barkpark.Plugin
  def pre_publish_fences, do: [{:in_transaction, Guard, :same_rev_in_transaction}]

  @impl Barkpark.Plugin
  def lifecycle_hooks do
    %{
      before_delete: [&Guard.before_delete/1],
      before_unpublish: [&Guard.before_unpublish/1]
    }
  end

  defp schemas_dir do
    :barkpark
    |> :code.priv_dir()
    |> to_string()
    |> Path.join("plugins/barkifact/schemas")
  end
end
