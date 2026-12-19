defmodule Barkpark.Plugins.Capabilities.DerivedCommands do
  @moduledoc false

  # Derived-field publish hooks (gh-23013): `bp schema hook-runs` and
  # `bp schema recompute`. Kept out of capabilities.ex, which is near its
  # file-size baseline.

  import Barkpark.Plugins.Capabilities.CoreCommand

  def commands do
    [
      core_cmd(
        "schema.hook-runs",
        "schema",
        "hook-runs",
        "List the newest derived-field runs for a schema: state, attempts and every error. Failed runs are retried, then kept as discarded or cancelled.",
        "GET",
        "/v1/schemas/:dataset/:name/hook-runs",
        "scoped_admin",
        args: [arg("name", true, "string", "Schema name.")],
        flags: [
          flag(
            "state",
            "string",
            "failed (retryable, discarded or cancelled) or one state: available, scheduled, executing, retryable, completed, discarded, cancelled."
          ),
          flag("limit", "int", "Max runs to return (max 200).", default: 50)
        ],
        writes: false,
        default_output: "table",
        scoped_prefix: "/w/:workspace_slug/p/:project_slug"
      ),
      core_cmd(
        "schema.recompute",
        "schema",
        "recompute",
        "Rebuild the derived fields of every published document of a schema, in background pages. Answers with the job id; follow it with schema hook-runs.",
        "POST",
        "/v1/schemas/:dataset/:name/recompute",
        "scoped_admin",
        args: [arg("name", true, "string", "Schema name.")],
        writes: true,
        default_output: "json",
        scoped_prefix: "/w/:workspace_slug/p/:project_slug"
      )
    ]
  end
end
