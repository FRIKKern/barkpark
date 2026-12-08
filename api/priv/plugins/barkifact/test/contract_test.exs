defmodule Barkpark.Plugins.Barkifact.ContractTest do
  # Plugins-off: the contract tests exercise the installed Barkifact plugin.
  use Barkpark.DataCase, async: false

  @moduletag :requires_plugins

  alias Barkpark.{Content, Tenancy}
  alias Barkpark.Content.{SchemaDefinition, Validation}
  alias Barkpark.Plugins.{Barkifact, Bootstrap, Enablement, Manifest, Registry}

  import Barkpark.TenancyFixtures, only: [create_workspace!: 0, ensure_default_scope!: 0]

  test "the registry discovers one manifest and the bootstrap installs its private schema" do
    assert {:ok, %{module: Barkifact, manifest: manifest}} = Registry.lookup("barkifact")
    assert {:ok, ^manifest} = Manifest.validate(manifest)
    assert Barkifact.manifest() == manifest
    assert Barkpark.Plugin in Barkifact.__info__(:attributes)[:behaviour]
    assert manifest["capabilities"] == ["schemas", "routes"]
    assert manifest["workspace_capability"]

    assert [%SchemaDefinition{name: "barkifact", visibility: "private"} = declared] =
             Barkifact.register_schemas(dataset: "production")

    {workspace, project} = ensure_default_scope!()
    assert {:ok, 1} = Bootstrap.install_by_name("barkifact")
    assert {:ok, 1} = Bootstrap.install_by_name("barkifact")

    assert {:ok, installed} =
             Content.get_schema("barkifact", "production",
               workspace_id: workspace.id,
               project_id: project.id
             )

    assert installed.visibility == "private"
    assert installed.fields == declared.fields
    assert installed.initial_values == %{"visibility" => "private"}
    assert Barkifact.owned_schema_types() == ["barkifact"]
  end

  test "the plugin registers seven project API routes" do
    routes = Barkifact.register_routes(%{})
    assert length(routes) == 7

    assert Enum.all?(routes, fn {_, "/barkifacts" <> _, _, _, opts} ->
             opts[:auth] == :scoped_api_root
           end)
  end

  test "the plugin adds no workers, tabs, or commands" do
    assert Barkifact.register_workers(nil) == []
    assert Barkifact.oban_crontab() == []
    assert Barkifact.top_menu_entries() == []
    assert Barkifact.desk_items("production") == []
    assert Barkifact.sandbox_host_handler() == nil
    assert Barkifact.cli_commands() == []
  end

  test "a new workspace starts with Barkifact off and can turn it on and off" do
    workspace = create_workspace!()
    refute Barkifact.default_enabled?()
    refute Enablement.effective(nil)["barkifact"].enabled
    refute Enablement.effective(workspace.id)["barkifact"].enabled

    assert {:ok, _} =
             Tenancy.set_workspace_plugin_settings(workspace.id, %{
               "barkifact" => %{"enabled" => true}
             })

    assert Enablement.effective(workspace.id)["barkifact"].enabled

    assert {:ok, _} =
             Tenancy.set_workspace_plugin_settings(workspace.id, %{
               "barkifact" => %{"enabled" => false}
             })

    refute Enablement.effective(workspace.id)["barkifact"].enabled
  end

  test "schema validation accepts the document fields and rejects malformed values" do
    [schema] = Barkifact.register_schemas(dataset: "test")
    assert schema.dataset == "test"

    assert Enum.map(schema.fields, & &1["name"]) ==
             ~w(title description icon entry files capabilities contract typeRef visibility)

    attrs = %{
      "description" => "Transit arrivals",
      "icon" => "train",
      "entry" => "<title>Arrivals</title>",
      "files" => [%{"path" => "pages/index.html"}],
      "capabilities" => ["read"],
      "contract" => %{},
      "typeRef" => "arrivals",
      "visibility" => "workspace"
    }

    assert {:ok, ^attrs} = Validation.validate(attrs, "Arrivals", schema)
    manifest_attrs = %{attrs | "capabilities" => %{"read" => true}, "files" => []}
    assert {:ok, ^manifest_attrs} = Validation.validate(manifest_attrs, "Arrivals", schema)

    assert {:error, errors} =
             Validation.validate(
               %{attrs | "entry" => "", "files" => [], "visibility" => "public"},
               " ",
               schema
             )

    assert Map.keys(errors) |> Enum.sort() == ~w(entry title visibility)

    assert {:error, errors} =
             Validation.validate(
               %{
                 attrs
                 | "files" => [%{"path" => "/index.html"}]
               },
               "Arrivals",
               schema
             )

    assert Enum.any?(Map.keys(errors), &String.starts_with?(&1, "files"))
  end
end
