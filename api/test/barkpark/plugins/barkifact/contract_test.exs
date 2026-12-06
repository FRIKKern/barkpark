defmodule Barkpark.Plugins.Barkifact.ContractTest do
  @moduledoc """
  Barkifact passes the five plugin tests of `docs/contracts/product-era.md`:

    1. It owns its slice: its code and tests live in its own folders.
    2. It declares itself in one manifest.
    3. It talks to core only through the contract; core never calls it by name.
    4. Switching it off leaves no routes, processes, tabs or jobs.
    5. It uses the same contract as any other plugin (`Barkpark.Plugin`).

  Test 3's host half (no core file names a Barkifact module) is enforced for
  every plugin by `plugin_free_boot_test.exs` tier 5; this file checks the
  plugin half, so the two together cover both directions.
  """
  use ExUnit.Case, async: false

  alias Barkpark.Plugins.Barkifact
  alias Barkpark.Plugins.Barkifact.{Config, Guard}

  @api Path.expand("../../../..", __DIR__)
  @slice_lib Path.join(@api, "lib/barkpark/plugins/barkifact")
  @entry Path.join(@api, "lib/barkpark/plugins/barkifact.ex")
  @slice_priv Path.join(@api, "priv/plugins/barkifact")
  @slice_test Path.join(@api, "test/barkpark/plugins/barkifact")

  defp source_files(dir, exts \\ ~w(.ex .exs .heex)) do
    dir
    |> Path.join("**/*")
    |> Path.wildcard()
    |> Enum.filter(&(Path.extname(&1) in exts))
  end

  defp plugin_sources, do: [@entry | source_files(@slice_lib)]

  describe "1. it owns its slice" do
    test "every module named Barkpark.Plugins.Barkifact* is defined inside the slice" do
      outside =
        for file <- source_files(Path.join(@api, "lib")),
            not String.starts_with?(file, @slice_lib),
            file != @entry,
            File.read!(file) =~ ~r/defmodule\s+Barkpark\.Plugins\.Barkifact\b/,
            do: Path.relative_to(file, @api)

      assert outside == [], "Barkifact modules defined outside its slice: #{inspect(outside)}"
    end

    test "its tests live in its own test folder" do
      outside =
        for file <- source_files(Path.join(@api, "test")),
            not String.starts_with?(file, @slice_test),
            File.read!(file) =~ ~r/defmodule\s+Barkpark\.Plugins\.Barkifact\b/,
            do: Path.relative_to(file, @api)

      assert outside == []
      assert File.dir?(@slice_test)
    end
  end

  describe "2. one manifest" do
    test "priv/plugins/barkifact/plugin.json is valid and names this module" do
      manifest = @slice_priv |> Path.join("plugin.json") |> File.read!() |> Jason.decode!()

      assert {:ok, _} = Barkpark.Plugins.Manifest.validate(manifest)
      assert manifest["plugin_name"] == "barkifact"
      assert manifest["module"] == "Barkpark.Plugins.Barkifact"
      assert Barkifact.manifest()["plugin_name"] == "barkifact"
    end

    test "no other plugin manifest claims the name or the module" do
      others =
        for path <- Path.wildcard(Path.join(@api, "priv/plugins/*/plugin.json")),
            Path.dirname(path) != @slice_priv,
            m = path |> File.read!() |> Jason.decode!(),
            m["plugin_name"] == "barkifact" or m["module"] == "Barkpark.Plugins.Barkifact",
            do: path

      assert others == []
    end

    test "the schema file is the one the manifest names, and it is owner-scoped and private" do
      [%{"file" => file}] = Barkifact.manifest()["schemas"]
      raw = @slice_priv |> Path.join(file) |> File.read!() |> Jason.decode!()

      assert raw["name"] == "barkifact"
      assert raw["owner_scoped"] == true
      assert raw["visibility"] == "private"
      names = Enum.map(raw["fields"], & &1["name"])
      refute "title" in names, "title is a filterable column; the page title is pageTitle"
      assert Enum.all?(raw["fields"], &(&1["visibility"] == "private"))

      [schema] = Barkifact.register_schemas([])
      assert schema.name == "barkifact"
      assert schema.owner_scoped == true
      assert schema.visibility == "private"
    end
  end

  describe "3. it talks to core only through the contract" do
    test "no plugin file uses Barkpark.Repo or defines a BarkparkWeb module" do
      offenders =
        for file <- plugin_sources(),
            src = File.read!(file),
            src =~ ~r/\bBarkpark\.Repo\b/ or src =~ ~r/defmodule\s+BarkparkWeb\./,
            do: Path.relative_to(file, @api)

      assert offenders == []
    end

    test "it reaches no other plugin's modules" do
      offenders =
        for file <- plugin_sources(),
            src = File.read!(file),
            [_, name] <- Regex.scan(~r/Barkpark\.Plugins\.([A-Z][A-Za-z]+)/, src),
            name not in ~w(Barkifact Enablement Registry Manifest),
            do: {Path.relative_to(file, @api), name}

      assert offenders == []
    end
  end

  describe "4. switched off, it leaves nothing running" do
    test "it is off in a fresh workspace" do
      refute Barkifact.default_enabled?()
    end

    test "every route is a plugin web module on the token, browser_root or public bucket" do
      # The routes are compiled in for every installed plugin; the controller's
      # first plug asks Config.enabled_for?/1, which is strictly false unless
      # the workspace turned Barkifact on (api_test.exs drives it end to end).
      for {_kind, path, mod, _action, opts} <- Barkifact.register_routes(%{}) do
        assert String.starts_with?(inspect(mod), "Barkpark.Plugins.Barkifact.Web.")

        assert opts[:auth] in [:token, :browser_root, :none],
               "#{path} is on #{inspect(opts[:auth])}"
      end
    end

    test "it starts no process and schedules no job" do
      assert Barkifact.register_workers(%{}) == []
      assert Barkifact.oban_crontab() == []
    end

    test "it adds no tab or desk item of its own in P1" do
      assert Barkifact.top_menu_entries() == []
      assert Barkifact.desk_items("production") == []
    end

    test "no workspace id means off; so does a box without a sandbox host" do
      refute Config.enabled_for?(nil)
      refute Config.enabled_for?(123)

      prior = Application.get_env(:barkpark, :sandbox_host)
      Application.put_env(:barkpark, :sandbox_host, nil)

      try do
        refute Config.box_ready?()
      after
        Application.put_env(:barkpark, :sandbox_host, prior)
      end
    end
  end

  describe "5. the same contract as every plugin" do
    test "it is a Barkpark.Plugin" do
      behaviours =
        Barkifact.module_info(:attributes)
        |> Keyword.get_values(:behaviour)
        |> List.flatten()

      assert Barkpark.Plugin in behaviours
    end

    test "its guards ride core's generic seams, not a core edit" do
      assert {:before_rev, Guard, :refuse_raw_mutation} in Barkifact.mutate_door_fences()
      assert {:after_claim, Guard, :refuse_raw_mutation} in Barkifact.mutate_door_fences()
      assert {Guard, :refuse_foreign_write} in Barkifact.pre_write_fences()
      assert {:in_transaction, Guard, :same_rev_in_transaction} in Barkifact.pre_publish_fences()

      hooks = Barkifact.lifecycle_hooks()
      assert is_list(hooks[:before_delete]) and hooks[:before_delete] != []
      assert is_list(hooks[:before_unpublish]) and hooks[:before_unpublish] != []
    end
  end
end
