defmodule BarkparkCloud.Registry.AppTokenWorkspace do
  @moduledoc """
  Which workspace an app-token mint asks the instance for, and whether the
  instance may seat the user there (#36383). `Registry.mint_app_token/3` holds
  the transport; this holds the rule.

  The instance's `POST /v1/auth/app-tokens` JIT-seats the user only where the
  seat is the product: the Default Workspace, or a workspace the caller marks
  `provision_seat: true`. Any other workspace it mints into only for a user
  who already holds a member-or-above seat there, and it refuses a stranger
  and an unknown workspace with one and the same 422.

    * No `:workspace` opt, or the stored `bootstrap_workspace` itself: the
      bootstrap mint, exactly as before #36383, now marked `provision_seat`.
    * Any other slug or id: sent bare. Cloud never marks a workspace its user
      chose as a provisioning seat.

  An instance older than the rule would seat the user anyway, so a member-only
  mint is relayed only when the 201 carries `seat`, which only an instance that
  applies the rule sends (`"existing"`, or `"provisioned"` when the name was its
  Default Workspace). Without it the token is revoked on the spot and never
  handed out.
  """

  alias BarkparkCloud.Registry
  alias BarkparkCloud.Registry.Barkpark

  @doc "The user-asked workspace when it is not the bootstrap one, else nil."
  @spec member_workspace(Barkpark.t(), keyword()) :: String.t() | nil
  def member_workspace(%Barkpark{bootstrap_workspace: bootstrap}, opts) do
    case Keyword.get(opts, :workspace) do
      ws when is_binary(ws) and ws != "" and ws != bootstrap -> ws
      _ -> nil
    end
  end

  @doc "The JSON body for the instance mint."
  @spec mint_body(Barkpark.t(), String.t(), [String.t()], keyword()) :: map()
  def mint_body(%Barkpark{} = bp, user_email, permissions, opts) do
    base = %{email: user_email, permissions: permissions, label: "app:" <> user_email}

    case member_workspace(bp, opts) do
      nil -> Map.merge(base, %{workspace: bp.bootstrap_workspace, provision_seat: true})
      ws -> Map.put(base, :workspace, ws)
    end
  end

  @doc """
  The relayed payload for an instance 201 that carried a token, or
  `{:error, :app_token_unsupported}` when a member-only mint came back from an
  instance that predates the existing-seat rule (that token is revoked).
  """
  @spec relay(Barkpark.t(), map(), boolean(), [String.t()]) ::
          {:ok, map()} | {:error, :app_token_unsupported}
  def relay(bp, %{"token" => token} = decoded, member_only?, permissions) do
    if member_only? and not Map.has_key?(decoded, "seat") do
      _ = Registry.revoke_app_token(bp, {:token, token})
      {:error, :app_token_unsupported}
    else
      {:ok,
       %{
         token: token,
         workspace_id: decoded["workspace_id"],
         permissions: decoded["permissions"] || permissions,
         expires_at: decoded["expires_at"]
       }}
    end
  end
end
