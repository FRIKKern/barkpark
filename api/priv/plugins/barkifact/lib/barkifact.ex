defmodule Barkpark.Plugins.Barkifact do
  @moduledoc "Registers the Barkifact document type."

  use Barkpark.Plugin

  alias Barkpark.Content.SchemaDefinition

  @schema_path Path.expand("../schemas/barkifact.json", __DIR__)
  @external_resource @schema_path
  @schema @schema_path |> File.read!() |> Jason.decode!()

  @impl Barkpark.Plugin
  def default_enabled?, do: false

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
