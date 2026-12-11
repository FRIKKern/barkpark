defmodule Barkpark.Plugins.Capabilities.SyncCommands do
  @moduledoc false

  # Offline-first sync reads (barkpark#36447, barkdown#7). Kept out of
  # capabilities.ex, which is at its file-size baseline.

  import Barkpark.Plugins.Capabilities.CoreCommand

  def changes do
    core_cmd(
      "doc.changes",
      "doc",
      "changes",
      "List the documents that changed after a cursor, oldest first, with the cursor to resume from. Deleted documents are flagged; documents you cannot read are left out.",
      "GET",
      "/v1/data/changes/:dataset",
      "read",
      flags: [
        flag(
          "since",
          "string",
          "Opaque cursor from a previous page's cursor, for the same dataset at the same URL. Omit or 0 for the start."
        ),
        flag("limit", "int", "Max events to scan for this page (max 200).", default: 100)
      ],
      writes: false,
      default_output: "table",
      scoped_prefix: "/w/:workspace_slug/p/:project_slug"
    )
  end
end
