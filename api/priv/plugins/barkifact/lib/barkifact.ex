defmodule Barkpark.Plugins.Barkifact do
  @moduledoc "Registers the Barkifact document type and project API."

  use Barkpark.Plugin

  alias Barkpark.Content.SchemaDefinition
  alias Barkpark.Plugins.Barkifact.{Controller, Frame, OpenApi, PurgeJob, Shell}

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
  Core deletes, such as workspace and dataset deletion, queue the removal of a
  Barkifact's asset blobs. Its own DELETE route removes them directly.
  """
  @impl Barkpark.Plugin
  def lifecycle_hooks, do: %{before_delete: [&PurgeJob.enqueue_for_delete/1]}

  def capabilities_schema, do: get_in(@capabilities_field, ["validation", "jsonSchema"])
  def contract_schema, do: get_in(@contract_field, ["validation", "jsonSchema"])
  def valid_content_type?(value), do: Regex.match?(@content_type_pattern, value)

  @impl Barkpark.Plugin
  def register_routes(_ctx) do
    [
      {:post, "/barkifacts", Controller, :create, auth: :scoped_api_root},
      {:get, "/barkifacts", Controller, :index, auth: :scoped_api_root},
      {:get, "/barkifacts/:id", Controller, :show, auth: :scoped_api_root},
      {:put, "/barkifacts/:id", Controller, :update, auth: :scoped_api_root},
      {:delete, "/barkifacts/:id", Controller, :delete, auth: :scoped_api_root},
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

  @impl Barkpark.Plugin
  def cli_commands do
    [
      command("publish", "POST", "", "Publish a Barkifact.", [
        json_file_flag("JSON body with entry HTML and optional metadata and files.")
      ]),
      command("list", "GET", "", "List readable Barkifacts, newest first.", [
        %{name: "limit", type: "int", summary: "Page size (1 to 100)."},
        %{name: "cursor", type: "string", summary: "Continue from the previous nextCursor."}
      ]),
      command("get", "GET", "/:id", "Read a Barkifact or one of its files.", [
        %{name: "path", type: "string", summary: "Relative file path to read."}
      ]),
      command("update", "PUT", "/:id", "Update a Barkifact at the matching revision.", [
        json_file_flag("JSON body with ifRev and the changes to apply.")
      ]),
      command(
        "delete",
        "DELETE",
        "/:id",
        "Delete a Barkifact as its owner or a workspace admin."
      ),
      command("versions", "GET", "/:id/versions", "List published revisions of a Barkifact."),
      command("files", "GET", "/:id/files", "List file metadata for a Barkifact.")
    ]
  end

  defp command(verb, method, suffix, summary, flags \\ []) do
    writes = method != "GET"

    args =
      case suffix do
        "/:id" <> _ -> [%{name: "id", required: true, type: "string", summary: "Barkifact ID."}]
        "" -> []
      end

    %{
      id: "barkifact." <> verb,
      noun: "barkifact",
      verb: verb,
      summary: summary,
      http: %{method: method, path_template: "/v1/barkifacts" <> suffix},
      auth_tier: if(writes, do: "scoped_write", else: "scoped_read"),
      args: args,
      flags: [%{name: "dataset", type: "string", summary: "Dataset to use."} | flags],
      writes: writes,
      batch: false,
      paginated: false,
      dry_run: false,
      default_output: "json",
      scoped_prefix: "/w/:workspace_slug/p/:project_slug"
    }
  end

  defp json_file_flag(summary),
    do: %{name: "file", type: "file", summary: summary <> " Use - to read from stdin."}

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
