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

    * The env list is the root. Each row carries `root_token_id`, the env id
      its chain started from, and a `listed` row counts only while that root is
      still in the env list. Drop an id from the env list and every id its
      chain moved to drops too; clear the env list and no row counts. A live
      token's env id is always listed.
    * A slot moves only from a listed id, and the old holder is revoked in the
      same transaction, so the number of live tokens holding one slot never
      grows. Moves take one advisory lock, so two moves never interleave.
    * A rotation successor must be live, minted by the old token (its
      `token_minted` audit row names the old token) and match the old token:
      the same permissions, workspace, owner and kind. Otherwise nothing is
      revoked and nothing moves.
    * Recovery follows the chain: `--replaces <id>` finds the env id that
      `id`'s chain started from, revokes the token that holds that slot now
      (which is `id` itself when nothing moved it on) and lists the new token.
    * A database error reads as "not listed": the env list still works, the
      rows do not.
    * Every move writes a `token/operator_token_id_moved` audit row.

  `token_ids/0` is the one listed view; `listed?/1` reads it. It leaves out an
  env id whose token a move revoked (a `retired` row), so the old id leaves
  the list without an env edit. A retired row only hides an id whose token is
  revoked; a live token's env id is never hidden.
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
    field :root_token_id, :binary_id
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
    |> Enum.map(&normalize/1)
    |> Enum.reject(&(&1 == ""))
  end

  @doc """
  The whole list: the env ids, less the ids a move retired, plus the listed
  rows whose root is still an env id. Empty when the env list is empty.
  """
  @spec token_ids() :: [String.t()]
  def token_ids do
    case env_ids() do
      [] -> []
      env -> view(env, rows())
    end
  end

  @doc "True when `id` is in `token_ids/0`."
  @spec listed?(term()) :: boolean()
  def listed?(id) when is_binary(id), do: normalize(id) in token_ids()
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
        with :ok <- serialize(),
             {:ok, old} <- lock_live(old.id),
             :ok <- self_revoke(old, actor),
             {:ok, root} <- root_of(old.id, env_ids()),
             {:ok, successor} <- successor(old, successor_id),
             {:ok, revoked} <- revoke(old, actor, successor.id, context),
             :ok <- move([old.id], successor.id, root, :rotation, actor) do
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
  The recovery half: inside the transaction that minted `new`, find the slot
  `old_id`'s chain holds, revoke the token that holds it now and move it to
  `new`.

  `old_id` may be the env id or any id the slot moved through. After a
  rotation moved the env id A on to B, `--replaces A` revokes B: the slot has
  one holder, and recovery replaces that holder. `{:ok, holders}` names the
  ids it revoked (`[old_id]` when nothing moved the slot on). Errors:
  `:operator_list_unset`, `{:not_listed, id}`, `{:unknown_token, id}`.
  """
  @spec recover(String.t(), ApiToken.t()) :: {:ok, [String.t()]} | {:error, term()}
  def recover(old_id, %ApiToken{} = new) when is_binary(old_id) do
    old_id = normalize(old_id)

    with {:ok, env} <- armed_env(),
         :ok <- serialize(),
         {:ok, root} <- root_of(old_id, env),
         holders = holders(root),
         :ok <- revoke_holders(holders, new.id),
         :ok <- move(holders, new.id, root, :recovery, nil) do
      {:ok, holders}
    else
      {:error, :no_root} -> {:error, {:not_listed, old_id}}
      {:error, _} = err -> err
    end
  end

  defp armed_env do
    case env_ids() do
      [] -> {:error, :operator_list_unset}
      env -> {:ok, env}
    end
  end

  # ── chains ─────────────────────────────────────────────────────────────

  # Every slot move takes this lock first, so a rotation and a recovery of the
  # same chain never read it at the same time.
  defp serialize do
    _ = Repo.query!("SELECT pg_advisory_xact_lock(hashtext($1))", ["operator_token_ids"])
    :ok
  end

  # The env id `id`'s chain started from: `id` itself when it is an env id,
  # otherwise the root of its row while that root is still an env id.
  defp root_of(id, env) do
    cond do
      id in env -> {:ok, id}
      root = row_root(id) -> if root in env, do: {:ok, root}, else: {:error, :no_root}
      true -> {:error, :no_root}
    end
  end

  defp row_root(id) do
    case Repo.uuid_or_nil(id) do
      nil -> nil
      uuid -> Repo.one(from(o in __MODULE__, where: o.token_id == ^uuid, select: o.root_token_id))
    end
  end

  # The ids that hold `root`'s slot now: the listed rows of its chain, or the
  # env id itself when no move took the slot from it.
  defp holders(root) do
    case Repo.uuid_or_nil(root) && listed_in_chain(root) do
      [_ | _] = ids -> ids
      _ -> [root]
    end
  end

  defp listed_in_chain(root) do
    Repo.all(
      from(o in __MODULE__,
        where: o.root_token_id == ^root and o.state == "listed",
        order_by: o.token_id,
        select: o.token_id
      )
    )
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
         true <- same_place?(s, old),
         true <- minted_by?(s.id, old.id) do
      {:ok, s}
    else
      _ -> {:error, :successor_not_qualified}
    end
  end

  # The successor stands in for the old token, so it must hold what the old
  # token held: no less (Cloud would lose calls) and no more.
  defp same_place?(s, old) do
    perms(s) == perms(old) and s.workspace_id == old.workspace_id and
      s.owner_user_id == old.owner_user_id and s.kind == old.kind
  end

  defp perms(%ApiToken{permissions: p}), do: p |> List.wrap() |> Enum.uniq() |> Enum.sort()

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
  defp revoke_holders(holders, new_id) do
    Enum.reduce_while(holders, :ok, fn id, :ok ->
      with {:ok, token} <- lock(id),
           :ok <- revoke_if_live(token, new_id) do
        {:cont, :ok}
      else
        err -> {:halt, err}
      end
    end)
  end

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

  defp move([from | _] = holders, new_id, root, via, actor) do
    now = DateTime.utc_now()

    with :ok <- retire_all(holders, root, via, now),
         {:ok, _} <- put_row(new_id, "listed", from, root, via, now),
         {:ok, _} <- audit(from, new_id, root, via, actor) do
      :ok
    end
  end

  defp retire_all(ids, root, via, now) do
    Enum.reduce_while(ids, :ok, fn id, :ok ->
      case put_row(id, "retired", nil, root, via, now) do
        {:ok, _} -> {:cont, :ok}
        err -> {:halt, err}
      end
    end)
  end

  defp put_row(token_id, state, replaces, root, via, now) do
    via = Atom.to_string(via)

    Repo.insert(
      %__MODULE__{
        token_id: token_id,
        state: state,
        replaces_token_id: replaces,
        root_token_id: root,
        via: via,
        inserted_at: now,
        updated_at: now
      },
      on_conflict: [
        set: [
          state: state,
          replaces_token_id: replaces,
          root_token_id: root,
          via: via,
          updated_at: now
        ]
      ],
      conflict_target: :token_id
    )
  end

  defp audit(old_id, new_id, root, via, actor) do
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
        metadata: %{
          "from" => old_id,
          "to" => new_id,
          "root" => root,
          "via" => Atom.to_string(via)
        }
      })
    )
  end

  # ── reads ──────────────────────────────────────────────────────────────

  # The one listed view. A listed row counts only while its root is an env
  # id. A retired id counts only when its token is revoked, so a retired row
  # never hides a live token's env id.
  defp view(env, rows) do
    listed = for {id, "listed", root, _} <- rows, root in env, do: id
    retired = for {id, "retired", _, true} <- rows, do: id
    env |> Enum.reject(&(&1 in retired)) |> Kernel.++(listed) |> Enum.uniq()
  end

  defp rows do
    from(o in __MODULE__,
      left_join: t in ApiToken,
      on: t.id == o.token_id,
      select: {o.token_id, o.state, o.root_token_id, not is_nil(t.revoked_at)}
    )
    |> Repo.all()
  rescue
    e -> db_error(e, [])
  end

  defp normalize(id), do: id |> to_string() |> String.trim() |> String.downcase()

  defp db_error(e, fallback) do
    Logger.warning("[Operator] operator_token_ids unreadable, env list only: #{inspect(e)}")
    fallback
  end
end
