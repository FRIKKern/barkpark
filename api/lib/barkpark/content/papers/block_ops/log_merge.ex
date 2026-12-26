defmodule Barkpark.Content.Papers.BlockOps.LogMerge do
  @moduledoc """
  Bring a session draft's two logs, `events` and `conversations`, together with
  the published session's (`BlockOps.DraftBase`, `Content.SessionPublish`).

  Both rows started from the same list. When each side has only added entries,
  the result holds every entry once, in time order. Any other difference is
  `:changed`.

  A known conversation touched again is not an edit when only its `last_active`
  differs. The latest time wins, whichever side has it, and the entry keeps its
  place. A time that cannot be read, or an `id` that is missing or there twice in
  one list, is `:changed`.

  The list both rows started from is not stored, so an entry that is on one side
  only counts as added there when all of this holds:

    * its server stamp (`ts`, `first_seen`) is later than the draft. An entry
      from before the draft belongs on both sides.
    * for a conversation: the other side has none with the same `id`. Two
      versions of one conversation mean an edit. Events have no id, and two
      events logged at once, one in each row, can get the same `ts`, so an equal
      `ts` alone is not an edit. A second copy of the very same event is.
    * for an entry only the published session has: no saved version of the draft
      ever held one with its identity, whatever the rest of it said. If one did,
      the draft's author has already decided about that entry.
      `mutation_events` keeps each version, written in the same transaction as
      the draft.

  An entry that only the draft has, and that is later than the draft, is kept.

  `merge/2` is all of the above. `union/2` is for a published session made anew
  while the draft stood: it shares no list with the draft, so every entry is kept.

  To write the result, hold both rows' session locks (`SessionPublish.lock!/2`).
  """

  import Ecto.Query, only: [from: 2]

  alias Barkpark.Content.{Document, MutationEvent}
  alias Barkpark.Repo

  # {field, identity, server stamp}
  @logs [{"events", "ts", "ts"}, {"conversations", "id", "first_seen"}]

  @doc "The content fields this module answers for."
  def fields, do: Enum.map(@logs, &elem(&1, 0))

  @doc "The draft with both logs brought together, or `:changed`."
  @spec merge(%Document{}, %Document{}) :: {:ok, %Document{}} | :changed
  def merge(%Document{} = draft, %Document{} = published),
    do: each_log(draft, published, &merge_log(&1, &2, &3, draft))

  @doc """
  The draft with every entry of both rows, each once, in time order. For two rows
  that did not start from the same list. An entry that either row has is in the
  result.

  A conversation both have is one entry: the earliest `first_seen`, and what the
  latest touch said about the rest. `:changed` only when a log is not a list of
  maps.
  """
  @spec union(%Document{}, %Document{}) :: {:ok, %Document{}} | :changed
  def union(%Document{} = draft, %Document{} = published),
    do: each_log(draft, published, &union_log/3)

  defp each_log(draft, published, bring_together) do
    Enum.reduce_while(@logs, {:ok, draft}, fn {field, _, _} = log, {:ok, acc} ->
      with {:ok, ours} <- entries(draft, field),
           {:ok, theirs} <- entries(published, field),
           {:ok, merged} <- bring_together.(log, ours, theirs) do
        {:cont, {:ok, put_entries(acc, field, ours, merged)}}
      else
        :changed -> {:halt, :changed}
      end
    end)
  end

  defp entries(%Document{content: content}, field) do
    case (content || %{})[field] do
      nil -> {:ok, []}
      list when is_list(list) -> if Enum.all?(list, &is_map/1), do: {:ok, list}, else: :changed
      _other -> :changed
    end
  end

  defp put_entries(doc, _field, same, same), do: doc
  defp put_entries(doc, field, _ours, merged), do: put_in(doc.content[field], merged)

  defp union_log({field, _, stamp}, ours, theirs) do
    {ours, theirs} = join_conversations(field, ours, theirs)
    added = theirs -- ours

    if added != [] and sorted?(ours, stamp) and sorted?(added, stamp),
      do: {:ok, Enum.sort_by(ours ++ added, &time(&1, stamp), DateTime)},
      else: {:ok, ours ++ added}
  end

  # A conversation both sides hold becomes one entry in ours, and leaves theirs.
  # Without ids to go by, every entry is kept as it is.
  defp join_conversations("conversations", ours, theirs) do
    if ids?(ours) and ids?(theirs) do
      by_id = Map.new(theirs, &{&1["id"], &1})
      known = MapSet.new(ours, & &1["id"])

      {Enum.map(ours, &join_conversation(&1, by_id[&1["id"]])),
       Enum.reject(theirs, &MapSet.member?(known, &1["id"]))}
    else
      {ours, theirs}
    end
  end

  defp join_conversations(_field, ours, theirs), do: {ours, theirs}

  defp join_conversation(our, nil), do: our

  defp join_conversation(our, their) do
    ours_latest? = earlier?(their, our, "last_active")
    {older, latest} = if ours_latest?, do: {their, our}, else: {our, their}
    first = if earlier?(their, our, "first_seen"), do: their, else: our
    older |> Map.merge(latest) |> Map.merge(Map.take(first, ["first_seen"]))
  end

  defp earlier?(a, b, stamp) do
    with %DateTime{} = a <- time(a, stamp), %DateTime{} = b <- time(b, stamp) do
      DateTime.compare(a, b) == :lt
    else
      nil -> false
    end
  end

  defp merge_log(_log, same, same, _draft), do: {:ok, same}

  defp merge_log({field, _, _} = log, ours, theirs, draft) do
    with {:ok, ours, theirs} <- level_touches(field, ours, theirs),
         do: merge_added(log, ours, theirs, draft)
  end

  # Give a conversation both sides hold the latest `last_active` on both, so a
  # touch alone leaves no difference for `merge_added/4`.
  defp level_touches("conversations", ours, theirs) do
    if ids?(ours) and ids?(theirs) do
      latest = latest_by_id(ours, theirs)
      level = fn entries -> Enum.map(entries, &Map.get(latest, &1["id"], &1)) end
      {:ok, level.(ours), level.(theirs)}
    else
      :changed
    end
  end

  defp level_touches(_field, ours, theirs), do: {:ok, ours, theirs}

  # Entries that differ in more than the time, or whose time cannot be read, are
  # left out. They stay different, and `merge_added/4` answers `:changed`.
  defp latest_by_id(ours, theirs) do
    theirs = Map.new(theirs, &{&1["id"], &1})

    for our <- ours,
        their = theirs[our["id"]],
        untimed(our) == untimed(their),
        our_time = time(our, "last_active"),
        their_time = time(their, "last_active"),
        into: %{},
        do: {our["id"], if(DateTime.compare(their_time, our_time) == :gt, do: their, else: our)}
  end

  defp untimed(entry), do: Map.delete(entry, "last_active")

  defp ids?(entries) do
    ids = Enum.map(entries, & &1["id"])
    Enum.all?(ids, &is_binary/1) and Enum.uniq(ids) == ids
  end

  defp merge_added(_log, same, same, _draft), do: {:ok, same}

  defp merge_added({field, identity, stamp}, ours, theirs, draft) do
    only_ours = ours -- theirs
    only_theirs = theirs -- ours

    if ours -- only_ours == theirs -- only_theirs and
         Enum.all?(only_ours ++ only_theirs, &later?(&1, stamp, draft)) and
         distinct?(field, only_ours, theirs) and
         distinct?(field, only_theirs, ours) and
         not held_before?(draft, field, identity, only_theirs),
       do: in_time_order(ours, theirs, only_ours, only_theirs, stamp),
       else: :changed
  end

  defp later?(entry, stamp, draft) do
    case time(entry, stamp) do
      nil -> false
      at -> DateTime.compare(at, draft.inserted_at) == :gt
    end
  end

  defp distinct?("conversations", entries, others) do
    taken = MapSet.new(others, & &1["id"])
    not Enum.any?(entries, &MapSet.member?(taken, &1["id"]))
  end

  defp distinct?("events", entries, others), do: not Enum.any?(entries, &(&1 in others))

  # One side holds everything: its own order stands.
  defp in_time_order(_ours, theirs, [], _only_theirs, _stamp), do: {:ok, theirs}
  defp in_time_order(ours, _theirs, _only_ours, [], _stamp), do: {:ok, ours}

  # Both sides added. The entries before the first difference keep their place.
  # The rest is sorted, when that leaves each side's own order as it was.
  defp in_time_order(ours, theirs, _only_ours, only_theirs, stamp) do
    same = Enum.zip(ours, theirs) |> Enum.take_while(fn {a, b} -> a == b end) |> length()
    {common, ours} = Enum.split(ours, same)

    if sorted?(ours, stamp) and sorted?(Enum.drop(theirs, same), stamp),
      do: {:ok, common ++ Enum.sort_by(ours ++ only_theirs, &time(&1, stamp), DateTime)},
      else: :changed
  end

  defp sorted?(entries, stamp) do
    times = Enum.map(entries, &time(&1, stamp))
    Enum.all?(times) and times == Enum.sort(times, DateTime)
  end

  defp time(entry, stamp) do
    with at when is_binary(at) <- entry[stamp],
         {:ok, time, _offset} <- DateTime.from_iso8601(at) do
      time
    else
      _ -> nil
    end
  end

  defp held_before?(_draft, _field, _identity, []), do: false

  defp held_before?(draft, field, identity, entries) do
    query =
      from e in MutationEvent,
        where: e.dataset == ^draft.dataset and e.type == ^draft.type,
        where: e.doc_id == ^draft.doc_id and e.inserted_at >= ^draft.inserted_at,
        where:
          fragment(
            "EXISTS (SELECT 1 FROM jsonb_array_elements(?::text::jsonb) AS x(entry) WHERE ?->(?::text) @> jsonb_build_array(x.entry))",
            ^Jason.encode!(Enum.map(entries, &Map.take(&1, [identity]))),
            e.document,
            ^field
          )

    query |> in_workspace(draft.workspace_id) |> Repo.exists?()
  end

  defp in_workspace(query, nil), do: from(e in query, where: is_nil(e.workspace_id))
  defp in_workspace(query, id), do: from(e in query, where: e.workspace_id == ^id)
end
