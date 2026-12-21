defmodule Barkpark.Plugins.Barkifact do
  @moduledoc "Registers the Barkifact document type and project API."

  use Barkpark.Plugin

  alias Barkpark.Content.SchemaDefinition

  alias Barkpark.Plugins.Barkifact.{
    BundleBlobs,
    CLI,
    Controller,
    DeleteConfirmation,
    Frame,
    OpenApi,
    PurgeJob,
    Shell
  }

  @schema_path Path.expand("../schemas/barkifact.json", __DIR__)
  @external_resource @schema_path
  @schema @schema_path |> File.read!() |> Jason.decode!()
  @capabilities_field Enum.find(@schema["fields"], &(&1["name"] == "capabilities"))
  @contract_field Enum.find(@schema["fields"], &(&1["name"] == "contract"))
  @content_type_pattern @schema["fields"]
                        |> Enum.find(&(&1["name"] == "files"))
                        |> get_in(["of", "fields"])
                        |> Enum.find(&(&1["name"] == "contentType"))
                        |> get_in(["validation", "pattern"])
                        |> Regex.compile!()

  @impl Barkpark.Plugin
  def default_enabled?, do: false

  @impl Barkpark.Plugin
  def plugin_managed_document_types, do: [Map.fetch!(@schema, "name")]

  @impl Barkpark.Plugin
  defdelegate openapi(), to: OpenApi, as: :spec

  @doc """
  Workspace and dataset teardown queue cleanup for Barkifact blobs, including
  blobs from documents whose revision history outlived their deletion. A
  Studio-confirmed delete removes every blob of that document directly.
  """
  @impl Barkpark.Plugin
  def lifecycle_hooks, do: %{before_delete_scope: [&PurgeJob.enqueue_for_scope/1]}

  @doc """
  The orphan-blob sweep core runs through
  `Barkpark.Plugins.Registry.collect_blob_sweepers/0` (#36382).
  """
  def blob_sweeper, do: Barkpark.Plugins.Barkifact.Sweep

  def capabilities_schema, do: get_in(@capabilities_field, ["validation", "jsonSchema"])
  def contract_schema, do: get_in(@contract_field, ["validation", "jsonSchema"])
  def valid_content_type?(value), do: Regex.match?(@content_type_pattern, value)

  @impl Barkpark.Plugin
  def register_routes(_ctx) do
    [
      {:post, "/barkifacts", Controller, :create, auth: :scoped_api_root},
      {:get, "/barkifacts", Controller, :index, auth: :scoped_api_root},
      {:get, "/barkifacts/:id", Controller, :show, auth: :scoped_api_root},
      {:get, "/barkifacts/:id/revisions/:rev/files/*path", Controller, :revision_file,
       auth: :scoped_api_root},
      {:put, "/barkifacts/:id", Controller, :update, auth: :scoped_api_root},
      {:delete, "/barkifacts/:id", Controller, :delete, auth: :scoped_api_root},
      {:post, "/barkifacts/:id/rollback", Controller, :rollback, auth: :scoped_api_root},
      {:get, "/barkifacts", DeleteConfirmation, :index, auth: :public},
      {:get, "/barkifacts/:id/delete", DeleteConfirmation, :show, auth: :public},
      {:post, "/barkifacts/:id/delete", DeleteConfirmation, :confirm, auth: :public},
      {:get, "/barkifacts/:id/versions", Controller, :versions, auth: :scoped_api_root},
      {:get, "/barkifacts/:id/files", Controller, :files, auth: :scoped_api_root},
      {:get, "/a/:id", Shell, :show, auth: :browser_root},
      # `log: false`: the path carries a capability token, so neither the
      # router nor the endpoint logs it (`BarkparkWeb.Endpoint.request_log_level/1`).
      {:get, "/a/:id/frame/:token/*path", Shell, :frame, auth: :browser_root, log: false}
    ]
  end

  @impl Barkpark.Plugin
  def sandbox_host_handler, do: Frame

  @doc """
  The Barkifact files a workspace or dataset bundle carries by key (#36382),
  called by core through `Barkpark.Plugins.Registry.collect_bundle_blobs/2`.
  """
  defdelegate bundle_blobs(files, members), to: BundleBlobs, as: :list

  @impl Barkpark.Plugin
  defdelegate cli_commands(), to: CLI, as: :commands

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
