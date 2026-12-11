defmodule Barkpark.Auth.OperatorTokenIds do
  @moduledoc """
  The operator token-id list (#36511): `BARKPARK_OPERATOR_TOKEN_IDS` plus the
  instance's own rows in `operator_token_ids`.

  An admin token rotation or recovery mints a token with a new id. When the old
  id was on the list, the new token needs the same slot, or Cloud's calls that
  need an operator fail until someone edits the env and restarts. This module
  moves the slot from the old id to the new one, in the transaction that revokes
  the old token:

    * Rotation: the old token revokes itself and names its successor
      (`DELETE /w/:ws/p/:proj/v1/tokens/:id?successor=<new id>`), see
      `revoke_with_successor/4`.
    * Recovery: `admin-token --replaces <old id>` mints the new token, revokes
      the old one and moves its slot, see `recover/2`.

  ## The rules

    * The env list is the root. A row counts only while the env list is
      non-empty: clear the env list and the rows stop counting. An env id is
      always listed; a row can never drop a live token's env id.
    * A slot moves only from a listed id, and the old token is revoked in the
      same transaction, so the number of live operator tokens never grows.
    * A rotation successor must be live, minted by the old token (its
      `token_minted` audit row names the old token) and hold no permission the
      old token lacks. Otherwise nothing is revoked and nothing moves.
    * A database error reads as "not listed": the env list still works, the
      rows do not.
    * Every move writes a `token/operator_token_id_moved` audit row.

  `allowlist/0` leaves out an env id whose token a move revoked (a `retired`
  row), so the old id leaves the list without an env edit. A retired row only
  hides an id whose token is revoked; a live token's env id is never hidden.
  """

  use Ecto.Schema

  import Ecto.Query

  require Logger

  alias Barkpark.{Audit, Auth, Repo}
  alias Barkpark.Auth.ApiToken

  @primary_key {:token_id, :binary_id, autogenerate: false}
  schema "operator_token_ids" do
    field :state, :string
    field :replaces_token_id, :binary_id
    field :via, :string

    timestamps(type: :utc_datetime_usec)
  end

  @type via :: :rotation | :recovery

  @doc "The env list (`:operator_token_ids`): trimmed, downcased, blanks dropped."
  @spec env_ids() :: [String.t()]
  def env_ids do
    :barkpark
    |> Application.get_env(:operator_token_ids, [])
    |> List.wrap()
    |> Enum.map(&(&1 |> to_string() |> String.trim() |> String.downcase()))
    |> Enum.reject(&(&1 == ""))
  end

  @doc """
  The whole list: the env ids, less the ids a move retired, plus the listed
  rows. Empty when the env list is empty.
  """
  @spec token_ids() :: [String.t()]
  def token_ids do
    case env_ids() do
      [] ->
        []

      env ->
        {listed, retired} = rows()
        env |> Enum.reject(&(&1 in retired)) |> Kernel.++(listed) |> Enum.uniq()
    end
  end

  @doc "True when `id` is on the list. Reads the database only for an id not in the env."
  @spec listed?(term()) :: boolean()
  def listed?(id) when is_binary(id) do
    id = String.downcase(id)

    case env_ids() do
      [] -> false
      env -> id in env or row_listed?(id)
    end
  end

  def listed?(_id), do: false

  @doc """
  Revoke the token `token_id` and, when it is listed, move its slot to
  `successor_id`, in one transaction. `actor` must be that token itself.

  `{:ok, revoked, moved_to}`: `moved_to` is the successor id, or `nil` when
  the token was not listed (a plain revoke). `{:error, {:operator_slot,
  reason}}` when it is listed and the successor does not qualify; nothing
  changed. `{:error, :not_found}` for an unknown token.
  """
  @spec revoke_with_successor(String.t(), term(), term(), map()) ::
          {:ok, ApiToken.t(), String.t() | nil} | {:error, term()}
  def revoke_with_successor(token_id, successor_id, actor, context \\ %{}) do
    with uuid when is_binary(uuid) <- Repo.uuid_or_nil(token_id),
         %ApiToken{} = old <- Repo.get(ApiToken, uuid) do
      revoke_listed(old, successor_id, actor, context)
    else
      _ -> {:error, :not_found}
    end
  end

  defp revoke_listed(old, successor_id, actor, context) do
    if listed?(old.id) do
      Repo.transaction(fn ->
        with {:ok, old} <- lock_live(old.id),
             :ok <- self_revoke(old, actor),
             {:ok, successor} <- successor(old, successor_id),
             {:ok, revoked} <- revoke(old, actor, successor.id, context),
             :ok <- move(old.id, successor.id, :rotation, actor) do
          {revoked, successor.id}
        else
          {:error, reason} -> Repo.rollback({:operator_slot, reason})
        end
      end)
      |> case do
        {:ok, {revoked, moved_to}} ->
          Auth.broadcast_socket_teardown(revoked)
          {:ok, revoked, moved_to}

        {:error, _} = err ->
          Logger.warning("[Operator] #{old.id} kept its slot: #{inspect(err)}")
          err
      end
    else
      with {:ok, revoked} <- Auth.revoke_token(old, actor, context), do: {:ok, revoked, nil}
    end
  end

  @doc """
  The recovery half: inside the transaction that minted `new`, revoke the
  listed token `old_id` and move its slot to `new`. Errors:
  `:operator_list_unset`, `{:not_listed, id}`, `{:unknown_token, id}`.
  """
  @spec recover(String.t(), ApiToken.t()) :: :ok | {:error, term()}
  def recover(old_id, %ApiToken{} = new) when is_binary(old_id) do
    with :ok <- if(env_ids() == [], do: {:error, :operator_list_unset}, else: :ok),
         :ok <- if(listed?(old_id), do: :ok, else: {:error, {:not_listed, old_id}}),
         {:ok, old} <- lock(old_id),
         :ok <- revoke_if_live(old, new.id),
         do: move(old.id, new.id, :recovery, nil)
  end

  # ── checks ─────────────────────────────────────────────────────────────

  defp lock(id) do
    case Repo.uuid_or_nil(id) do
      nil -> {:error, {:unknown_token, id}}
      uuid -> lock_row(uuid) || {:error, {:unknown_token, id}}
    end
  end

  defp lock_row(uuid) do
    case Repo.one(from(t in ApiToken, where: t.id == ^uuid, lock: "FOR UPDATE")) do
      nil -> nil
      token -> {:ok, token}
    end
  end

  defp lock_live(id) do
    case lock(id) do
      {:ok, %ApiToken{revoked_at: nil} = token} -> {:ok, token}
      {:ok, _revoked} -> {:error, :revoked}
      err -> err
    end
  end

  defp self_revoke(%ApiToken{id: id}, %ApiToken{id: id}), do: :ok
  defp self_revoke(_old, _actor), do: {:error, :not_self_revoke}

  defp successor(old, id) do
    with uuid when is_binary(uuid) <- Repo.uuid_or_nil(id),
         %ApiToken{} = s <- Repo.get(ApiToken, uuid),
         true <- s.id != old.id and live?(s),
         [] <- s.permissions -- old.permissions,
         true <- minted_by?(s.id, old.id) do
      {:ok, s}
    else
      _ -> {:error, :successor_not_qualified}
    end
  end

  defp live?(%ApiToken{revoked_at: nil, expires_at: nil}), do: true

  defp live?(%ApiToken{revoked_at: nil, expires_at: at}),
    do: DateTime.compare(at, DateTime.utc_now()) == :gt

  defp live?(_), do: false

  defp minted_by?(successor_id, old_id) do
    Repo.exists?(
      from(e in Audit.Event,
        where:
          e.subject == ^successor_id and e.category == "token" and
            e.action == "token_minted" and e.actor_type == "api_token" and
            e.actor_id == ^old_id
      )
    )
  end

  # ── writes ─────────────────────────────────────────────────────────────

  defp revoke(old, actor, successor_id, context) do
    context =
      context
      |> Map.put(:after_commit, true)
      |> Map.update(:metadata, %{"operator_slot_to" => successor_id}, fn m ->
        Map.put(m, "operator_slot_to", successor_id)
      end)

    Auth.revoke_token(old, actor, context)
  end

  # Recovery runs in its own VM (a mix task or a release eval), so a socket
  # teardown broadcast would not reach the server's sockets: `after_commit`
  # skips it. The HTTP door closes on the next request.
  defp revoke_if_live(%ApiToken{revoked_at: nil} = old, new_id) do
    case Auth.revoke_token(old, nil, %{
           after_commit: true,
           metadata: %{"operator_slot_to" => new_id, "via" => "recovery"}
         }) do
      {:ok, _revoked} -> :ok
      {:error, _} = err -> err
    end
  end

  defp revoke_if_live(_revoked, _new_id), do: :ok

  defp move(old_id, new_id, via, actor) do
    now = DateTime.utc_now()

    with {:ok, _} <- put_row(old_id, "retired", nil, via, now),
         {:ok, _} <- put_row(new_id, "listed", old_id, via, now),
         {:ok, _} <- audit(old_id, new_id, via, actor) do
      :ok
    end
  end

  defp put_row(token_id, state, replaces, via, now) do
    Repo.insert(
      %__MODULE__{
        token_id: token_id,
        state: state,
        replaces_token_id: replaces,
        via: Atom.to_string(via),
        inserted_at: now,
        updated_at: now
      },
      on_conflict: [set: [state: state, replaces_token_id: replaces, updated_at: now]],
      conflict_target: :token_id
    )
  end

  defp audit(old_id, new_id, via, actor) do
    actor_fields =
      case actor do
        %ApiToken{id: id} -> %{actor_type: "api_token", actor_id: id}
        _ -> %{actor_type: "system", actor_id: "server-side recovery"}
      end

    Audit.emit(
      Map.merge(actor_fields, %{
        category: "token",
        action: "operator_token_id_moved",
        subject: new_id,
        metadata: %{"from" => old_id, "to" => new_id, "via" => Atom.to_string(via)}
      })
    )
  end

  # ── reads ──────────────────────────────────────────────────────────────

  defp row_listed?(id) do
    case Repo.uuid_or_nil(id) do
      nil ->
        false

      uuid ->
        Repo.exists?(from(o in __MODULE__, where: o.token_id == ^uuid and o.state == "listed"))
    end
  rescue
    e -> db_error(e, false)
  end

  # The retired ids count only when their token is revoked, so a retired row
  # never hides a live token's env id.
  defp rows do
    from(o in __MODULE__,
      left_join: t in ApiToken,
      on: t.id == o.token_id,
      select: {o.token_id, o.state, not is_nil(t.revoked_at)}
    )
    |> Repo.all()
    |> Enum.reduce({[], []}, fn
      {id, "listed", _}, {l, r} -> {[id | l], r}
      {id, "retired", true}, {l, r} -> {l, [id | r]}
      _, acc -> acc
    end)
  rescue
    e -> db_error(e, {[], []})
  end

  defp db_error(e, fallback) do
    Logger.warning("[Operator] operator_token_ids unreadable, env list only: #{inspect(e)}")
    fallback
  end
end
