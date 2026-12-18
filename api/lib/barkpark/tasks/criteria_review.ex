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
  amender when that amendment wrote them; else the caller of the document write
  that wrote them (`rewritten_by`, stamped by the document door from its caller
  context, compared by token, token owner and label); else, for an unattributed
  rewrite, the claim holder. A historical amender whose words were later
  overwritten is not the writer.

  WHICH CONFIRMATION COUNTS (`confirmed?/2`). A record with a non-blank worker,
  the digest of exactly the current words, the current amendment count and the
  baseline's `criteria_read_at`, by someone other than the writer. A record the
  stamp verb did not write (one forged into a document write) is refused at the
  document door (`Tasks.CriteriaReviewFence`), and one forged into a birth
  cannot know the read time of a claim that does not exist yet.

  LEGACY CLAIMS (no `criterion_digests`) fall back to the signed and attributed
  records: an amendment or document rewrite stamped at or after `claimed_at`,
  the claim start that renewal and pulse keep, or `ts_iso` for a claim older
  than that key.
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
          "criteria_read_at" => Map.get(prior, "criteria_read_at") || start(prior) || now
        }

      true ->
        %{"claimed_at" => start(prior) || now}
    end
  end

  defp start(claim), do: Map.get(claim, "claimed_at") || Map.get(claim, "ts_iso")

  @doc """
  Indices of the criteria in `list` changed against `claim`'s baseline that no
  one but their writer has confirmed, met or not.
  """
  @spec pending(term(), term()) :: [non_neg_integer()]
  def pending(list, %{} = claim) when is_list(list) do
    claim
    |> rows(list)
    |> Enum.reject(fn {_index, entry} -> confirmed?(entry, claim) end)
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

    cond do
      not is_map(entry) or index not in candidates(claim, list) -> :unchanged
      conflict?(writer(entry, claim), confirmer) -> :self
      true -> :ok
    end
  end

  def confirmable(_list, _index, _claim, _confirmer), do: :unchanged

  @doc """
  The document door's writer stamp: every criterion whose words this write
  introduced carries `rewritten_by` (the caller's token, user and label, and
  the digest of the words), every other criterion keeps what the row had for its
  words, and a caller-supplied `rewritten_by` never survives. Only a row with a
  baseline is stamped; a row nobody has claimed yet has no change to attribute.
  """
  @spec stamp_rewriters(list(), term(), map()) :: list()
  def stamp_rewriters(list, was_content, by) when is_list(list) do
    was =
      case was_content do
        %{"acceptance_criteria" => was} when is_list(was) -> was
        _ -> []
      end

    kept =
      Enum.reduce(was, %{}, fn
        %{"criterion" => words, "rewritten_by" => %{} = by}, acc -> Map.put(acc, words, by)
        %{"criterion" => words}, acc -> Map.put_new(acc, words, nil)
        _other, acc -> acc
      end)

    baseline? =
      match?(%{"claim" => %{"criterion_digests" => digests}} when is_list(digests), was_content)

    by = by |> Enum.reject(fn {_k, v} -> v in [nil, ""] end) |> Map.new()

    Enum.map(list, fn
      %{} = entry ->
        words = Map.get(entry, "criterion")
        entry = entry |> Map.delete("rewritten_by") |> Map.delete(:rewritten_by)

        case Map.fetch(kept, words) do
          {:ok, %{} = record} ->
            Map.put(entry, "rewritten_by", record)

          {:ok, _none} ->
            entry

          :error when baseline? and by != %{} ->
            Map.put(entry, "rewritten_by", rewrite_record(by, words))

          :error ->
            entry
        end

      other ->
        other
    end)
  end

  def stamp_rewriters(list, _was_content, _by), do: list

  # ── matching ────────────────────────────────────────────────────────────────

  # The criteria changed against the claim's baseline, as `{index, entry}`. In a
  # group of equal words, baseline slots go to unconfirmed met entries first, so
  # a confirmation on any member counts for the group.
  defp rows(claim, list) do
    case Map.get(claim, "criterion_digests") do
      base when is_list(base) -> changed_against(list, base, claim)
      _legacy -> legacy_changed(list, claim)
    end
  end

  # Every criterion a confirmation may land on: each member of a group of
  # equal words that holds more criteria than the baseline did.
  defp candidates(claim, list) do
    case Map.get(claim, "criterion_digests") do
      base when is_list(base) ->
        case regrouped(list, base) do
          nil ->
            []

          {groups, counts} ->
            for {d, g} <- groups, length(g) > Map.get(counts, d, 0), {i, _e, _d} <- g, do: i
        end

      _legacy ->
        Enum.map(legacy_changed(list, claim), &elem(&1, 0))
    end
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

  defp changed_against(list, base, claim) do
    case regrouped(list, base) do
      nil -> []
      {groups, base_counts} -> slots_taken(groups, base_counts, claim)
    end
  end

  defp slots_taken(groups, base_counts, claim) do
    groups
    |> Enum.flat_map(fn {d, group} ->
      group
      |> Enum.sort_by(fn {i, entry, _d} -> {confirmed?(entry, claim), not met?(entry), i} end)
      |> Enum.drop(Map.get(base_counts, d, 0))
    end)
    |> Enum.filter(fn {_i, entry, _d} -> is_map(entry) end)
    |> Enum.map(fn {i, entry, _d} -> {i, entry} end)
    |> Enum.sort()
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
  def writer(entry, claim) do
    current = words_digest(entry)

    case List.last(list(entry, "amendments")) do
      %{"worker" => amender, "criterion_digest" => ^current} when is_binary(amender) ->
        {:worker, amender}

      %{"worker" => amender} = last
      when is_binary(amender) and not is_map_key(last, "criterion_digest") ->
        if since?(last, "ts", claim),
          do: {:worker, amender},
          else: rewriter(entry, current, claim)

      _ ->
        rewriter(entry, current, claim)
    end
  end

  defp rewriter(entry, current, claim) do
    case Map.get(entry, "rewritten_by") do
      %{"digest" => ^current} = by when is_map_key(by, "token") or is_map_key(by, "user") ->
        {:actor, by}

      _ ->
        {:holder, holder(claim)}
    end
  end

  defp conflict?({:actor, by}, confirmer) do
    token = Map.get(confirmer, "token")
    user = Map.get(confirmer, "user")

    (is_nil(token) and is_nil(user)) or
      (is_binary(token) and token == Map.get(by, "token")) or
      (is_binary(user) and user == Map.get(by, "user")) or
      AmendmentConfirmation.same_worker?(Map.get(by, "label"), Map.get(confirmer, "worker"))
  end

  defp conflict?({_kind, worker}, confirmer),
    do: AmendmentConfirmation.same_worker?(worker, Map.get(confirmer, "worker"))

  defp confirmed?(entry, claim) when is_map(entry) do
    count = AmendmentConfirmation.amendment_count(entry)
    current = words_digest(entry)
    read_at = Map.get(claim, "criteria_read_at")
    writer = writer(entry, claim)

    entry
    |> list("confirmations")
    |> Enum.any?(fn
      %{"amendment" => ^count, "criterion_digest" => ^current, "worker" => worker} = record
      when is_binary(worker) ->
        String.trim(worker) != "" and (is_nil(read_at) or Map.get(record, "read_at") == read_at) and
          not conflict?(writer, %{
            "worker" => worker,
            "token" => Map.get(record, "authenticated_token_id"),
            "user" => Map.get(record, "authenticated_user_id")
          })

      _ ->
        false
    end)
  end

  defp confirmed?(_entry, _claim), do: false

  defp holder(claim) do
    case Map.get(claim, "worker") do
      worker when is_binary(worker) -> worker
      _ -> ""
    end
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
