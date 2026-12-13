defmodule Barkpark.Plugins.Bootstrap do
  @moduledoc """
  Boot-time installer for plugin-declared schemas.

  Walks `Barkpark.Plugins.Registry.all/0`, calls each plugin module's
  `register_schemas/1` callback, and persists every emitted
  `%Barkpark.Content.SchemaDefinition{}` via
  `Barkpark.Content.upsert_schema/2`.

  Idempotent against the `(:name, :dataset)` composite unique index on
  `schema_definitions` — re-running this function on an already-bootstrapped
  database performs `Repo.update` for existing rows and returns the same
  `:ok` count with zero new inserts.

  Safe: per-plugin `try/rescue` keeps a single bad plugin from killing the
  whole sweep. The bootstrap function NEVER raises — failures are logged
  via `Logger.warning` / `Logger.error` and surfaced in the return tuple.

  Two callers expected:

    * `Barkpark.Application.start/2` post-boot Task (auto-install on every
      server start)
    * `priv/repo/seeds.exs` (so `mix ecto.reset` produces a fully populated
      DB, including plugin-declared schemas alongside the v1 seeds)

  Both invoke the same `register_all_schemas/0` so behaviour stays in sync.

  Covers boot-time-registered plugins only. If a future feature dynamically
  calls `Plugins.Registry.register/2` after boot, an operator must invoke
  `register_all_schemas/0` again from a remote console for the new plugin's
  schemas to land.
  """

  import Ecto.Query
  require Logger

  alias Barkpark.Content
  alias Barkpark.Content.SchemaDefinition
  alias Barkpark.Plugins.Registry
  alias Barkpark.Plugins.RunStatus
  alias Barkpark.Repo
  alias Barkpark.Tenancy

  @drop_keys [:__meta__, :id, :inserted_at, :updated_at]

  @doc """
  Walks the plugin registry and upserts every schema each plugin declares.

  Returns:
    * `{:ok, count}` when every upsert succeeded — `count` is the number of
      schema rows installed or refreshed.
    * `{:error, errors}` when any plugin or upsert failed — `errors` is a
      list of `{plugin_name :: String.t(), reason :: term()}` pairs.
      Successful upserts in the same sweep still landed in the DB.

  Idempotent: re-invoke freely. Each call routes through
  `Content.upsert_schema/2`, which reads first and updates existing rows in
  place (no duplicate inserts, no constraint violations).
  """
  @spec register_all_schemas() ::
          {:ok, non_neg_integer()} | {:error, [{String.t(), term()}]}
  def register_all_schemas do
    scope = default_scope()
    plugins = Registry.all()

    {ok_count, errors} =
      Enum.reduce(plugins, {0, []}, fn plugin, {ok_acc, err_acc} ->
        case install_for_plugin(plugin, scope) do
          {:ok, n} -> {ok_acc + n, err_acc}
          {:error, reason} -> {ok_acc, [{plugin.name, reason} | err_acc]}
        end
      end)

    case errors do
      [] -> {:ok, ok_count}
      _ -> {:error, Enum.reverse(errors)}
    end
  end

  # Resolve the Default Workspace/Project so bootstrap-registered plugin schemas
  # land under the same tenant as the v1 seeds. Returns
  # `{workspace_id, project_id}` or `{nil, nil}` when the backfill hasn't run —
  # in which case scope stamping is a no-op and the schema lands unscoped
  # (matching legacy pre-tenancy behaviour). Read-only; never raises — a missing
  # tenancy table (boot before the tenancy migration) degrades to unscoped.
  defp default_scope do
    case Tenancy.get_default_workspace() do
      nil ->
        {nil, nil}

      ws ->
        project_id =
          case Tenancy.get_default_project() do
            nil -> nil
            project -> project.id
          end

        {ws.id, project_id}
    end
  rescue
    e ->
      Logger.warning(
        "Plugins.Bootstrap: could not resolve Default tenancy scope — schemas land unscoped: #{Exception.message(e)}"
      )

      {nil, nil}
  end

  @doc """
  Looks up `plugin_name` in the registry and runs `register_schemas/1`
  against just that plugin. Used by the plugin admin LV to power the
  per-plugin Reload button.

  Returns the same shape as `register_all_schemas/0`'s per-plugin result:
  `{:ok, count}` or `{:error, reason}`. The result is also recorded into
  `Barkpark.Plugins.RunStatus` keyed by plugin name.
  """
  @spec install_by_name(String.t()) :: {:ok, non_neg_integer()} | {:error, term()}
  def install_by_name(plugin_name) when is_binary(plugin_name) do
    case Registry.lookup(plugin_name) do
      {:ok, entry} -> install_for_plugin(entry, default_scope())
      :error -> {:error, :unknown_plugin}
    end
  end

  # ─── Per-plugin install ────────────────────────────────────────────────

  @doc """
  Runs the given plugin's `register_schemas/1` callback and upserts every
  emitted schema. Public so the plugin admin LV can call it directly for
  one plugin without re-walking the whole registry.

  Records the result into `RunStatus` under `:bootstrap`, and the schema type
  names it installed under `:schemas` — the pair
  `Barkpark.Plugins.Census.take/1` reads to report which plugins actually
  registered in a booted image.
  """
  @spec install_for_plugin(map(), {binary() | nil, binary() | nil}) ::
          {:ok, non_neg_integer()} | {:error, term()}
  def install_for_plugin(plugin, scope \\ {nil, nil})

  def install_for_plugin(%{name: name, module: module}, scope) do
    {result, installed} = do_install_for_plugin(name, module, scope)
    RunStatus.record(:bootstrap, name, result)
    RunStatus.record(:schemas, name, installed)
    result
  end

  # Returns `{result, installed}` where `result` is the caller-facing
  # `{:ok, count} | {:error, reason}` (UNCHANGED — public contract) and
  # `installed` is the census payload:
  # `%{names: [schema_type_name], detail: :installed | :module_not_loaded |
  # :no_callback}`.
  #
  # WHY THE NAMES ARE RECORDED SEPARATELY. The `{:ok, count}` result cannot
  # distinguish a plugin that installed the RIGHT two schemas from one that
  # installed two wrong ones, and `{:ok, 0}` from an unloadable module reads
  # identically to `{:ok, 0}` from a plugin that legitimately declares none —
  # which is exactly the silent death `Barkpark.Plugins.Census` exists to
  # expose. The degradation behaviour itself is deliberately untouched here:
  # this records what happened, it does not change what happens.
  defp do_install_for_plugin(name, module, scope) do
    cond do
      not Code.ensure_loaded?(module) ->
        Logger.warning(
          "Plugins.Bootstrap: plugin #{inspect(name)} module #{inspect(module)} failed to load — skipping"
        )

        {{:ok, 0}, %{names: [], detail: :module_not_loaded}}

      not function_exported?(module, :register_schemas, 1) ->
        {{:ok, 0}, %{names: [], detail: :no_callback}}

      true ->
        # ── DISPOSITION: THIS RESCUE STAYS A LOGGED DEGRADATION ──────────────
        # task-a6ef8e3b2c78054f criterion 4 asked for the call to be recorded
        # either way. It is: a plugin raising in `register_schemas/1` is
        # logged and skipped, and boot continues. It does NOT become a boot
        # refusal. Three reasons, in order of weight:
        #
        #   1. The repo's own contract is that with all plugins off Barkpark
        #      still works. A plugin that can halt the host's boot inverts
        #      that: it makes every optional plugin a mandatory one.
        #   2. The blast radius of refusing is worse than degrading. A
        #      self-hoster whose pinned image carries a plugin that raises on
        #      a bad data file gets a container that will not start and no
        #      Studio to disable the plugin from. Degrading leaves an
        #      administrable system with a missing document type.
        #   3. The real cost of the degradation was never the degradation —
        #      it was that NOTHING ASSERTED ON IT. compose-smoke's green arm
        #      certified a release in which six of nine plugins were dead
        #      (PR #13708). That is now closed at the gate:
        #      `scripts/compose-smoke.sh`'s `assert_plugin_census` reads
        #      `Barkpark.Plugins.Census` over `rpc` and REDS on any non-"ok"
        #      plugin. Silence in the log is acceptable precisely because it
        #      is no longer silence in CI.
        #
        # WHAT WOULD REVERSE THIS. The rescue is sound only while a failed
        # registration merely OMITS a document type. If a partial
        # registration could ever leave persisted data inconsistent — a
        # half-applied schema migration, an upsert that drops fields — then
        # continuing is worse than refusing and this becomes a raise. The
        # `upsert_schemas/3` reduce_while below halts on the first error and
        # persists nothing further, which is what keeps that condition false
        # today.
        try do
          schemas = module.register_schemas([])

          case upsert_schemas(name, schemas, scope) do
            {:ok, names} ->
              {{:ok, length(names)}, %{names: names, detail: :installed}}

            {:error, reason, names} ->
              {{:error, reason}, %{names: names, detail: :installed}}
          end
        rescue
          e ->
            Logger.error(
              "Plugins.Bootstrap: plugin #{inspect(name)} (#{inspect(module)}) raised in register_schemas/1: #{Exception.message(e)}"
            )

            {{:error, {:raised, Exception.message(e)}}, %{names: [], detail: :installed}}
        end
    end
  end

  # `{:ok, names}` or `{:error, reason, names_installed_before_the_halt}` —
  # the names are what the census reports; the count the caller sees is
  # `length(names)`, identical to the pre-census counter.
  defp upsert_schemas(plugin_name, schemas, scope) when is_list(schemas) do
    schemas
    |> Enum.reduce_while({:ok, []}, fn schema, {:ok, acc} ->
      case upsert_one(plugin_name, schema, scope) do
        :ok -> {:cont, {:ok, [schema_type_name(schema) | acc]}}
        {:error, reason} -> {:halt, {:error, reason, Enum.reverse(acc)}}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      {:error, reason, names} -> {:error, reason, names}
    end
  end

  defp upsert_schemas(plugin_name, other, _scope) do
    Logger.error(
      "Plugins.Bootstrap: plugin #{inspect(plugin_name)} returned non-list from register_schemas/1: #{inspect(other)}"
    )

    {:error, {:invalid_return, other}, []}
  end

  defp schema_type_name(%SchemaDefinition{name: name}) when is_binary(name), do: name
  defp schema_type_name(other), do: inspect(other)

  defp upsert_one(plugin_name, %SchemaDefinition{} = schema, scope) do
    # Normalise to a fully string-keyed map BEFORE handing to
    # `Content.upsert_schema/2`. The struct's keys are atoms but plugin
    # `register_schemas/1` impls typically build :fields from
    # JSON-decoded plugin manifests (string-keyed nested maps); plus
    # `Content.upsert_schema/2` itself force-injects `"dataset"` (string)
    # alongside our `:dataset` (atom), producing a top-level mixed-key
    # map that `Ecto.Changeset.cast/3` rejects with
    # `expected params to be a map with atoms or string keys`.
    attrs =
      schema
      |> Map.from_struct()
      |> Map.drop(@drop_keys)
      |> stringify_keys()

    dataset = schema.dataset || "production"

    result =
      if Tenancy.pulled_schema_row?(attrs["name"], dataset) do
        skip_pulled(plugin_name, attrs["name"], dataset)
      else
        do_upsert(plugin_name, attrs, dataset, scope)
      end

    # AFTER the Default install: on an empty table the Default upsert's
    # unscoped read would otherwise find the shared row and adopt it.
    install_shared(plugin_name, attrs, dataset)
    result
  end

  defp upsert_one(plugin_name, other, _scope) do
    Logger.warning(
      "Plugins.Bootstrap: plugin #{inspect(plugin_name)} register_schemas/1 returned non-SchemaDefinition entry: #{inspect(other)} — skipping"
    )

    {:error, {:invalid_entry, other}}
  end

  defp do_upsert(plugin_name, attrs, dataset, scope) do
    # CLASS (c), the seeded-Default ruling (task-e6523cc7154304f0): a plugin's
    # schema registration is INSTANCE-WIDE by design — it runs at boot, carries
    # no principal and no request, and every tenant on this box needs the row.
    # `instance_wide: true` DECLARES that, so the seeded Default is a caller's
    # choice rather than WriteScope's silent fallback. (The per-scope copy is
    # stamped afterwards by `stamp_scope/2`.)
    case Content.upsert_schema(attrs, dataset, instance_wide: true) do
      {:ok, %SchemaDefinition{} = saved} ->
        stamp_scope(saved, scope)

        Logger.info(
          "Plugins.Bootstrap: registered schema #{inspect(saved.name)} (dataset=#{inspect(saved.dataset)}, visibility=#{inspect(saved.visibility)}) from plugin #{inspect(plugin_name)}"
        )

        :ok

      {:error, %Ecto.Changeset{} = changeset} ->
        Logger.warning(
          "Plugins.Bootstrap: upsert_schema failed for plugin #{inspect(plugin_name)} schema #{inspect(Map.get(attrs, "name"))}: #{inspect(changeset.errors)}"
        )

        {:error, {:changeset, changeset.errors}}

      # Fail-closed scope stamp (felix-w26): `Content.upsert_schema/3` can now
      # also refuse with `{:error, {:invalid_dataset, details}}` /
      # `{:error, :conflict}` from dataset resolution. Plugin-declared dataset
      # slugs are valid today, so this arm is defensive — but a case clause
      # crash during plugin bootstrap is the wrong failure mode either way.
      {:error, reason} ->
        Logger.warning(
          "Plugins.Bootstrap: upsert_schema refused for plugin #{inspect(plugin_name)} schema #{inspect(Map.get(attrs, "name"))}: #{inspect(reason)}"
        )

        {:error, reason}
    end
  end

  # ─── The shared copy (task-be5eaec4a5b9e524, ruling A) ─────────────────────
  #
  # Every plugin schema is ALSO installed as a GLOBAL row (`workspace_id`,
  # `project_id` and `dataset_id` all NULL), which `Content.Schema.get_schema_raw/3`
  # falls back to when a workspace owns no row of that name. Before this, the
  # rows landed in the Default workspace only, and a member of any other
  # workspace could not open a `mediaAsset` (alt text) or any other plugin type.
  #
  # The Default copy above is left exactly as it was, so Default reads its own
  # row first and is unchanged. Retiring the Default copies is a separate,
  # dry-run-first step: `shared_duplicates/0` lists them and deletes nothing.
  #
  # Written straight through the changeset, not `Content.upsert_schema/3`:
  # that path stamps the resolved write scope, which is the Default workspace.
  # The partial unique index on `(name, dataset) WHERE dataset_id IS NULL AND
  # workspace_id IS NULL` keeps this to one row. A refused or raising write is
  # logged and the plugin's result is unchanged.
  defp install_shared(plugin_name, attrs, dataset) do
    attrs =
      attrs
      |> Map.drop(["workspace_id", "project_id", "dataset_id", "scope_source"])
      |> Map.put("dataset", dataset)

    # The audit chain BEFORE the shared row, as `Content.upsert_schema/3` takes
    # it before a scoped one. The nil key is the Default's (`Audit.lock_scope/1`);
    # a pulled-slot skip reaches here without the upsert having taken it.
    :ok = Barkpark.Audit.lock_chain!(nil)

    (shared_row(attrs["name"], dataset) || %SchemaDefinition{})
    |> SchemaDefinition.changeset(attrs)
    |> Repo.insert_or_update()
    # Open Studio sockets in every workspace read this row (`SchemaWatch`).
    |> Barkpark.Content.SchemaChanges.changed()
    |> case do
      {:ok, _} ->
        :ok

      {:error, changeset} ->
        Logger.warning(
          "Plugins.Bootstrap: shared copy of schema #{inspect(attrs["name"])} from plugin " <>
            "#{inspect(plugin_name)} not installed: #{inspect(changeset.errors)}"
        )

        :ok
    end
  rescue
    e ->
      Logger.warning(
        "Plugins.Bootstrap: shared copy of schema #{inspect(attrs["name"])} from plugin " <>
          "#{inspect(plugin_name)} raised: #{Exception.message(e)}"
      )

      :ok
  end

  defp shared_row(name, dataset) do
    SchemaDefinition
    |> where([s], s.name == ^name and s.dataset == ^dataset)
    |> where([s], is_nil(s.workspace_id) and is_nil(s.project_id) and is_nil(s.dataset_id))
    |> Repo.one()
  end

  @doc """
  DRY RUN, never a delete: the Default-workspace plugin schema rows that now
  have a shared global twin with the same fields. These are the rows a later
  cleanup could retire. Returns `[%{name:, dataset:, id:, identical?:}]`.

  Deleting one today would not make Default read the shared row for long:
  the next boot's Default install re-creates it. Retiring them needs that
  install switched off first.
  """
  @spec shared_duplicates() :: [map()]
  def shared_duplicates do
    case default_scope() do
      {nil, _} ->
        []

      {ws_id, _} ->
        from(d in SchemaDefinition,
          join: g in SchemaDefinition,
          on:
            g.name == d.name and g.dataset == d.dataset and is_nil(g.workspace_id) and
              is_nil(g.dataset_id),
          where: d.workspace_id == ^ws_id,
          select: {d, g}
        )
        |> Repo.all()
        |> Enum.map(fn {d, g} ->
          %{name: d.name, dataset: d.dataset, id: d.id, identical?: d.fields == g.fields}
        end)
    end
  end

  # ─── The pull-provenance guard (PDS-D21/PDS-D22) ───────────────────────────
  #
  # WHAT THE CLOBBER ACTUALLY IS. `Content.upsert_schema/2` reads first via
  # `get_schema/3`. `Content.Scope.scope_to_workspace_global/1` really is
  # `do: query` (no workspace filter), BUT `scope_schema_to_dataset/3` narrows
  # the read to the DEFAULT project's dataset_id, because `resolve_read_dataset_id`
  # falls to `read_default_project_id([])` on the empty opts bootstrap passes.
  # The effective narrowing is therefore DEFAULT-DATASET-SLOT MATCHING —
  # neither "Default-project-scoped by an explicit filter" nor "fully unscoped".
  # A properly-backfilled FOREIGN row is never matched; a row sitting in the
  # Default slot IS updated in place, and the update reverts EIGHT columns
  # (title, icon, visibility, owner_scoped, fields — plus cors_origins,
  # desk_groups and list_preview, which revert to bare plugin-struct defaults
  # even when the plugin says nothing about them). All of it is pinned by
  # `test/barkpark/plugins/bootstrap_default_slot_probe_test.exs`.
  #
  # Post-PDS-D9 the Default slot IS the pulled workspace (a pulled guerrilla
  # workspace adopts the `default` slug), so every boot would silently overwrite
  # pulled schema rows with the local plugin's declaration.
  #
  # THE GUARD, and deliberately no more: if the row this upsert WOULD match
  # lives in a (workspace, dataset) slot carrying a `pull_provenance` stamp,
  # skip the CHANGESET-BEARING content update and log the drift. Everything else
  # is unchanged — insert-when-absent still runs (that path is already
  # idempotent), `get_schema` is NOT filtered by workspace_id and no scope opt
  # is threaded into the read, because the read already lands on the Default
  # slot; both would be dead weight. A blanket never-update stays rejected: it
  # would freeze legitimate plugin schema evolution on every un-pulled install.
  #
  # THE PREDICATE ITSELF LIVES IN `Barkpark.Tenancy` (PDS-D125/PDS-D126) — it is
  # shared with `Content.TagRegistry`, the OTHER boot-time schema writer, which
  # asks the same question and answers it differently (it guards the update but
  # still inserts when absent, because it must fail the boot closed on a missing
  # core `tag`). One predicate, two policies; a second copy of the predicate is
  # exactly the fork the canonical-impl doctrine exists to prevent.

  # THE SKIP IS STICKY, ON PURPOSE — and the operator needs the exact way out.
  # Any import stamps the target (a restore of your OWN backup counts as pulled
  # data too), so from then on this workspace/dataset never takes a plugin
  # schema update. Re-pulling refreshes the row; the ONLY other exit is clearing
  # the stamp, so the warning names the literal call rather than gesturing at it.
  defp skip_pulled(plugin_name, name, dataset) do
    Logger.warning(
      "Plugins.Bootstrap: schema #{inspect(name)} (dataset=#{inspect(dataset)}) sits in a " <>
        "PULLED workspace/dataset (pull_provenance stamped) — skipping the content update " <>
        "from plugin #{inspect(plugin_name)}. The local plugin declaration and the pulled " <>
        "row have DRIFTED. Re-pull to refresh the row, or accept the plugin's version by " <>
        "clearing the stamp from a console: " <>
        "Barkpark.Tenancy.set_pull_provenance(<workspace_id_or_struct>, #{inspect(dataset)}, %{})"
    )

    :ok
  end

  # Stamp the Default tenancy scope onto a freshly upserted schema row.
  # `Content.upsert_schema/2` routes through `SchemaDefinition.changeset/2`,
  # which DOES cast :workspace_id / :project_id / :dataset_id
  # (schema_definition.ex:77-79) — `Content.put_scope_attrs/2` drops any
  # caller-supplied scope keys and re-stamps them with the Default ids, so the
  # saved row already carries the Default scope and the `is_nil` clause below is
  # unreachable whenever a Default workspace exists. It survives as the
  # belt-and-braces path for a pre-backfill DB (no Default → `put_scope_attrs`
  # resolves nothing). No-ops when no Default exists or when the row is already
  # scoped — keeps the bootstrap idempotent and never re-stamps an
  # operator-moved schema.
  defp stamp_scope(_saved, {nil, _project_id}), do: :ok

  defp stamp_scope(%SchemaDefinition{workspace_id: ws} = saved, {ws_id, project_id})
       when is_nil(ws) do
    saved
    |> Ecto.Changeset.change(%{workspace_id: ws_id, project_id: project_id})
    |> Repo.update!()

    :ok
  end

  defp stamp_scope(_saved, _scope), do: :ok

  # ─── Key normalisation ─────────────────────────────────────────────────

  # Recursively walks a term and converts atom keys to strings inside maps
  # and lists. Tagged structs (DateTime, Date, Time, NaiveDateTime, and any
  # other `%StructName{}`) are returned unchanged — their keys are part of
  # the struct's contract, not free-form params, and Ecto handles them
  # natively. Scalars and binaries pass through.
  #
  # Idempotent: a fully string-keyed term re-stringifies to itself
  # (`to_string("name") == "name"`).
  defp stringify_keys(%{__struct__: _} = struct), do: struct

  defp stringify_keys(map) when is_map(map) do
    Map.new(map, fn {k, v} -> {to_string(k), stringify_keys(v)} end)
  end

  defp stringify_keys(list) when is_list(list), do: Enum.map(list, &stringify_keys/1)

  defp stringify_keys(other), do: other
end
