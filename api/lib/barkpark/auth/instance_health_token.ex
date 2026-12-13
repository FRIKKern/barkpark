defmodule Barkpark.Auth.InstanceHealthToken do
  @moduledoc """
  The on-box agent's HEALTH credential (gh-36474): a token that reads this
  instance's health and nothing else.

  The barkpark-agent presents a bearer from `/etc/barkpark/agent.health.token`
  once a beat (60 s) to two routes on its own box:

      GET /v1/instance/site-deploy     can this box deploy sites
      GET /v1/instance/request-stats   req/s, p95, 5xx

  Until this module that file held an ADMIN bearer: the provisioner wrote
  Cloud's own `barkpark cloud admin` token into it, and guerrilla's was written
  by hand. An admin bearer at rest on the box for telemetry is more reach than
  telemetry needs, and it dies with every rotation of the token it copies — on
  guerrilla the file pointed at a REVOKED row and the agent drew 401s every
  minute for as long as the journal reaches back.

  ## The tier

  A row with `kind = "instance_health"` and `permissions = ["instance:health"]`,
  no workspace, no owner, no expiry, label `#{inspect("barkpark agent health")}`.

  The KIND is the boundary, the same way `kind = "ticket"` is for ticket keys:
  `Auth.verify_token/1` resolves only `kind == "api"`, so RequireToken,
  OptionalToken and every other bearer door reject this token as if it did not
  exist. `verify/1` here is the only resolver that accepts it, and
  `BarkparkWeb.Plugs.AdmitInstanceHealth` — mounted on exactly the two routes
  above — is its only caller. `verify/1` pins the whole row, not only the kind:
  an imported row could carry any kind, and the bundle import refuses
  `instance_health` rows besides: a confined import refuses every credential
  row, and a listed operator's restore (`ImportConfinement.Rows.restore_tokens!/3`)
  takes only kinds `api` and `ticket`.

  ## Minting

  `mint/1` (and `mix barkpark.agent_health_token`, `api/start.sh
  agent-health-token`) mints a new token, writes it to the file (mode 0600,
  temporary file renamed into place, the way `AdminTokenRecovery` writes its
  file), and only THEN revokes every earlier live health token. A failed write
  revokes the new row and leaves the old file and token working. Nothing
  prints the raw value; the output is the row id and the path.

  The provisioner runs it from `agentInstallStep`, and cp-ops'
  `guerrilla-agent-health-token` arm runs the same command on guerrilla.
  """

  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Audit, Auth, Repo}
  alias Barkpark.Auth.{AdminTokenRecovery, ApiToken}

  @kind "instance_health"
  @permission "instance:health"
  @label "barkpark agent health"
  @default_file "/etc/barkpark/agent.health.token"

  @doc "The token kind. Only `verify/1` resolves it."
  def kind, do: @kind

  @doc "The one permission the token carries."
  def permission, do: @permission

  @doc "The label every health token carries."
  def label, do: @label

  @doc "The file the agent reads when nothing names another."
  def default_file, do: @default_file

  @doc """
  Resolve a raw bearer to a live health token. The whole row is pinned to what
  `mint/1` writes: `kind = "instance_health"`, `permissions` exactly
  `["instance:health"]`, label `#{inspect(@label)}`, no workspace, no owner, no
  seat or share scope, not revoked, not expired. `{:error, :unauthorized}` for
  anything else, including every ordinary api token.

  `kind` alone is not enough (gh-36474 R2): a workspace-bundle import copies
  `api_tokens` rows as raw COPY text, so every column of an imported row is
  the uploader's choice. Every row `mint/1` writes passes; a row that differs
  in any pinned column did not come from it.
  """
  @spec verify(term()) :: {:ok, ApiToken.t()} | {:error, :unauthorized}
  def verify(raw) when is_binary(raw) and raw != "" do
    hash = ApiToken.hash_token(raw)
    now = DateTime.utc_now()
    permissions = [@permission]

    from(t in ApiToken,
      where: t.token_hash == ^hash,
      where: t.kind == @kind,
      where: t.permissions == ^permissions,
      where: t.label == @label,
      where: is_nil(t.workspace_id) and is_nil(t.owner_user_id),
      where: is_nil(t.seat_scope) and is_nil(t.share_scope),
      where: is_nil(t.revoked_at),
      where: is_nil(t.expires_at) or t.expires_at > ^now
    )
    |> Repo.one()
    |> case do
      %ApiToken{} = token -> {:ok, token}
      nil -> {:error, :unauthorized}
    end
  end

  def verify(_), do: {:error, :unauthorized}

  @type result :: %{id: binary(), file: String.t(), revoked: non_neg_integer()}

  @doc """
  Mint a health token and write it to `:file` (default `#{@default_file}`),
  replacing what is there. Earlier live health tokens are revoked after the
  file is in place. Returns `{:ok, %{id, file, revoked}}`.

  Errors: `{:write_failed, path, reason}` (nothing minted, or the new row
  revoked again), or the insert error.
  """
  @spec mint(keyword()) :: {:ok, result()} | {:error, term()}
  # The path is OPERATOR input from a root shell (--file, or the fixed
  # default). No request path reaches this module; its caller is a mix task,
  # so there is no traversal to steer.
  # sobelow_skip ["Traversal.FileModule"]
  def mint(opts \\ []) do
    file = Keyword.get(opts, :file) || @default_file
    raw = "bp_health_" <> Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)

    with {:ok, tmp} <- AdminTokenRecovery.write_private(file, raw) do
      case insert(raw, file) do
        {:ok, token} ->
          case AdminTokenRecovery.rename(tmp, file) do
            :ok ->
              {:ok, %{id: token.id, file: file, revoked: revoke_others(token.id)}}

            {:error, _} = err ->
              _ = Auth.revoke_token(token)
              err
          end

        {:error, _} = err ->
          File.rm(tmp)
          err
      end
    end
  end

  defp insert(raw, file) do
    Repo.transaction(fn ->
      with {:ok, token} <-
             %ApiToken{}
             |> ApiToken.changeset(%{
               token_hash: ApiToken.hash_token(raw),
               label: @label,
               kind: @kind,
               permissions: [@permission]
             })
             |> Repo.insert(),
           {:ok, _event} <-
             Audit.emit(%{
               category: "token",
               action: "agent_health_token_mint",
               subject: token.id,
               actor_type: "system",
               actor_id: "server-side agent health mint",
               metadata: %{
                 "via" => "mix barkpark.agent_health_token",
                 "kind" => @kind,
                 "permissions" => token.permissions,
                 "file" => file
               }
             }) do
        token
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp revoke_others(keep_id) do
    from(t in ApiToken,
      where: t.kind == @kind and is_nil(t.revoked_at) and t.id != ^keep_id
    )
    |> Repo.all()
    |> Enum.count(&match?({:ok, _}, Auth.revoke_token(&1)))
  end

  @doc """
  Parse command-line arguments, mint, and print the outcome. Returns the exit
  status. Used by `mix barkpark.agent_health_token`.
  """
  @spec cli([String.t()]) :: 0 | 1 | 2
  def cli(argv) do
    case OptionParser.parse(argv, strict: [file: :string, help: :boolean]) do
      {opts, [], []} -> if opts[:help], do: usage(:stdio, 0), else: run(opts)
      _ -> usage(:stderr, 2)
    end
  end

  defp run(opts) do
    case mint(opts) do
      {:ok, r} ->
        IO.puts("""
        Agent health token id: #{r.id}
        Token written to #{r.file} (mode 0600).
        Earlier agent health tokens revoked: #{r.revoked}.
        Restart barkpark-agent to load it.\
        """)

        0

      {:error, {:write_failed, file, reason}} ->
        IO.puts(
          :stderr,
          "agent-health-token: could not write #{file}: #{:file.format_error(reason)}. " <>
            "No token is live from this run; the old file is unchanged."
        )

        1

      {:error, other} ->
        IO.puts(
          :stderr,
          "agent-health-token: mint failed: #{reason(other)}. No token was minted."
        )

        1
    end
  end

  # A changeset carries the new row's token_hash; name the failing fields only.
  defp reason(%Ecto.Changeset{errors: errors}),
    do: "invalid row (#{errors |> Keyword.keys() |> Enum.uniq() |> Enum.join(", ")})"

  defp reason(other) when is_atom(other), do: Atom.to_string(other)
  defp reason(_other), do: "database error"

  defp usage(device, status) do
    IO.puts(device, """
    usage: agent-health-token [--file <path>]

    Mints the on-box agent's health token (reads GET /v1/instance/site-deploy
    and GET /v1/instance/request-stats, nothing else) and writes it to <path>
    (default #{@default_file}, mode 0600), replacing the file. Earlier health
    tokens are revoked once the file is in place. Only the id and the path are
    printed.\
    """)

    status
  end
end
