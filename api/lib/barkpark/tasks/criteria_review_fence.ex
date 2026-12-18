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
      the amender could then confirm them under another name. Moving an
      existing record with its criterion is fine, or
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
    cond do
      (minted = changed_records(was, now, :minted)) != [] ->
        {:error, {:invalid_task_content, %{"acceptance_criteria" => [minted_message(minted)]}}}

      (dropped = changed_records(was, now, :dropped)) != [] ->
        {:error, {:invalid_task_content, %{"acceptance_criteria" => [dropped_message(dropped)]}}}

      (moved = moved_claim_keys(was, now, same_row?)) != [] ->
        {:error, {:invalid_task_content, %{"claim" => [moved_message(moved)]}}}

      true ->
        :ok
    end
  end

  # The record keys under which `now` carries a record `was` did not
  # (`:minted`), or `was` carries one `now` does not (`:dropped`), counted as a
  # multiset across the whole list (an existing record may move with its
  # criterion; a copy of one is a new record).
  defp changed_records(was, now, direction) do
    case Map.get(now, "acceptance_criteria") do
      list when is_list(list) ->
        Enum.filter(@record_keys, fn key ->
          before = records(Map.get(was, "acceptance_criteria"), key) |> Enum.frequencies()
          after_write = list |> records(key) |> Enum.frequencies()

          {more, fewer} =
            if direction == :minted, do: {after_write, before}, else: {before, after_write}

          Enum.any?(more, fn {record, n} -> n > Map.get(fewer, record, 0) end)
        end)

      _ ->
        []
    end
  end

  defp records(list, key) when is_list(list) do
    Enum.flat_map(list, fn
      %{} = entry ->
        case Map.get(entry, key) do
          l when is_list(l) -> Enum.map(l, &stringify/1)
          nil -> []
          other -> [other]
        end

      _ ->
        []
    end)
  end

  defp records(_list, _key), do: []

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

  defp moved_message(keys) do
    "this write changes claim.#{Enum.join(keys, ", claim.")}, the words the claim read " <>
      "and when. A done close measures every criterion against them, so only `bp task " <>
      "claim`, its renewals and `bp task release` write them. Carry the claim verbatim " <>
      "from the row you read."
  end
end
