defmodule BarkparkCloud.Registry.AppTokenWorkspace do
  # The first release that carries the existing-seat rule. Releases are cut as
  # `vA.B.C` tags from the root VERSION file (`chore(release): VERSION …`); the
  # last one before #36383 is v0.2.41, so this rule first ships in the next cut,
  # v0.2.42. An instance reports its release as the `A.B.C` of its nearest tag,
  # so a box built from main after this merged but before v0.2.42 still reads
  # 0.2.41 and is refused: fail-closed until the tag exists. If a release is cut
  # BEFORE this merges, raise the cutoff to the release after it.
  @rule_release "0.2.42"

  @moduledoc """
  Which workspace an app-token mint asks the instance for, and whether the
  instance may seat the user there (#36383). `Registry.mint_app_token/3` holds
  the transport; this holds the rule.

  The instance's `POST /v1/auth/app-tokens` JIT-seats the user only where the
  seat is the product: no workspace named (its Default Workspace), or a named
  workspace the caller marks `provision_seat: true`. Any other named workspace,
  its Default by name included, it mints into only for a user who already holds
  a member-or-above seat there, and it refuses a stranger and an unknown
  workspace with one and the same 422.

    * No `:workspace` opt, or the stored `bootstrap_workspace` itself: the
      bootstrap mint, exactly as before #36383, now marked `provision_seat`.
    * Any other slug or id: sent bare. Cloud never marks a workspace its user
      chose as a provisioning seat.

  An instance older than the rule ignores `provision_seat` and JIT-seats the
  user wherever it is asked to mint, so a member-only mint is guarded twice:

    1. Before the call: the box's own release (`update_running_release`, the
       `A.B.C` its `GET /v1/admin/self-update` reports, cached by
       `UpdateStatusWorker`) must be `#{@rule_release}` or later. Nil,
       `"unknown"`, unparseable or older is `:app_token_unsupported`, and the
       instance is never called: no seat is created, and an old box is no
       oracle for which workspaces exist on it.
    2. After the call: the 201 must carry `seat`, which only an instance that
       applies the rule sends. Without it the token is revoked on the spot and
       never handed out (a stale cache, a rollback). A failed revoke is logged.

  The bootstrap mint is never gated: there a seat is the product.
  """

  require Logger

  alias BarkparkCloud.Registry
  alias BarkparkCloud.Registry.Barkpark

  @doc """
  `reveal` (the registry's admin-token reveal) on `bp`, unless the mint is
  member-only and the box's release predates the existing-seat rule: then
  `{:error, :app_token_unsupported}`, and neither the token nor the instance is
  touched.
  """
  @spec reveal_unless_skewed(Barkpark.t(), boolean(), (Barkpark.t() -> term())) ::
          term() | {:error, :app_token_unsupported}
  def reveal_unless_skewed(bp, member_only?, reveal) do
    if member_only? and not rule_release?(bp.update_running_release),
      do: {:error, :app_token_unsupported},
      else: reveal.(bp)
  end

  @doc "Whether a reported release carries the existing-seat rule."
  @spec rule_release?(String.t() | nil) :: boolean()
  def rule_release?(release) when is_binary(release) do
    case release |> String.trim_leading("v") |> Version.parse() do
      {:ok, v} -> Version.compare(v, @rule_release) != :lt
      :error -> false
    end
  end

  def rule_release?(_release), do: false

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
      case Registry.revoke_app_token(bp, {:token, token}) do
        {:ok, _} ->
          :ok

        # Never the token: only the box and what the revoke returned.
        result ->
          Logger.warning(
            "[app_token] revoke of a member-only mint from a pre-#36383 instance " <>
              "failed: barkpark=#{bp.id} result=#{inspect(result)}"
          )
      end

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
