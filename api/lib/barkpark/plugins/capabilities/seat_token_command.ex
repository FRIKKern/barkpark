defmodule Barkpark.Plugins.Capabilities.SeatTokenCommand do
  @moduledoc false

  import Barkpark.Plugins.Capabilities.CoreCommand

  def create_token do
    core_cmd(
      "auth.create-token",
      "auth",
      "create-token",
      "Mint a personal access token from a login session with recent MFA verification.",
      "POST",
      "/v1/auth/tokens",
      "read",
      args: [
        arg("workspace", false, "string", "Workspace slug or ID. Required for an admin seat.")
      ],
      flags: [
        flag("seat", "string", "Use admin to request a workspace admin seat."),
        flag("name", "string", "Token name. Required for an admin seat."),
        flag(
          "expires_at",
          "string",
          "ISO-8601 expiry. Required within 90 days for an admin seat."
        )
      ],
      writes: true,
      default_output: "json"
    )
  end
end
