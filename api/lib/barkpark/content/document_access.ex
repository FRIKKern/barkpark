defmodule Barkpark.Content.DocumentAccess do
  @moduledoc """
  Document types whose access rules belong to a plugin's own API.

  Registry declarations protect existing rows, including in workspaces where
  a plugin is disabled. A plugin also stamps each of its writes so its
  documents and snapshots stay private after the plugin is uninstalled.
  """

  import Ecto.Query

  alias Barkpark.Content.{Document, MutationEvent, Revision}
  alias Barkpark.Repo

  @ownership_schemas [Document, Revision, MutationEvent]

  @key {__MODULE__, :plugin_managed_types}
  @empty %{by_plugin: %{}, types: []}

  @doc false
  def publish(by_plugin) do
    types = by_plugin |> Map.values() |> List.flatten() |> Enum.uniq() |> Enum.sort()
    snapshot = %{by_plugin: by_plugin, types: types}
    if :persistent_term.get(@key, @empty) != snapshot, do: :persistent_term.put(@key, snapshot)
    :ok
  end

  @doc "Managed types owned by enabled plugins and managed types owned by disabled plugins."
  def export_types(enabled_plugins) do
    %{by_plugin: by_plugin} = :persistent_term.get(@key, @empty)
    {allowed, denied} = Map.split(by_plugin, enabled_plugins)
    {allowed |> Map.values() |> List.flatten(), denied |> Map.values() |> List.flatten()}
  end

  defp registered_types, do: :persistent_term.get(@key, @empty).types

  @doc "Refuse creation and upsert through the shared document writer."
  def check_generic_write(type) do
    if type in registered_types(), do: {:error, :not_found}, else: :ok
  end

  @doc "Whether a document or event is available through a shared data API."
  def generic?(row) do
    not Map.get(row, :plugin_managed, false) and
      Map.get(row, :type) not in registered_types()
  end

  @doc "Exclude plugin-managed rows before filtering, pagination and aggregation."
  def scope_generic(%Ecto.Query{from: %{source: {_, schema}}} = query)
      when schema in @ownership_schemas do
    query = where(query, [d], not d.plugin_managed)

    case registered_types() do
      [] -> query
      types -> where(query, [d], d.type not in ^types)
    end
  end

  def scope_generic(query), do: query

  @doc "Select rows whose ownership belongs to a plugin."
  def scope_managed(query) do
    types = registered_types()
    where(query, [d], d.plugin_managed or d.type in ^types)
  end

  @doc false
  def legacy_types do
    %{rows: [[types]]} = Repo.query!("SELECT bp_legacy_plugin_managed_types()")
    types
  end

  @doc """
  Stamp legacy ownership after bundle COPY, while the import transaction still
  has the revision immutability trigger disabled. Return the number of rows stamped.
  """
  def restamp_import!(workspace_id, imported_rows) do
    types = legacy_types()

    for schema <- @ownership_schemas,
        Map.get(imported_rows, schema.__schema__(:source), 0) > 0,
        reduce: 0 do
      count ->
        {updated, _} =
          schema
          |> where(
            [r],
            r.workspace_id == ^workspace_id and not r.plugin_managed and r.type in ^types
          )
          |> Repo.update_all([set: [plugin_managed: true]], timeout: :infinity)

        count + updated
    end
  end
end
