defmodule Barkpark.Tasks.CriteriaReviewFence do
  @moduledoc """
  A DOCUMENT WRITE CANNOT VOUCH FOR A CRITERION (task-f029755fe1bf75c2, #28352).

  A done close refuses a met criterion reworded after the claim until someone
  other than the writer of its words confirms them (`Tasks.CriteriaReview`).
  The confirmation, the amendment that names a writer, and the claim's baseline
  all live in the row a document write replaces, so a document write could
  simply carry them: `{"amendment": 0, "worker": "reviewer"}` appended to the
  confirmations of a criterion it just reworded, an amendment record naming
  someone else as the writer, or a baseline that already holds the new words.

  So a document-door write (`create_document/4`, `upsert_document/4`, and the
  mutate door's create/replace/patch that reach them) is REFUSED when it:

    * carries a `confirmations` or `amendments` record the row before it did
      not carry (only `bp task stamp --amend` / `--confirm-amendment` mint
      them), or
    * drops one the row carried: an amendment signs who wrote the words, so a
      write that keeps the words and drops it would hand them to nobody, and
      the amender could then confirm them under another name. Leaving out
      the criteria (or sending `null`) drops every record they carried, or
    * reshapes a `confirmations` or `amendments` list into anything else (a
      bare record reads as none), or
    * moves a record off its criterion: the records of a criterion travel
      with it, so a criterion still worded as before keeps them. Moving or
      rewording a whole criterion, records and all, is fine, or
    * changes the claim's `criterion_digests`, `criteria_read_at`,
      `claimed_at` or `baseline_holders` (only `bp task claim`, its renewals
      and `bp task release` write them). On the
      row itself, dropping them counts; a draft written beside a claimed
      published row may carry no claim, as before.

  `rewritten_by` needs no fence: both document doors (create/replace and
  upsert) stamp it after this fence from the caller, whatever the body said.

  NOT FENCED, like every sibling: a birth (no row before it and no published
  twin — a forged confirmation at birth cannot know the read time of a claim
  that does not exist yet, see `Tasks.CriteriaReview`), replication
  (`source: :sync`), and the sanctioned task verbs, which write through
  `Tasks.Internal.fenced_content_write/4` and never reach a document door.
  """

  alias Barkpark.Content
  alias Barkpark.Content.{Document, DraftId}
  alias Barkpark.Tasks.CriteriaReview

  @record_keys ~w(confirmations amendments)
  @claim_keys ~w(criterion_digests criteria_read_at claimed_at baseline_holders)

  @doc "Refuse a document write that mints review records or moves the baseline."
  @spec check(
          String.t() | nil,
          map(),
          String.t(),
          String.t() | nil,
          Document.t() | nil,
          keyword()
        ) ::
          :ok | {:error, {:invalid_task_content, map()}}
  def check("task", attrs, dataset, doc_id, prev_doc, opts) do
    content = Map.get(attrs, "content") || Map.get(attrs, :content)

    with true <- is_map(content),
         true <- Keyword.get(opts, :source, :api) != :sync,
         {same_row?, %{} = was} <- incumbent(doc_id, dataset, prev_doc, opts) do
      verdict(was, stringify(content), same_row?)
    else
      _ -> :ok
    end
  end

  def check(_type, _attrs, _dataset, _doc_id, _prev_doc, _opts), do: :ok

  defp verdict(was, now, same_row?) do
    {before, after_write} = {criteria(was), criteria(now)}

    cond do
      (malformed = malformed_records(now)) != [] ->
        {:error,
         {:invalid_task_content, %{"acceptance_criteria" => [malformed_message(malformed)]}}}

      (minted = changed_records(after_write, before)) != [] ->
        {:error, {:invalid_task_content, %{"acceptance_criteria" => [minted_message(minted)]}}}

      (dropped = changed_records(before, after_write)) != [] ->
        {:error, {:invalid_task_content, %{"acceptance_criteria" => [dropped_message(dropped)]}}}

      detached?(before, after_write) ->
        {:error, {:invalid_task_content, %{"acceptance_criteria" => [detached_message()]}}}

      (moved = moved_claim_keys(was, now, same_row?)) != [] ->
        {:error, {:invalid_task_content, %{"claim" => [moved_message(moved)]}}}

      true ->
        :ok
    end
  end

  # The criteria entries a write leaves. A body with no list (the key left
  # out, `null`, anything else) leaves none, so every record the row carried
  # counts as dropped.
  defp criteria(content) do
    case Map.get(content, "acceptance_criteria") do
      list when is_list(list) -> Enum.filter(list, &is_map/1)
      _ -> []
    end
  end

  # A record container that is not a list: `AmendmentConfirmation` reads it as
  # no records at all, so `[record]` rewritten as a bare `record` would hide it.
  defp malformed_records(now) do
    entries = criteria(now)

    Enum.filter(@record_keys, fn key ->
      Enum.any?(entries, fn entry -> not (is_list(entry[key]) or is_nil(entry[key])) end)
    end)
  end

  # The record keys under which `more` carries a record `fewer` does not,
  # counted as a multiset across the whole list (a copy of a record is a new
  # record). Where each record sits is `detached?/2`'s business.
  defp changed_records(more, fewer) do
    Enum.filter(@record_keys, fn key ->
      fewer_n = fewer |> Enum.flat_map(&records(&1, key)) |> Enum.frequencies()

      more
      |> Enum.flat_map(&records(&1, key))
      |> Enum.frequencies()
      |> Enum.any?(fn {record, n} -> n > Map.get(fewer_n, record, 0) end)
    end)
  end

  # A bare record counts as `[record]`. Only the row before the write can
  # still hold one (`malformed_records/1` refuses it in the body), so a row
  # left with one by an older write keeps it: dropping it is refused, and
  # repairing it to `[record]` mints nothing.
  defp records(entry, key) do
    case Map.get(entry, key) do
      l when is_list(l) -> Enum.map(l, &stringify/1)
      %{} = record -> [stringify(record)]
      _ -> []
    end
  end

  # A criterion's records travel as one bundle with it. A bundle kept under
  # the same words is in place; one now under other words means its criterion
  # was reworded, and then its old words cannot all still be there: moving C's
  # amendment onto B while C and B both keep their words would sign B's words
  # with C's writer and leave C unsigned. Whole criteria may move in the list.
  defp detached?(before, after_write) do
    {was, now} = {signed(before), signed(after_write)}
    {was_left, now_left} = {was -- now, now -- was}
    {words_was, words_now} = {words(before), words(after_write)}

    Enum.sort(Enum.map(was_left, &elem(&1, 1))) != Enum.sort(Enum.map(now_left, &elem(&1, 1))) or
      was_left
      |> Enum.frequencies_by(&elem(&1, 0))
      |> Enum.any?(fn {w, n} -> n + Map.get(words_now, w, 0) > Map.get(words_was, w, 0) end)
  end

  defp signed(entries) do
    for entry <- entries,
        bundle = {records(entry, "amendments"), records(entry, "confirmations")},
        bundle != {[], []},
        do: {CriteriaReview.digest(entry["criterion"]), bundle}
  end

  defp words(entries), do: Enum.frequencies_by(entries, &CriteriaReview.digest(&1["criterion"]))

  # On the row itself the keys must survive the write. A draft beside a
  # claimed published row may carry no claim at all (the publish door judges
  # what it would copy, `Tasks.PublishGuards`); one that carries a claim
  # carries these keys as the published row has them.
  defp moved_claim_keys(_was, %{"claim" => claim}, false) when not is_map(claim), do: []
  defp moved_claim_keys(_was, now, false) when not is_map_key(now, "claim"), do: []

  defp moved_claim_keys(was, now, _same_row?) do
    before = claim(was)
    after_write = claim(now)

    Enum.filter(@claim_keys, fn key ->
      Map.has_key?(before, key) and Map.get(before, key) != Map.get(after_write, key)
    end) ++
      Enum.filter(@claim_keys, fn key ->
        not Map.has_key?(before, key) and Map.has_key?(after_write, key)
      end)
  end

  defp claim(content) do
    case Map.get(content, "claim") do
      %{} = claim -> claim
      _ -> %{}
    end
  end

  # Same incumbent as `TerminalCriteriaFence`'s, but a draft with no published
  # twin is judged against itself: a task can live as a draft and be claimed.
  defp incumbent(doc_id, dataset, prev_doc, opts) do
    case prev_doc do
      %Document{content: %{} = content} -> {true, stringify(content)}
      _ -> {false, published(doc_id, dataset, opts)}
    end
  end

  defp published(doc_id, dataset, opts) when is_binary(doc_id) do
    with true <- DraftId.draft?(doc_id),
         pid when is_binary(pid) and pid != "" and pid != doc_id <- DraftId.published_id(doc_id),
         {:ok, %Document{content: %{} = content}} <-
           Content.get_document(pid, "task", dataset, opts) do
      stringify(content)
    else
      _ -> nil
    end
  end

  defp published(_doc_id, _dataset, _opts), do: nil

  defp stringify(%{} = map), do: Map.new(map, fn {k, v} -> {to_string(k), stringify(v)} end)
  defp stringify(list) when is_list(list), do: Enum.map(list, &stringify/1)
  defp stringify(other), do: other

  defp minted_message(keys) do
    "this write adds #{Enum.join(keys, " and ")} record(s) the row did not carry. Those " <>
      "records say who rewrote a criterion and who read the new words, and a done close " <>
      "trusts them, so only the task verbs write them: `bp task stamp --amend` and, from " <>
      "a different worker, `bp task stamp --confirm-amendment`. Carry the existing records " <>
      "verbatim and send the criteria again."
  end

  defp dropped_message(keys) do
    "this write drops #{Enum.join(keys, " and ")} record(s) the row carried. Those " <>
      "records say who rewrote a criterion and who read the new words, and a done close " <>
      "trusts them, so a write cannot remove them. Carry the existing records verbatim " <>
      "and send the criteria again."
  end

  defp malformed_message(keys) do
    "this write sets #{Enum.join(keys, " and ")} to something other than a list. A " <>
      "criterion's records are a list, and anything else reads as no records at all, so " <>
      "a write cannot reshape them. Carry the existing records verbatim and send the " <>
      "criteria again."
  end

  defp detached_message do
    "this write moves amendments or confirmations off the criterion they belong to. " <>
      "Those records say who rewrote that criterion and who read its words, so they " <>
      "stay with it: move or reword the whole criterion, records and all, and send the " <>
      "criteria again."
  end

  defp moved_message(keys) do
    "this write changes claim.#{Enum.join(keys, ", claim.")}, the words the claim read " <>
      "and when. A done close measures every criterion against them, so only `bp task " <>
      "claim`, its renewals and `bp task release` write them. Carry the claim verbatim " <>
      "from the row you read."
  end
end
