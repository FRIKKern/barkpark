defmodule Barkpark.Tasks.CriteriaReview do
  @moduledoc """
  A CRITERION REWORDED AFTER THE CLAIM NEEDS A SECOND READER BEFORE A DONE
  CLOSE (task-f029755fe1bf75c2, #28352).

  `Tasks.AmendmentConfirmation` keys on the AMENDER, so it only ever stopped
  the worker who ran `--amend` from sealing their own wording. On 2026-11-22
  (task-84eaacf53c52c88e) a criterion's words changed after the claim, the
  criterion was stamped met and the task closed `done` on the observed revision
  alone. The words can change by `--amend` (signed), by a document write
  (attributed to its caller) or by a raw row write (unattributed); a close holds
  all three to the same bar.

  THE BASELINE. A claim records the digest of every criterion's words as read
  (`claim.criterion_digests`, a multiset) and when they were read
  (`claim.criteria_read_at`). A release or reap keeps the claim map, and a fresh
  claim keeps the old baseline while any change against it is unconfirmed
  (`baseline/3`), so letting the lease go does not forget the change.

  WHAT CHANGED. The criteria are matched against the baseline as a multiset of
  digests, not by position. When every baseline wording is still present, the
  extra criteria are additions (new, born unmet, with their own fences) and
  nothing needs a reader — even an addition at the front. When some baseline
  wording is gone, every criterion beyond its wording's baseline count is a
  rewrite: `[A, B] -> [B, B]` and `[A, B] -> [B, B, C]` both need a reader.

  WHO MAY NOT CONFIRM (`writer/2`). The writer of the CURRENT words: the last
  amender when that amendment wrote them (by worker name and, when `--amend`
  came with a token, by that token and its owner); else the caller of the
  document write that wrote them (`rewritten_by`, stamped by the document door
  from its caller context, compared by token, token owner and label); else, for
  an unattributed rewrite, the claim holder and every holder since the baseline
  (`baseline_holders`, kept by release and reclaim; `previous_worker` after a
  reap). A historical amender whose words were later overwritten is not the
  writer. A caller with no token cannot be told apart from an authenticated
  writer, so it never confirms one. Words repeated in the list are judged as a
  group: no writer of any copy since the baseline confirms any copy; one who
  wrote a copy before the baseline was read is a reader of the new copy.

  WHICH CONFIRMATION COUNTS (`confirmed?/3`). A record with a non-blank worker,
  the digest of exactly the current words, the current amendment count and
  exactly the baseline's read time (`read_time/1`: `criteria_read_at`, else the
  claim start — never "any"), by someone other than the writer. A record the
  stamp verb did not write (one forged into a document write) is refused at the
  document door (`Tasks.CriteriaReviewFence`), and one forged into a birth
  cannot know the read time of a claim that does not exist yet.

  LEGACY CLAIMS (no `criterion_digests`) fall back to the signed and attributed
  records: an amendment or document rewrite stamped at or after `claimed_at`,
  the claim start that renewal and pulse keep, or `ts_iso` for a claim older
  than that key. The document door stamps `rewritten_by` on every claimed row,
  legacy or not, so an ordinary document rewrite under a legacy claim is seen.
  """

  alias Barkpark.Tasks.AmendmentConfirmation

  @doc "The short digest a claim and a confirmation record for a criterion's words."
  @spec digest(term()) :: String.t()
  def digest(text) when is_binary(text) do
    :crypto.hash(:sha256, text) |> Base.encode16(case: :lower) |> binary_part(0, 16)
  end

  def digest(_text), do: digest("")

  @doc "The per-criterion wording digests a claim stamps, in list order."
  @spec claim_digests(term()) :: [String.t()]
  def claim_digests(list) when is_list(list), do: Enum.map(list, &words_digest/1)
  def claim_digests(_list), do: []

  @doc """
  The baseline keys a FRESH claim writes: the previous claim's baseline while a
  change against it is still unconfirmed, otherwise the words as read now. A
  legacy previous claim with an unconfirmed change stays legacy, from its start.
  """
  @spec baseline(term(), term(), String.t()) :: map()
  def baseline(list, prior, now) do
    cond do
      not is_map(prior) or pending(list, prior) == [] ->
        %{"criterion_digests" => claim_digests(list), "criteria_read_at" => now}

      is_list(Map.get(prior, "criterion_digests")) ->
        %{
          "criterion_digests" => Map.get(prior, "criterion_digests"),
          "criteria_read_at" => Map.get(prior, "criteria_read_at") || start(prior) || now,
          "baseline_holders" => holders(prior)
        }

      true ->
        %{"claimed_at" => start(prior) || now, "baseline_holders" => holders(prior)}
    end
  end

  @doc """
  The claim as a release leaves it: `worker` cleared and, while a change
  against the baseline is unconfirmed, the released holder kept in
  `baseline_holders`, so they cannot confirm their own unattributed rewrite
  while nobody holds the row, nor after a reclaim.
  """
  @spec release_claim(map(), term()) :: map()
  def release_claim(%{} = claim, list) do
    released = Map.put(claim, "worker", nil)

    if pending(list, claim) == [],
      do: released,
      else: Map.put(released, "baseline_holders", holders(claim))
  end

  @doc """
  The read time a confirmation binds to: the baseline's `criteria_read_at`,
  else the claim start. Exact, never a wildcard.
  """
  @spec read_time(map()) :: String.t()
  def read_time(%{} = claim),
    do: Map.get(claim, "criteria_read_at") || start(claim) || "no-claim-start"

  defp start(claim), do: Map.get(claim, "claimed_at") || Map.get(claim, "ts_iso")

  @doc """
  Indices of the criteria in `list` changed against `claim`'s baseline that no
  one but their writer has confirmed, met or not.
  """
  @spec pending(term(), term()) :: [non_neg_integer()]
  def pending(list, %{} = claim) when is_list(list) do
    claim
    |> rows(list)
    |> Enum.reject(fn {_index, entry, writers} -> confirmed?(entry, claim, writers) end)
    |> Enum.map(&elem(&1, 0))
  end

  def pending(_list, _claim), do: []

  @doc """
  Indices of the MET criteria whose words changed after the claim and that no
  one but their writer has confirmed. The close gate reads this from the
  criteria as the close would leave them, whoever closes.
  """
  @spec unconfirmed_since_claim(term(), term()) :: [non_neg_integer()]
  def unconfirmed_since_claim(list, claim) when is_list(list) do
    Enum.filter(pending(list, claim), &met?(Enum.at(list, &1)))
  end

  def unconfirmed_since_claim(_list, _claim), do: []

  @doc """
  The close gate's refusal set over `content` as the close would leave it: the
  met criteria `closer` amended and nobody else confirmed plus, whoever closes,
  those reworded after the claim.
  """
  @spec unconfirmed_at_close(map(), String.t()) :: [non_neg_integer()]
  def unconfirmed_at_close(%{} = content, closer) do
    list = Map.get(content, "acceptance_criteria")

    (AmendmentConfirmation.self_amended_met(list, closer) ++
       unconfirmed_since_claim(list, Map.get(content, "claim")))
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Whether `confirmer` (`%{"worker", "token", "user"}`) may confirm criterion
  `index` as a change since the claim: `:unchanged` when it is not one,
  `:self` when the confirmer is its writer (or cannot be told apart from an
  attributed writer), `:ok` otherwise.
  """
  @spec confirmable(term(), term(), term(), map()) :: :unchanged | :self | :ok
  def confirmable(list, index, %{} = claim, confirmer) when is_list(list) do
    entry = Enum.at(list, index)

    case Enum.find(groups(claim, list), fn {_n, members, _w} ->
           List.keymember?(members, index, 0)
         end) do
      {_n, _members, writers} when is_map(entry) ->
        if Enum.any?(writers, &conflict?(&1, confirmer)), do: :self, else: :ok

      _ ->
        :unchanged
    end
  end

  def confirmable(_list, _index, _claim, _confirmer), do: :unchanged

  @doc """
  The document door's writer stamp: every criterion whose words this write
  introduced carries `rewritten_by` (the caller's token, user and label, and
  the digest of the words), every other criterion keeps what the row had for its
  words, and a caller-supplied `rewritten_by` never survives. The row's words
  are matched one for one, as a multiset: `[A, B] -> [B, B]` keeps the old B's
  record on one copy and stamps the caller on the other; a copy that kept its
  amendment and confirmation records keeps its own stamp first. Every claimed row is
  stamped, legacy or not (a write with no caller still records the digest and
  time, and its writer falls back to the holder); a row nobody has claimed yet
  has no change to attribute.
  """
  @spec stamp_rewriters(list(), term(), map()) :: list()
  def stamp_rewriters(list, was_content, by) when is_list(list) do
    was =
      case was_content do
        %{"acceptance_criteria" => was} when is_list(was) -> was
        _ -> []
      end

    pool =
      for %{"criterion" => words} = entry <- was,
          do: {words, provenance(entry), Map.get(entry, "rewritten_by")}

    claimed? = match?(%{"claim" => %{} = claim} when map_size(claim) > 0, was_content)
    by = by |> Enum.reject(fn {_k, v} -> v in [nil, ""] end) |> Map.new()

    # A copy that kept its amendment and confirmation records keeps its own
    # writer stamp first, so a new copy of the same words never takes it.
    {slots, pool} = Enum.map_reduce(list, pool, &take_slot(&2, &1, true))

    list
    |> Enum.zip(slots)
    |> Enum.map_reduce(pool, fn
      {%{} = entry, slot}, pool ->
        words = Map.get(entry, "criterion")
        entry = entry |> Map.delete("rewritten_by") |> Map.delete(:rewritten_by)

        case if(slot == :open, do: take_slot(pool, entry, false), else: {slot, pool}) do
          {{:kept, %{} = record}, rest} ->
            {Map.put(entry, "rewritten_by", record), rest}

          {{:kept, _unattributed}, rest} ->
            {entry, rest}

          {:open, _} when claimed? ->
            {Map.put(entry, "rewritten_by", rewrite_record(by, words)), pool}

          {:open, _} ->
            {entry, pool}
        end

      {other, _slot}, pool ->
        {other, pool}
    end)
    |> elem(0)
  end

  def stamp_rewriters(list, _was_content, _by), do: list

  defp take_slot(pool, %{} = entry, exact?) do
    words = Map.get(entry, "criterion")
    prov = provenance(entry)

    case Enum.find_index(pool, fn {w, p, _} -> w == words and (p == prov or not exact?) end) do
      nil -> {:open, pool}
      i -> {{:kept, elem(Enum.at(pool, i), 2)}, List.delete_at(pool, i)}
    end
  end

  defp take_slot(pool, _other, _exact?), do: {:open, pool}

  defp provenance(entry), do: Map.take(entry, ["amendments", "confirmations"])

  # ── matching ────────────────────────────────────────────────────────────────

  # Every criterion a confirmation may land on, as `{baseline_count, members,
  # writers}`: a group of equal words holding more criteria than the baseline
  # did (or one changed legacy criterion), its `{index, entry}` members, and
  # everyone who may not confirm any of them (`group_writers/3`).
  defp groups(claim, list) do
    case Map.get(claim, "criterion_digests") do
      base when is_list(base) ->
        case regrouped(list, base) do
          nil ->
            []

          {groups, counts} ->
            for {d, g} <- groups, Map.get(counts, d, 0) < length(g) do
              n = Map.get(counts, d, 0)
              members = Enum.map(g, fn {i, e, _d} -> {i, e} end)
              {n, members, group_writers(members, length(g) - n, claim)}
            end
        end

      _legacy ->
        for {i, e} <- legacy_changed(list, claim), do: {0, [{i, e}], [writer(e, claim)]}
    end
  end

  # The criteria changed against the claim's baseline, as `{index, entry,
  # writers}`. In a group of equal words, baseline slots go to unconfirmed met
  # entries first, so a confirmation on any member counts for the group.
  defp rows(claim, list) do
    claim
    |> groups(list)
    |> Enum.flat_map(fn {n, members, writers} ->
      members
      |> Enum.sort_by(fn {i, e} -> {confirmed?(e, claim, writers), not met?(e), i} end)
      |> Enum.drop(n)
      |> Enum.filter(fn {_i, e} -> is_map(e) end)
      |> Enum.map(fn {i, e} -> {i, e, writers} end)
    end)
    |> Enum.sort()
  end

  # Every writer of a copy since the baseline; whoever wrote a copy before it
  # was read is a reader of the new copy. When fewer copies carry a writer
  # than the group grew by, the rest were written unattributed, so the holders
  # are writers too.
  defp group_writers(members, grew_by, claim) do
    fresh =
      for {_i, e} <- members,
          {w, true} <- [authored(e, claim)],
          not match?({:holder, _}, w),
          do: w

    writers = Enum.uniq(fresh)
    if length(fresh) < grew_by, do: writers ++ [{:holder, holders(claim)}], else: writers
  end

  # `nil` when every baseline wording is still present (nothing was rewritten,
  # whatever was added), else the criteria grouped by words and the baseline's
  # count of each.
  defp regrouped(list, base) do
    indexed =
      list |> Enum.with_index() |> Enum.map(fn {entry, i} -> {i, entry, words_digest(entry)} end)

    base_counts = Enum.frequencies(base)
    now_counts = Enum.frequencies(Enum.map(indexed, &elem(&1, 2)))

    if Enum.any?(base_counts, fn {d, n} -> Map.get(now_counts, d, 0) < n end),
      do: {Enum.group_by(indexed, &elem(&1, 2)), base_counts},
      else: nil
  end

  defp legacy_changed(list, claim) do
    list
    |> Enum.with_index()
    |> Enum.filter(fn {entry, _i} -> is_map(entry) and legacy_changed?(entry, claim) end)
    |> Enum.map(fn {entry, i} -> {i, entry} end)
  end

  defp legacy_changed?(entry, claim) do
    current = words_digest(entry)

    since?(List.last(list(entry, "amendments")), "ts", claim) or
      (match?(%{"digest" => ^current}, Map.get(entry, "rewritten_by")) and
         since?(Map.get(entry, "rewritten_by"), "at", claim))
  end

  # ── writer and confirmations ────────────────────────────────────────────────

  @doc false
  # The writer of the CURRENT words (see the moduledoc).
  def writer(entry, claim), do: entry |> authored(claim) |> elem(0)

  # `{writer, fresh?}`: fresh when the record naming the writer is at or after
  # the baseline's read time.
  defp authored(entry, claim) do
    current = words_digest(entry)

    case AmendmentConfirmation.current_amendment(entry) do
      %{"criterion_digest" => ^current} = amendment ->
        {amender(amendment), fresh?(amendment, "ts", claim)}

      %{} = amendment ->
        if since?(amendment, "ts", claim),
          do: {amender(amendment), true},
          else: rewriter(entry, current, claim)

      nil ->
        rewriter(entry, current, claim)
    end
  end

  # A signed amendment is compared by worker name and, when `--amend` came with
  # a token, by that token and its owner.
  defp amender(%{"worker" => worker} = amendment) do
    case Map.take(amendment, ["authenticated_token_id", "authenticated_user_id"]) do
      ids when map_size(ids) == 0 ->
        {:worker, worker}

      ids ->
        {:actor,
         %{
           "token" => Map.get(ids, "authenticated_token_id"),
           "user" => Map.get(ids, "authenticated_user_id"),
           "label" => worker
         }}
    end
  end

  defp rewriter(entry, current, claim) do
    case Map.get(entry, "rewritten_by") do
      %{"digest" => ^current} = by when is_map_key(by, "token") or is_map_key(by, "user") ->
        {{:actor, by}, fresh?(by, "at", claim)}

      _ ->
        {{:holder, holders(claim)}, false}
    end
  end

  # A caller with no token cannot be told apart from an authenticated writer.
  defp conflict?({:actor, by}, confirmer) do
    token = Map.get(confirmer, "token")
    user = Map.get(confirmer, "user")

    is_nil(token) or token == Map.get(by, "token") or
      (is_binary(user) and user == Map.get(by, "user")) or
      AmendmentConfirmation.same_worker?(Map.get(by, "label"), Map.get(confirmer, "worker"))
  end

  defp conflict?({:holder, workers}, confirmer),
    do: Enum.any?(workers, &AmendmentConfirmation.same_worker?(&1, Map.get(confirmer, "worker")))

  defp conflict?({:worker, worker}, confirmer),
    do: AmendmentConfirmation.same_worker?(worker, Map.get(confirmer, "worker"))

  defp confirmed?(entry, claim, writers) when is_map(entry) do
    count = AmendmentConfirmation.amendment_count(entry)
    current = words_digest(entry)
    read_at = read_time(claim)

    entry
    |> list("confirmations")
    |> Enum.any?(fn
      %{"amendment" => ^count, "criterion_digest" => ^current, "worker" => worker} = record
      when is_binary(worker) ->
        confirmer = %{
          "worker" => worker,
          "token" => Map.get(record, "authenticated_token_id"),
          "user" => Map.get(record, "authenticated_user_id")
        }

        String.trim(worker) != "" and Map.get(record, "read_at") == read_at and
          not Enum.any?(writers, &conflict?(&1, confirmer))

      _ ->
        false
    end)
  end

  defp confirmed?(_entry, _claim, _writers), do: false

  # Everyone who held the row since its baseline: the holder, the holders a
  # release or reclaim kept, and the worker a reap freed.
  defp holders(claim) do
    worker = Map.get(claim, "worker")
    reaped = if is_nil(worker), do: [Map.get(claim, "previous_worker")], else: []

    ([worker] ++ list(claim, "baseline_holders") ++ reaped)
    |> Enum.filter(&(is_binary(&1) and String.trim(&1) != ""))
    |> Enum.uniq()
  end

  defp rewrite_record(by, words) do
    by
    |> Map.put("digest", digest(words))
    |> Map.put("at", DateTime.utc_now() |> DateTime.to_iso8601())
  end

  # At or after the claim start. `claimed_at` survives renewal and pulse;
  # `ts_iso` is all a claim older than that key has.
  defp since?(%{} = record, key, claim) do
    with ts when is_binary(ts) <- Map.get(record, key),
         start when is_binary(start) <- start(claim),
         {:ok, at, _} <- DateTime.from_iso8601(ts),
         {:ok, from, _} <- DateTime.from_iso8601(start) do
      DateTime.compare(at, from) != :lt
    else
      _ -> false
    end
  end

  defp since?(_record, _key, _claim), do: false

  defp fresh?(%{} = record, key, claim),
    do: since?(record, key, %{"claimed_at" => read_time(claim)})

  defp words_digest(%{} = entry), do: digest(Map.get(entry, "criterion"))
  defp words_digest(_entry), do: digest(nil)

  defp met?(entry), do: is_map(entry) and Map.get(entry, "met") == true

  defp list(entry, key) do
    case Map.get(entry, key) do
      l when is_list(l) -> l
      _ -> []
    end
  end
end
