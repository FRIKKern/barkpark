defmodule Barkpark.Tasks.AmendmentConfirmation do
  @moduledoc """
  THE SECOND PAIR OF EYES ON AN AMENDED CRITERION (task-e9c6aa61af536112).

  `bp task stamp --amend` rewrites a criterion's wording. On 2026-10-31 three
  builders amended a criterion and stamped it met in the same breath —
  task-95ce9a7d10a721ad, task-bbcfe31c4c20b43c, task-99fa2bd0efd238d8 — so the
  one worker who moved the bar was also the only one who judged the work
  against it. Nothing in the ledger objected.

  THE RULE: after a criterion is amended, the worker who amended it cannot
  stamp it met (and cannot close `done` over it met) until a DIFFERENT worker
  confirms the new wording with `bp task stamp --confirm-amendment`.

  A confirmation is bound to ONE amendment by position, never by text: it
  records how many amendments the criterion carried when it was confirmed, and
  it only counts while that is still the count. A later amendment therefore
  needs its own confirmation, and amending A → B → A cannot resurrect the
  confirmation the first A received.

  WORKER IDS ARE COMPARED NORMALIZED (`same_worker?/2`): trimmed, case-folded
  and stripped of invisible format characters. A worker id arrives raw from the
  caller, so a byte-for-byte compare let `Builder`, `"builder "` or `builder`
  with a zero-width space confirm `builder`'s own wording. This stops a hasty
  amender, not a determined one: a confirm under any OTHER name still passes,
  because the ledger trusts the worker name it is given.

  Only the LAST amendment matters. If W amended and then V amended again, V is
  now the worker who moved the bar and W reading V's wording is the second pair
  of eyes for it.
  """

  @doc """
  The worker whose amendment of this criterion still waits for another
  worker's confirmation, or `nil` when there is none (no amendment, or the
  last one is confirmed).
  """
  @spec awaiting_amender(term()) :: String.t() | nil
  def awaiting_amender(%{} = entry) do
    amendments = list(entry, "amendments")

    case List.last(amendments) do
      %{"worker" => amender} ->
        if confirmed?(entry, length(amendments), amender), do: nil, else: amender

      _ ->
        nil
    end
  end

  def awaiting_amender(_entry), do: nil

  @doc "Whether two worker ids name the same worker, compared normalized."
  @spec same_worker?(term(), term()) :: boolean()
  def same_worker?(a, b) when is_binary(a) and is_binary(b), do: normalize(a) == normalize(b)
  def same_worker?(_a, _b), do: false

  @doc "The worker who made the criterion's last amendment, or `nil`."
  @spec last_amender(term()) :: String.t() | nil
  def last_amender(%{} = entry) do
    case List.last(list(entry, "amendments")) do
      %{"worker" => amender} -> amender
      _ -> nil
    end
  end

  def last_amender(_entry), do: nil

  @doc "How many amendments the criterion carries — the position a confirmation binds to."
  @spec amendment_count(map()) :: non_neg_integer()
  def amendment_count(%{} = entry), do: length(list(entry, "amendments"))

  @doc """
  Indices of the criteria in `list` that are met and whose last amendment, made
  by `worker`, is still unconfirmed. The close gate reads this from the
  criteria as the close would leave them.
  """
  @spec self_amended_met(term(), String.t()) :: [non_neg_integer()]
  def self_amended_met(list, worker) when is_list(list) do
    list
    |> Enum.with_index()
    |> Enum.filter(fn {entry, _index} ->
      is_map(entry) and Map.get(entry, "met") == true and
        same_worker?(awaiting_amender(entry), worker)
    end)
    |> Enum.map(fn {_entry, index} -> index end)
  end

  def self_amended_met(_list, _worker), do: []

  # ── CHANGED AFTER THE CLAIM, WHICHEVER COMMAND CHANGED IT (task-f029755fe1bf75c2)
  #
  # The rule above keys on the AMENDER, so it only ever stopped the worker who
  # ran `--amend` from sealing their own wording. Two shapes walked past it. On
  # 2026-11-22 (task-84eaacf53c52c88e) a criterion's words changed after the
  # claim, the criterion was stamped met and the task closed `done` — the close
  # asked only for the observed revision, and no second reader confirmed the new
  # words. The words can change by `--amend` (signed) or by a document write
  # (unsigned); the close must hold to the same bar for both.
  #
  # So a claim records the digest of every criterion's words as it read them
  # (`claim.criterion_digests`, see `claim_digests/1`), and at a `done` close a
  # met criterion whose words are not among them needs a confirmation from
  # someone other than its writer — whoever closes. The writer is the last
  # amender when that amendment wrote the current words, and otherwise the
  # claim holder: an unsigned rewrite names no writer, and the holder must not
  # be the only one who has read the words the task is judged against.
  #
  # A criterion seeded past the end of the claim-time list is new, not changed,
  # and stays out of this rule (a seed is born unmet and has its own fences).
  # A claim from before this field existed falls back to the signed record:
  # an amendment stamped at or after the claim's `ts_iso`.

  @doc "The short digest a claim and a confirmation record for a criterion's words."
  @spec digest(term()) :: String.t()
  def digest(text) when is_binary(text) do
    :crypto.hash(:sha256, text) |> Base.encode16(case: :lower) |> binary_part(0, 16)
  end

  def digest(_text), do: digest("")

  @doc "The per-criterion wording digests a claim stamps, in list order."
  @spec claim_digests(term()) :: [String.t()]
  def claim_digests(list) when is_list(list) do
    Enum.map(list, fn
      %{} = entry -> digest(Map.get(entry, "criterion"))
      _other -> digest(nil)
    end)
  end

  def claim_digests(_list), do: []

  @doc """
  The writer of a criterion whose words changed after `claim` was taken, or
  `nil` when its words are the ones the claim read. See the block above.
  """
  @spec changed_since_claim(term(), non_neg_integer(), term()) :: String.t() | nil
  def changed_since_claim(%{} = entry, index, %{} = claim) do
    if changed?(entry, index, claim), do: writer(entry, claim), else: nil
  end

  def changed_since_claim(_entry, _index, _claim), do: nil

  @doc """
  Indices of the met criteria in `list` whose words changed after `claim` was
  taken and that no one but their writer has confirmed. The close gate reads
  this from the criteria as the close would leave them, whoever closes.
  """
  @spec unconfirmed_since_claim(term(), term()) :: [non_neg_integer()]
  def unconfirmed_since_claim(list, %{} = claim) when is_list(list) do
    list
    |> Enum.with_index()
    |> Enum.filter(fn {entry, index} ->
      is_map(entry) and Map.get(entry, "met") == true and
        case changed_since_claim(entry, index, claim) do
          nil -> false
          writer -> not confirmed_wording?(entry, writer)
        end
    end)
    |> Enum.map(fn {_entry, index} -> index end)
  end

  def unconfirmed_since_claim(_list, _claim), do: []

  @doc """
  The close gate's refusal set over `content` as the close would leave it: the
  met criteria `closer` amended and nobody else confirmed (`self_amended_met/2`)
  plus, whoever closes, those reworded after the claim (`unconfirmed_since_claim/2`).
  """
  @spec unconfirmed_at_close(map(), String.t()) :: [non_neg_integer()]
  def unconfirmed_at_close(%{} = content, closer) do
    list = Map.get(content, "acceptance_criteria")

    (self_amended_met(list, closer) ++ unconfirmed_since_claim(list, Map.get(content, "claim")))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp changed?(entry, index, claim) do
    case Map.get(claim, "criterion_digests") do
      digests when is_list(digests) ->
        index < length(digests) and digest(Map.get(entry, "criterion")) not in digests

      _legacy ->
        case List.last(list(entry, "amendments")) do
          %{} = last -> stamped_since?(last, claim)
          _ -> false
        end
    end
  end

  # The last amender wrote the current words when its record says so (new
  # records carry `criterion_digest`), or — for an older record that does not —
  # when it was stamped under this claim.
  defp writer(entry, claim) do
    current = digest(Map.get(entry, "criterion"))

    case List.last(list(entry, "amendments")) do
      %{"worker" => amender, "criterion_digest" => ^current} when is_binary(amender) ->
        amender

      %{"worker" => amender} = last when is_binary(amender) ->
        if not Map.has_key?(last, "criterion_digest") and stamped_since?(last, claim),
          do: amender,
          else: holder(claim)

      _ ->
        holder(claim)
    end
  end

  defp holder(claim) do
    case Map.get(claim, "worker") do
      worker when is_binary(worker) -> worker
      _ -> ""
    end
  end

  defp stamped_since?(record, claim) do
    with ts when is_binary(ts) <- Map.get(record, "ts"),
         claimed when is_binary(claimed) <- Map.get(claim, "ts_iso"),
         {:ok, at, _} <- DateTime.from_iso8601(ts),
         {:ok, from, _} <- DateTime.from_iso8601(claimed) do
      DateTime.compare(at, from) != :lt
    else
      _ -> false
    end
  end

  # A confirmation of the CURRENT words: bound to the current amendment count
  # (so `--amend` A → B → A needs a new one) and, when it carries one, to the
  # digest of the words it read (so an unsigned rewrite after it needs a new one).
  defp confirmed_wording?(entry, writer) do
    count = amendment_count(entry)
    current = digest(Map.get(entry, "criterion"))

    entry
    |> list("confirmations")
    |> Enum.any?(fn
      %{"amendment" => ^count, "worker" => worker} = record ->
        not same_worker?(worker, writer) and
          Map.get(record, "criterion_digest", current) == current

      _ ->
        false
    end)
  end

  defp confirmed?(entry, count, amender) do
    entry
    |> list("confirmations")
    |> Enum.any?(fn
      %{"amendment" => ^count, "worker" => worker} -> not same_worker?(worker, amender)
      _ -> false
    end)
  end

  defp normalize(worker) do
    worker
    |> String.replace(~r/\p{Cf}/u, "")
    |> String.trim()
    |> String.downcase()
  end

  defp list(entry, key) do
    case Map.get(entry, key) do
      l when is_list(l) -> l
      _ -> []
    end
  end
end
