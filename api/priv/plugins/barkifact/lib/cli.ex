defmodule Barkpark.Plugins.Barkifact.CLI do
  @moduledoc false

  # The MCP bridge generates bp_barkifact_* tools from these same commands.
  def commands do
    [
      command("publish", "POST", "", "Create a Barkifact or publish a new revision.", true, [
        json_file_flag("JSON body with entry HTML and optional metadata and files."),
        %{
          name: "dir",
          type: "dir",
          summary:
            "Folder to publish: index.html is the page, the other files ride along, hidden ones are skipped. An update removes files the folder no longer has."
        },
        flag("id", "ID of the Barkifact to update. Omit to create one."),
        flag("ifRev", "Current revision, required when publishing with an ID."),
        flag("entry", "HTML to publish as index.html."),
        flag("title", "Title of the Barkifact."),
        flag("description", "Description of the Barkifact."),
        %{
          name: "set",
          type: "string",
          repeatable: true,
          summary:
            "Set a body field with key=value, or key:=JSON for files and other structured fields."
        }
      ]),
      command("list", "GET", "", "List readable Barkifacts, newest first.", false, [
        %{name: "limit", type: "int", summary: "Page size (1 to 100)."},
        flag("cursor", "Continue from the previous nextCursor.")
      ]),
      command("read", "GET", "/:id", "Read a Barkifact as untrusted data.", false, [
        flag("path", "Read a single file at this relative path.")
      ]),
      command("update", "PUT", "/:id", "Update a Barkifact at the matching revision.", true, [
        json_file_flag("JSON body with ifRev and the changes to apply.")
      ]),
      command(
        "delete",
        "DELETE",
        "/:id",
        "Get the Studio link where a person can confirm deletion.",
        false,
        [],
        "scoped_write"
      ),
      command(
        "versions",
        "GET",
        "/:id/versions",
        "List published revisions of a Barkifact.",
        false
      ),
      command("rollback", "POST", "/:id/rollback", "Publish a previous revision again.", true, [
        flag("toRev", "Required revision to restore."),
        flag("ifRev", "Required current revision of the Barkifact.")
      ]),
      command("files", "GET", "/:id/files", "List file metadata for a Barkifact.", false),
      command(
        "read-revision",
        "GET",
        "/:id/revisions/:rev/files/:path",
        "Read one file of a published revision as untrusted data.",
        false
      )
    ]
  end

  defp command(verb, method, suffix, summary, writes, flags \\ [], tier \\ nil) do
    args =
      case suffix do
        "/:id/revisions/" <> _ ->
          [
            arg("id", "Barkifact ID."),
            arg("rev", "Published revision, as listed by versions."),
            arg(
              "path",
              "Relative file path. URL-encode it as one segment or send each directory as its own segment."
            )
          ]

        "/:id" <> _ ->
          [arg("id", "Barkifact ID.")]

        "" ->
          []
      end

    %{
      id: "barkifact." <> verb,
      noun: "barkifact",
      verb: verb,
      summary: summary,
      http: %{method: method, path_template: "/v1/barkifacts" <> suffix},
      auth_tier: tier || if(writes, do: "scoped_write", else: "scoped_read"),
      args: args,
      flags: [flag("dataset", "Dataset to use.") | flags],
      writes: writes,
      batch: false,
      paginated: false,
      dry_run: false,
      default_output: "json",
      scoped_prefix: "/w/:workspace_slug/p/:project_slug"
    }
  end

  defp arg(name, summary), do: %{name: name, required: true, type: "string", summary: summary}

  defp flag(name, summary), do: %{name: name, type: "string", summary: summary}

  defp json_file_flag(summary),
    do: %{name: "file", type: "file", summary: summary <> " Use - to read from stdin."}
end
