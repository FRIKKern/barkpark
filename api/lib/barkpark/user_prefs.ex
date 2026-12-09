defmodule Barkpark.UserPrefs do
  @moduledoc """
  A small per-account, per-workspace, per-dataset JSON key-value store
  (task-7d2a48dbf7e4bf34) — Sanity-parity for recent searches (J38) and
  list sort/view prefs (J25), which the Studio otherwise has nowhere
  durable to keep per editor (localStorage/cookies do not follow the
  editor to a second browser or device).

  Not a document store: no listen events, no history, no search
  indexing. A value is capped at 16KB by `UserPref.changeset/2`.
  """

  import Ecto.Query, warn: false
  alias Barkpark.Repo
  alias Barkpark.UserPrefs.UserPref

  @doc """
  Read one named value for `user_id` in `workspace_id`/`dataset`.
  `nil` when unset — never an error; an absent pref is not exceptional.
  """
  @spec get(binary(), binary(), String.t(), String.t()) :: map() | nil
  def get(user_id, workspace_id, dataset, key)
      when is_binary(user_id) and is_binary(workspace_id) and is_binary(dataset) and
             is_binary(key) do
    if UserPref.storable_name?(dataset, key) do
      Repo.one(
        from p in UserPref,
          where:
            p.user_id == ^user_id and p.workspace_id == ^workspace_id and p.dataset == ^dataset and
              p.key == ^key,
          select: p.value
      )
    end
  end

  @doc """
  Upsert one named value. `value` must be a JSON-encodable map (the
  changeset enforces the size cap); an invalid value or an over-length
  key/dataset returns `{:error, changeset}` and writes nothing. The answered
  pref holds the value as stored: Postgres rewrites some numbers (1e20 comes
  back as 100000000000000000000), and `etag/1` must hash what a read answers.
  """
  @spec put(binary(), binary(), String.t(), String.t(), map()) ::
          {:ok, UserPref.t()} | {:error, Ecto.Changeset.t()}
  def put(user_id, workspace_id, dataset, key, value) when is_map(value) do
    attrs = %{
      user_id: user_id,
      workspace_id: workspace_id,
      dataset: dataset,
      key: key,
      value: value
    }

    %UserPref{}
    |> UserPref.changeset(attrs)
    |> Repo.insert(
      on_conflict: {:replace, [:value, :updated_at]},
      conflict_target: [:user_id, :workspace_id, :dataset, :key],
      returning: [:value]
    )
  end

  @doc """
  Replace the whole value only if the stored one is still the one a tag in
  `tags` names (task-f88365602c49be57), so a PUT that lands late cannot undo
  a newer change. The compare and the write run under the row lock PATCH
  takes. `"*"` names any stored value. An unset key matches no tag, so it is
  refused and stays unset.

  `{:error, {:precondition_failed, actual}}` (the stored value's tag, `nil`
  when unset) on a mismatch and `{:error, changeset}` for a value or name
  `put/5` refuses. Neither writes.
  """
  @spec put_if_match(binary(), binary(), String.t(), String.t(), map(), [String.t()]) ::
          {:ok, UserPref.t()}
          | {:error, {:precondition_failed, String.t() | nil} | Ecto.Changeset.t()}
  def put_if_match(user_id, workspace_id, dataset, key, value, tags)
      when is_map(value) and is_list(tags) do
    scope = %{user_id: user_id, workspace_id: workspace_id, dataset: dataset, key: key}
    changeset = UserPref.changeset(%UserPref{}, Map.put(scope, :value, value))

    if changeset.valid?,
      do: Repo.transaction(fn -> replace_if_match(scope, value, tags) end),
      else: {:error, changeset}
  end

  defp replace_if_match(scope, value, tags) do
    pref = locked_pref(scope)
    actual = pref && etag(pref.value)

    with true <- ("*" in tags and actual != nil) or actual in tags,
         {:ok, pref} <-
           pref |> UserPref.changeset(%{value: value}) |> Repo.update(returning: [:value]) do
      pref
    else
      false -> Repo.rollback({:precondition_failed, actual})
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  @doc """
  Create the value only if the key is unset (`If-None-Match: *`,
  task-c1f9452e1b8216ee), so a create cannot overwrite a value another writer
  made in between; `If-Match` cannot say "unset", since no tag names it.

  The compare and the write are one statement: `INSERT … ON CONFLICT DO
  NOTHING` on the key's unique index. A set key inserts nothing; of two creates
  at once, the second waits on the first's insert, then inserts nothing; a
  create waiting on a DELETE inserts once the DELETE commits. No separate
  locked read is needed, as it is for If-Match, which compares a value.

  `{:error, {:precondition_failed, actual}}` (the stored value's tag, read
  after the refused insert; `nil` if it was deleted in between) when the key
  is set, and `{:error, changeset}` for a value or name `put/5` refuses.
  Neither writes. The answered pref holds the value as stored.
  """
  @spec put_if_absent(binary(), binary(), String.t(), String.t(), map()) ::
          {:ok, UserPref.t()}
          | {:error, {:precondition_failed, String.t() | nil} | Ecto.Changeset.t()}
  def put_if_absent(user_id, workspace_id, dataset, key, value) when is_map(value) do
    scope = %{user_id: user_id, workspace_id: workspace_id, dataset: dataset, key: key}
    changeset = UserPref.changeset(%UserPref{}, Map.put(scope, :value, value))

    if changeset.valid?, do: create_if_absent(scope, value), else: {:error, changeset}
  end

  defp create_if_absent(scope, value) do
    case insert_unless_present(scope, value) do
      {1, [pref]} -> {:ok, pref}
      {0, []} -> {:error, {:precondition_failed, scope |> stored_pref() |> tag_of()}}
    end
  end

  defp insert_unless_present(scope, value) do
    now = DateTime.utc_now()
    row = Map.merge(scope, %{value: value, inserted_at: now, updated_at: now})

    Repo.insert_all(UserPref, [row],
      on_conflict: :nothing,
      conflict_target: [:user_id, :workspace_id, :dataset, :key],
      returning: [:value]
    )
  end

  defp stored_pref(scope), do: Repo.one(scope_query(scope))
  defp tag_of(pref), do: pref && etag(pref.value)

  defp scope_query(scope) do
    from p in UserPref,
      where:
        p.user_id == ^scope.user_id and p.workspace_id == ^scope.workspace_id and
          p.dataset == ^scope.dataset and p.key == ^scope.key
  end

  defp locked_pref(scope), do: scope |> scope_query() |> lock("FOR UPDATE") |> Repo.one()

  @doc """
  A stored value's tag, as the `ETag` header carries it: a quoted hash of its
  JSON with every object's keys sorted, so one value has one tag on any
  server and whatever wrote it. `nil` for an unset key.
  """
  @spec etag(map() | nil) :: String.t() | nil
  def etag(nil), do: nil

  def etag(value) when is_map(value) do
    digest = :crypto.hash(:sha256, Jason.encode_to_iodata!(canonical(value)))
    ~s("#{Base.encode16(binary_part(digest, 0, 16), case: :lower)}")
  end

  defp canonical(map) when is_map(map) do
    map
    |> Enum.sort_by(fn {key, _} -> key end)
    |> Enum.map(fn {key, item} -> {key, canonical(item)} end)
    |> Jason.OrderedObject.new()
  end

  defp canonical(list) when is_list(list), do: Enum.map(list, &canonical/1)
  defp canonical(other), do: other

  @type list_op ::
          {:push_front | :add | :remove | :set | :replace_by_key | :remove_by_key, String.t(),
           term(), pos_integer() | nil}
          | {:edit, String.t(), (list() -> {:ok, list()} | {:error, term()}), boolean()}

  @doc """
  Edit `value[field]` in one transaction under a row lock, so two tabs,
  devices or servers editing the same key both land. Each operation keeps
  the rest of `value` and answers the new `value` as stored (see `put/5`).

    * `:set` — make `item` the value of top-level `field`, whatever it held
      (task-e016c981d677f3aa). The way to change one field of an object
      without a read-change-PUT that can lose a concurrent change.
    * `:push_front` — move `item` to the front, drop its other copies, keep
      the first `max` (all when `nil`).
    * `:add` — append `item` unless present.
    * `:remove` — drop every copy of `item`. On an absent key or field it
      writes nothing (`{:ok, nil}` for an absent key).
    * `:replace_by_key` — put `item` (a map with a `"key"`) in place of the
      list's maps with that same `"key"`; none, and the list is as it was.
    * `:remove_by_key` — drop the list's maps whose `"key"` is `item`.
      Both name a row by its key, so a change made by another tab to another
      row is kept (Vision's saved queries, `Desk.VisionSaved`). Like
      `:remove`, neither creates an absent key.
    * `:edit` — call a function with the current list under the lock.
      `{:ok, list}` saves the new list and `{:error, reason}` rolls back.
      The last argument says whether to create a missing pref.

  A list op treats a missing field as an empty list. The built-in edits
  are idempotent.
  `{:error, :not_a_list}` when a list op's `value[field]` holds anything
  else; `{:error, changeset}` for an over-long key or dataset or past the
  size cap. None of these write.
  """
  @spec apply_list_op(binary(), binary(), String.t(), String.t(), list_op()) ::
          {:ok, map() | nil} | {:error, term()}
  def apply_list_op(user_id, workspace_id, dataset, key, {op, field, item, max}) do
    scope = %{user_id: user_id, workspace_id: workspace_id, dataset: dataset, key: key}

    # A remove (or a keyed op) never inserts, so its locked read would be the
    # first to raise.
    if UserPref.storable_name?(dataset, key),
      do: locked_op(scope, op, field, item, max),
      else: {:error, UserPref.changeset(%UserPref{}, Map.put(scope, :value, %{}))}
  end

  defp locked_op(scope, op, field, item, max) do
    Repo.transaction(fn ->
      create? = op in [:push_front, :add, :set] or (op == :edit and max == true)

      with {:ok, pref} <- locked_row(scope, create?),
           {:ok, value} <- change(pref, op, field, item, max) do
        value
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp locked_row(scope, create?) do
    with :ok <- if(create?, do: insert_empty(scope), else: :ok) do
      case Repo.one(
             from p in UserPref,
               where:
                 p.user_id == ^scope.user_id and p.workspace_id == ^scope.workspace_id and
                   p.dataset == ^scope.dataset and p.key == ^scope.key,
               lock: "FOR UPDATE"
           ) do
        nil when create? -> locked_row(scope, create?)
        pref -> {:ok, pref}
      end
    end
  end

  defp insert_empty(scope) do
    %UserPref{}
    |> UserPref.changeset(Map.put(scope, :value, %{}))
    |> Repo.insert(
      on_conflict: :nothing,
      conflict_target: [:user_id, :workspace_id, :dataset, :key]
    )
    |> case do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp change(nil, _op, _field, _item, _max), do: {:ok, nil}

  defp change(pref, :set, field, item, _max), do: write_field(pref, field, item)

  defp change(pref, :edit, field, edit, _create?) do
    with {:ok, list} <- list_at(pref.value, field),
         {:ok, edited} <- edit.(list) do
      if list == edited, do: {:ok, pref.value}, else: write_field(pref, field, edited)
    end
  end

  defp change(pref, op, field, item, max) do
    with {:ok, list} <- list_at(pref.value, field) do
      case edit(op, list, item, max) do
        [] when not is_map_key(pref.value, field) -> {:ok, pref.value}
        edited -> write_field(pref, field, edited)
      end
    end
  end

  defp write_field(pref, field, item) do
    pref
    |> UserPref.changeset(%{value: Map.put(pref.value, field, item)})
    |> Repo.update(returning: [:value])
    |> case do
      {:ok, pref} -> {:ok, pref.value}
      error -> error
    end
  end

  defp list_at(value, field) do
    case Map.get(value, field, []) do
      list when is_list(list) -> {:ok, list}
      _ -> {:error, :not_a_list}
    end
  end

  defp edit(:push_front, list, item, max) do
    kept = [item | Enum.reject(list, &(&1 === item))]
    if max, do: Enum.take(kept, max), else: kept
  end

  defp edit(:add, list, item, _max), do: if(item in list, do: list, else: list ++ [item])
  defp edit(:remove, list, item, _max), do: Enum.reject(list, &(&1 === item))

  defp edit(:replace_by_key, list, %{"key" => key} = item, _max),
    do: Enum.map(list, &if(keyed?(&1, key), do: item, else: &1))

  defp edit(:replace_by_key, list, _item, _max), do: list
  defp edit(:remove_by_key, list, key, _max), do: Enum.reject(list, &keyed?(&1, key))

  defp keyed?(%{"key" => key}, key), do: true
  defp keyed?(_row, _key), do: false

  @doc """
  Delete one named value. Idempotent — deleting an absent key is `{:ok, 0}`.

  Returns the row count, not a bare `:ok` (pds-bl-sentinel-ok-returner-population:
  a callee that performs a Repo write and throws the result away one frame
  below its caller can never report failure upward). There is no failure mode
  today — `delete_all` on this table cannot itself error — but the count is a
  real signal a caller may want (idempotent no-op vs an actual row removed).
  """
  @spec delete(binary(), binary(), String.t(), String.t()) :: {:ok, non_neg_integer()}
  def delete(user_id, workspace_id, dataset, key) do
    if UserPref.storable_name?(dataset, key),
      do: delete_row(user_id, workspace_id, dataset, key),
      else: {:ok, 0}
  end

  defp delete_row(user_id, workspace_id, dataset, key) do
    {count, _} =
      Repo.delete_all(
        from p in UserPref,
          where:
            p.user_id == ^user_id and p.workspace_id == ^workspace_id and
              p.dataset == ^dataset and p.key == ^key
      )

    {:ok, count}
  end
end
