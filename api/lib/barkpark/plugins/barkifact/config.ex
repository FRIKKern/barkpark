defmodule Barkpark.Plugins.Barkifact.Config do
  @moduledoc """
  Is Barkifact on for this workspace, on this box?

  `enabled_for?/1` is the one predicate every Barkifact route asks before it
  does anything; a `false` answers 404, as if the route did not exist. It
  holds only when ALL of these do:

    * the workspace turned the plugin on (`Barkpark.Plugins.Enablement`; the
      default is off, `Barkpark.Plugins.Barkifact.default_enabled?/0`);
    * the sandbox host family is configured (`BarkparkWeb.SandboxHost`), so
      page code has somewhere to run that is not Studio;
    * the Studio session cookie is `Secure` and `__Host-` (`PHX_SCHEME=https`,
      `:session_secure`). Pages run on the same site as Studio, and the
      host-only Strict cookie is the condition the owner set for that
      (Barkifact decision, 2026-12-06). A plain-HTTP dev or test box opts out
      with `config :barkpark, :barkifact_allow_plain_http, true`.
  """

  alias Barkpark.Plugins.Enablement

  @plugin_name "barkifact"

  @doc "The plugin's name in the enablement map."
  def plugin_name, do: @plugin_name

  @doc "True when Barkifact routes may serve this workspace (see the moduledoc)."
  @spec enabled_for?(String.t() | nil) :: boolean()
  def enabled_for?(workspace_id) when is_binary(workspace_id) do
    box_ready?() and workspace_on?(workspace_id)
  end

  def enabled_for?(_), do: false

  @doc "The box-level half: a sandbox host, and a Secure session (or the dev opt-out)."
  @spec box_ready?() :: boolean()
  def box_ready? do
    is_binary(BarkparkWeb.SandboxHost.suffix()) and secure_session_or_opt_out?()
  end

  defp secure_session_or_opt_out? do
    Application.get_env(:barkpark, :session_secure, false) == true or
      Application.get_env(:barkpark, :barkifact_allow_plain_http, false) == true
  end

  # Strictly `enabled: true` in the resolved map. `Enablement.enabled?/2`
  # treats a plugin the map doesn't carry as ENABLED (so a desk never hides an
  # unknown plugin); for a door that serves untrusted pages that default would
  # fail open, e.g. while the registry is still loading after boot.
  defp workspace_on?(workspace_id) do
    case Map.get(Enablement.effective(workspace_id), @plugin_name) do
      %{enabled: true} -> true
      _ -> false
    end
  rescue
    _ -> false
  end
end
