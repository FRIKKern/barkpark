defmodule Barkpark.Content.DocumentAccess do
  @moduledoc """
  Document types whose access rules belong to a plugin's own API.

  Registry declarations protect existing rows, including in workspaces where
  a plugin is disabled. A plugin also stamps each of its writes so its
  documents and snapshots stay private after the plugin is uninstalled.
  """

  import Ecto.Query

  alias Barkpark.Content.{Document, MutationEvent, Revision}

  @key {__MODULE__, :plugin_managed_types}

  @doc false
  def publish(types) do
    if :persistent_term.get(@key, []) != types, do: :persistent_term.put(@key, types)
    :ok
  end

  @doc "Refuse creation and upsert through the shared document writer."
  def check_generic_write(type) do
    if type in :persistent_term.get(@key, []), do: {:error, :not_found}, else: :ok
  end

  @doc "Whether a document or event is available through a shared data API."
  def generic?(row) do
    not Map.get(row, :plugin_managed, false) and
      Map.get(row, :type) not in :persistent_term.get(@key, [])
  end

  @doc "Exclude plugin-managed rows before filtering, pagination and aggregation."
  def scope_generic(%Ecto.Query{from: %{source: {_, schema}}} = query)
      when schema in [Document, MutationEvent, Revision] do
    query = where(query, [d], not d.plugin_managed)

    case :persistent_term.get(@key, []) do
      [] -> query
      types -> where(query, [d], d.type not in ^types)
    end
  end

  def scope_generic(query), do: query
end
