defmodule Barkpark.Plugins.Barkifact do
  @moduledoc "Registers the Barkifact document type and project API."

  use Barkpark.Plugin

  alias Barkpark.Content.SchemaDefinition
  alias Barkpark.Plugins.Barkifact.Controller

  @schema_path Path.expand("../schemas/barkifact.json", __DIR__)
  @external_resource @schema_path
  @schema @schema_path |> File.read!() |> Jason.decode!()

  @impl Barkpark.Plugin
  def default_enabled?, do: false

  @impl Barkpark.Plugin
  def register_routes(_ctx) do
    [
      {:post, "/barkifacts", Controller, :create, auth: :scoped_api_root},
      {:get, "/barkifacts", Controller, :index, auth: :scoped_api_root},
      {:get, "/barkifacts/:id", Controller, :show, auth: :scoped_api_root},
      {:put, "/barkifacts/:id", Controller, :update, auth: :scoped_api_root},
      {:delete, "/barkifacts/:id", Controller, :delete, auth: :scoped_api_root},
      {:get, "/barkifacts/:id/versions", Controller, :versions, auth: :scoped_api_root},
      {:get, "/barkifacts/:id/files", Controller, :files, auth: :scoped_api_root}
    ]
  end

  @impl Barkpark.Plugin
  def register_schemas(opts) do
    [
      %SchemaDefinition{
        name: Map.fetch!(@schema, "name"),
        title: Map.fetch!(@schema, "title"),
        visibility: Map.fetch!(@schema, "visibility"),
        fields: Map.fetch!(@schema, "fields"),
        initial_values: Map.fetch!(@schema, "initialValues"),
        dataset: Keyword.get(opts, :dataset, "production")
      }
    ]
  end
end
