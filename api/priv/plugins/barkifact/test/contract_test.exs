defmodule Barkpark.Plugins.Barkifact.ContractTest do
  # Plugins-off: the contract tests exercise the installed Barkifact plugin.
  use Barkpark.DataCase, async: false

  @moduletag :requires_plugins
  @unicode_blanks ["\u3000", "\u2003", "\u00A0"]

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

  test "the plugin advertises exactly its nine project API routes" do
    {routes, browser} =
      Enum.split_with(Barkifact.register_routes(%{}), fn {_, _, _, _, opts} ->
        opts[:auth] == :scoped_api_root
      end)

    assert length(routes) == 9

    # Studio confirmation and the shell use the browser pipelines.
    assert [
             {:get, "/barkifacts", Barkifact.DeleteConfirmation, :index, [auth: :public]},
             {:get, "/barkifacts/:id/delete", Barkifact.DeleteConfirmation, :show,
              [auth: :public]},
             {:post, "/barkifacts/:id/delete", Barkifact.DeleteConfirmation, :confirm,
              [auth: :public]},
             {:get, "/a/:id", Barkifact.Shell, :show, [auth: :browser_root]},
             # `log: false`: the frame path carries a capability token.
             {:get, "/a/:id/frame/:token/*path", Barkifact.Shell, :frame,
              [auth: :browser_root, log: false]}
           ] = browser

    for route <- browser, elem(route, 4)[:auth] == :browser_root do
      assert BarkparkWeb.Router.Plugins.check_browser_root!(route) == :ok
    end

    assert Enum.all?(routes, fn {_, "/barkifacts" <> _, _, _, opts} ->
             opts[:auth] == :scoped_api_root
           end)

    commands = Barkifact.cli_commands()
    assert length(commands) == 9

    assert MapSet.new(commands, &{&1.http.method, &1.http.path_template}) ==
             MapSet.new(routes, fn {method, path, _, _, _} ->
               {method |> Atom.to_string() |> String.upcase(),
                "/v1" <> String.replace_suffix(path, "/*path", "/:path")}
             end)

    for command <- commands do
      assert command.scoped_prefix == "/w/:workspace_slug/p/:project_slug"
      assert command.writes == command.http.method in ["POST", "PUT"]
      write_tier = command.writes || command.verb == "delete"
      assert command.auth_tier == if(write_tier, do: "scoped_write", else: "scoped_read")
    end
  end

  test "OpenAPI describes the project API's JSON bodies, dataset and returned statuses" do
    root = "/w/{workspace_slug}/p/{project_slug}/v1/barkifacts"
    spec = Barkpark.Api.OpenApi.spec()
    paths = spec["paths"]
    assert Map.keys(paths[root]) |> Enum.sort() == ~w(get post)
    assert Map.keys(paths[root <> "/{id}"]) |> Enum.sort() == ~w(delete get put)

    for {suffix, method, status, schema} <- [
          {"", "post", "201", "Receipt"},
          {"", "get", "200", "List"},
          {"/{id}", "put", "200", "Receipt"},
          {"/{id}", "delete", "202", "DeleteConfirmation"},
          {"/{id}/rollback", "post", "200", "Receipt"},
          {"/{id}/versions", "get", "200", "Versions"}
        ] do
      operation = paths[root <> suffix][method]

      assert %{"$ref" => "#/components/schemas/Barkifact" <> ^schema} =
               get_in(operation, ["responses", status, "content", "application/json", "schema"])
    end

    for {method, suffix} <- [
          {"get", ""},
          {"post", ""},
          {"get", "/{id}"},
          {"put", "/{id}"},
          {"delete", "/{id}"},
          {"get", "/{id}/files"},
          {"get", "/{id}/versions"},
          {"post", "/{id}/rollback"},
          {"get", "/{id}/revisions/{rev}/files/{path}"}
        ] do
      operation = paths[root <> suffix][method]
      assert %{"in" => "query"} = Enum.find(operation["parameters"], &(&1["name"] == "dataset"))
      assert operation["responses"]["404"]
    end

    assert paths[root]["get"]["responses"]["422"]
    assert paths[root]["post"]["responses"]["422"]
    assert paths[root]["post"]["responses"]["200"]
    assert paths[root <> "/{id}/rollback"]["post"]["responses"]["409"]

    for {suffix, method, component, required} <- [
          {"", "post", "PublishInput", []},
          {"/{id}", "put", "UpdateInput", ["ifRev"]}
        ] do
      assert %{"application/json" => %{"schema" => %{"$ref" => ref}}} =
               paths[root <> suffix][method]["requestBody"]["content"]

      assert ref == "#/components/schemas/Barkifact" <> component
      schemas = spec["components"]["schemas"]
      input = schemas["Barkifact" <> component]
      assert input["required"] == required

      assert input["properties"]["contract"]["anyOf"] == [
               %{"$ref" => "#/components/schemas/BarkifactContractInput"},
               %{"type" => "null"}
             ]

      contract = schemas["BarkifactContractInput"]
      assert :ok = ExJsonSchema.Validator.validate(contract, %{"version" => "1.0.0"})
      assert {:error, _} = ExJsonSchema.Validator.validate(contract, %{"version" => 1})
      assert {:error, _} = ExJsonSchema.Validator.validate(contract, %{"version" => "1.0.0\n"})
    end

    assert %{"$ref" => "#/components/schemas/BarkifactConflict"} =
             get_in(paths, [
               root <> "/{id}",
               "put",
               "responses",
               "409",
               "content",
               "application/json",
               "schema"
             ])
  end

  test "OpenAPI accepts legacy capability names in detail and restricts writes to db" do
    schemas = Barkpark.Api.OpenApi.spec()["components"]["schemas"]

    schema_for = fn component ->
      [%{"$ref" => "#/components/schemas/" <> ref}, %{"type" => "null"}] =
        schemas["Barkifact" <> component]["properties"]["capabilities"]["anyOf"]

      Map.fetch!(schemas, ref)
    end

    detail = schema_for.("Detail")

    for value <- [["network", "db"], %{"capabilities" => ["network", "db"], "network" => true}] do
      assert :ok = ExJsonSchema.Validator.validate(detail, value)
    end

    for component <- ["PublishInput", "UpdateInput"] do
      %{"oneOf" => [array, object]} = schema_for.(component)
      items = %{"type" => "string", "enum" => ["db"]}
      assert array["items"] == items
      assert get_in(object, ["properties", "capabilities", "items"]) == items
    end
  end

  test "the plugin adds no workers or tabs, and serves the sandbox host with its frame" do
    assert Barkifact.register_workers(nil) == []
    assert Barkifact.oban_crontab() == []
    assert Barkifact.top_menu_entries() == []
    assert Barkifact.desk_items("production") == []
    assert Barkifact.sandbox_host_handler() == Barkifact.Frame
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

  describe "document schema" do
    setup do
      [schema] = Barkifact.register_schemas(dataset: "test")
      %{schema: schema}
    end

    test "rejects a title made of Unicode whitespace", %{schema: schema} do
      for blank <- @unicode_blanks do
        assert {:error, %{"title" => _}} = Validation.validate(document(%{}), blank, schema)
      end
    end

    test "stores an HTML fragment in Entry", %{schema: schema} do
      assert schema.dataset == "test"

      assert Enum.map(schema.fields, & &1["name"]) ==
               ~w(title description icon entry files capabilities contract typeRef visibility)

      attrs = document(%{"entry" => "<p>Hello</p>"})
      assert {:ok, ^attrs} = Validation.validate(attrs, "Arrivals", schema)
      assert %{"title" => "Entry"} = Enum.find(schema.fields, &(&1["name"] == "entry"))

      # New versions store index.html as the first file and leave Entry out.
      assert {:ok, _} = Validation.validate(Map.delete(attrs, "entry"), "Arrivals", schema)

      for invalid <- ["", 42] do
        assert {:error, %{"entry" => _}} =
                 Validation.validate(document(%{"entry" => invalid}), "Arrivals", schema)
      end
    end

    test "accepts a capabilities manifest with database rules", %{schema: schema} do
      for rules <- [
            %{"read" => ["arrivals"], "write" => []},
            %{"write" => ["arrivals"]},
            %{"read" => ["\u00A0arrivals\u2003"], "write" => ["ankomster_ø"]},
            %{"read" => []},
            %{}
          ] do
        attrs = document(%{"capabilities" => %{"capabilities" => ["db"], "db" => rules}})

        assert {:ok, ^attrs} = Validation.validate(attrs, "Arrivals", schema)
      end
    end

    test "rejects malformed database rules", %{schema: schema} do
      for rules <- [
            %{"read" => 42, "write" => []},
            %{"read" => "arrivals"},
            %{"write" => %{"type" => "arrivals"}},
            %{"read" => ["arrivals", 42]},
            %{"write" => [nil]},
            %{"read" => [""]},
            %{"write" => ["  "]},
            %{"read" => [], "delete" => ["arrivals"]}
          ] do
        attrs = document(%{"capabilities" => %{"capabilities" => ["db"], "db" => rules}})

        assert match?(
                 {:error, %{"capabilities" => _}},
                 Validation.validate(attrs, "Arrivals", schema)
               ),
               "invalid database rules were accepted: #{inspect(rules)}"
      end
    end

    test "rejects database rules made of Unicode whitespace", %{schema: schema} do
      for operation <- ~w(read write), blank <- ["\u00A0", "\u2003", "\u0085 \t\u202F\u3000"] do
        db = %{operation => ["arrivals", blank]}
        attrs = document(%{"capabilities" => %{"capabilities" => ["db"], "db" => db}})

        assert match?(
                 {:error, %{"capabilities" => _}},
                 Validation.validate(attrs, "Arrivals", schema)
               ),
               "accepted a whitespace-only #{operation} rule: #{inspect(blank)}"
      end
    end

    test "accepts a list of declared capability names", %{schema: schema} do
      attrs = document(%{"capabilities" => ["db"]})
      assert {:ok, ^attrs} = Validation.validate(attrs, "Arrivals", schema)
    end

    test "rejects invalid capabilities manifests", %{schema: schema} do
      for invalid <- [
            ["unknown"],
            ["db", "db"],
            [42],
            %{"capabilities" => ["unknown"]},
            "db",
            %{"capabilities" => "db"},
            %{"capabilities" => [42]},
            %{"capabilities" => [""]},
            %{"capabilities" => ["db", "db"]},
            %{"db" => "read"},
            %{"unknown" => true}
          ] do
        assert {:error, %{"capabilities" => _}} =
                 Validation.validate(document(%{"capabilities" => invalid}), "Arrivals", schema)
      end
    end

    test "rejects a capability made of Unicode whitespace", %{schema: schema} do
      for blank <- @unicode_blanks do
        attrs = document(%{"capabilities" => %{"capabilities" => ["db", blank]}})

        assert {:error, %{"capabilities" => _}} = Validation.validate(attrs, "Arrivals", schema)
      end
    end

    test "accepts text and asset files, including a zero-byte text file", %{schema: schema} do
      text = file(%{"size" => 0, "text" => ""})

      asset =
        file(%{
          "path" => "images/cover.jpg",
          "contentType" => "image/jpeg",
          "assetRef" => "cover"
        })
        |> Map.delete("text")

      attrs = document(%{"files" => [text, asset]})
      assert {:ok, ^attrs} = Validation.validate(attrs, "Arrivals", schema)
    end

    test "rejects an asset reference made of Unicode whitespace", %{schema: schema} do
      for blank <- @unicode_blanks do
        asset = file(%{"assetRef" => blank}) |> Map.delete("text")
        attrs = document(%{"files" => [asset]})

        assert {:error, %{"files" => _}} = Validation.validate(attrs, "Arrivals", schema)
      end
    end

    test "rejects invalid or incomplete file records", %{schema: schema} do
      invalid_files =
        [
          nil,
          file(%{"path" => "/main.js"}),
          file(%{"path" => "scripts/../main.js"}),
          file(%{"path" => "scripts/main\0.js"}),
          file(%{"path" => 3}),
          file(%{"contentType" => "javascript"}),
          file(%{"contentType" => "text/"}),
          file(%{"contentType" => 3}),
          file(%{"size" => -1}),
          file(%{"size" => 1.5}),
          file(%{"size" => "1"}),
          file(%{"text" => false}),
          file(%{"text" => nil}),
          file(%{"assetRef" => "cover"}),
          file(%{"assetRef" => nil}),
          file(%{"assetRef" => 3}) |> Map.delete("text")
        ] ++ Enum.map(~w(path contentType size text), &Map.delete(file(), &1))

      for invalid <- invalid_files do
        attrs = document(%{"files" => [invalid]})

        assert match?({:error, %{"files" => _}}, Validation.validate(attrs, "Arrivals", schema)),
               "invalid file was accepted: #{inspect(invalid)}"
      end
    end

    test "rejects duplicate paths even when file contents differ", %{schema: schema} do
      attrs = document(%{"files" => [file(), file(%{"text" => "other"})]})
      assert {:error, %{"files" => _}} = Validation.validate(attrs, "Arrivals", schema)
    end

    test "requires a runtime contract version", %{schema: schema} do
      attrs = document(%{"contract" => %{"version" => "1.2.3"}})

      assert {:error, %{"contract" => _}} =
               Validation.validate(Map.delete(attrs, "contract"), "Arrivals", schema)

      for invalid <- [%{}, %{"version" => ""}, %{"version" => "1.2"}, %{"version" => 1}, "1.2.3"] do
        assert {:error, %{"contract" => _}} =
                 Validation.validate(document(%{"contract" => invalid}), "Arrivals", schema)
      end

      assert {:ok, ^attrs} = Validation.validate(attrs, "Arrivals", schema)
    end

    test "rejects a blank title, an empty file list, and unknown visibility", %{schema: schema} do
      attrs = document(%{"files" => [], "visibility" => "public"})

      assert {:error, %{"title" => _, "files" => _, "visibility" => _}} =
               Validation.validate(attrs, " ", schema)
    end
  end

  defp document(overrides) do
    Map.merge(
      %{
        "description" => "Transit arrivals",
        "icon" => "train",
        "entry" => "<p>Hello</p>",
        "files" => [file()],
        "capabilities" => %{},
        "contract" => %{"version" => "1.0.0"},
        "typeRef" => "arrivals",
        "visibility" => "workspace"
      },
      overrides
    )
  end

  defp file(overrides \\ %{}) do
    Map.merge(
      %{
        "path" => "scripts/main.js",
        "contentType" => "text/javascript",
        "size" => 5,
        "text" => "hello"
      },
      overrides
    )
  end
end
