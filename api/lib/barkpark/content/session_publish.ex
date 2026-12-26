defmodule Barkpark.Content.SessionPublish do
  @moduledoc """
  What a publish and an unpublish owe a session (`type: "session"`).

  The published row of a session is written by publishes, by logging
  (`Content.Sessions`) and by checkpoints (`BlockOps.upsert_blocks_doc/3`). A
  publish combines both logs, each entry once.

    * Events and conversations that were only added are taken into the published
      content (`LogMerge`).
    * Another checkpoint, or logs that differ in more than added entries, is
      `{:error, {:session_conflict, _}}` (409). Nothing is written and the draft
      is kept: the author chooses the text and the entries.
    * A direct publish (`publish_built_draft/4`) sends no log of its own, so the
      published one stands, as it does for a checkpoint.

  An unpublish that keeps a standing draft takes the published entries into it.

  A published session made after the draft has a log of its own. Publishing the
  draft is then a 409 of its own, `recreated`, and the unpublish it asks for
  keeps every entry of both (`LogMerge.union/2`).

  ## Lock order

  The session's locks, then the draft row, then the published row. For one
  session the published id comes before the draft id; for several they are sorted
  by published id. Every writer that takes a session lock takes it before its
  first document row: a publish and an unpublish as their first statement, a
  mutate batch for all its sessions up front (`DocumentOpsLock.lock_batch!/3`), a
  session op, logging and a checkpoint before they read.
  """

  alias Barkpark.Content.{Document, DraftId, Sessions, Writer}
  alias Barkpark.Content.Papers.BlockOps.LogMerge
  alias Barkpark.Repo

  @type_name "session"

  @doc "Take both locks of the session `id` until the transaction ends. No-op for other types."
  @spec lock!(term(), String.t()) :: :ok
  def lock!(@type_name, id) do
    published = DraftId.published_id(id)
    :ok = Sessions.lock!(published)
    :ok = Sessions.lock!(DraftId.draft_id(published))
  end

  def lock!(_type, _id), do: :ok

  @doc "`lock!/2` for every session among a batch's `{id, type}` targets, in one order."
  @spec lock_batch!([{String.t(), term()}]) :: :ok
  def lock_batch!(targets) do
    # The changeset refuses an id with a NUL (422); Postgres would raise on it here.
    ids = for {id, @type_name} <- targets, not String.contains?(id, "\0"), do: id

    ids
    |> Enum.map(&DraftId.published_id/1)
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.each(&lock!(@type_name, &1))
  end

  @doc "The published row's new attributes, with the log `published` holds."
  @spec merge(map(), Document.t(), Document.t(), keyword()) ::
          {:ok, map()} | {:error, {:session_conflict, map()}}
  def merge(attrs, %Document{} = draft, %Document{} = published, opts) do
    cond do
      opts[:source] == :sync -> {:ok, attrs}
      opts[:built_draft] -> {:ok, put_log(attrs, published)}
      recreated?(draft, published) -> conflict(draft, "recreated")
      newer_text?(draft, published) -> conflict(draft, "text")
      true -> with {:ok, merged} <- merge_log(draft, published), do: {:ok, put_log(attrs, merged)}
    end
  end

  @doc "The draft an unpublish leaves behind, with the log entries of both rows."
  @spec keep_log(Document.t(), Document.t()) :: {:ok, Document.t()} | {:error, term()}
  def keep_log(%Document{type: @type_name, doc_id: "drafts." <> _} = draft, published) do
    with {:ok, merged} when merged != draft <- keep_entries(draft, published) do
      draft
      |> Document.changeset(%{"content" => merged.content, "rev" => Writer.generate_rev()})
      |> Repo.update()
    end
  end

  def keep_log(draft, _published), do: {:ok, draft}

  # A published row younger than the draft is not the one the draft came from. It
  # counts `rev` from the start, so the two times are compared.
  defp recreated?(draft, published),
    do: DateTime.compare(published.inserted_at, draft.inserted_at) == :gt

  # Every checkpoint counts `rev` up, and logging leaves it alone.
  defp newer_text?(draft, published),
    do: (draft.content || %{})["rev"] != (published.content || %{})["rev"]

  defp keep_entries(draft, published) do
    if recreated?(draft, published),
      do: draft |> LogMerge.union(published) |> or_conflict(draft),
      else: merge_log(draft, published)
  end

  defp merge_log(draft, published), do: draft |> LogMerge.merge(published) |> or_conflict(draft)

  defp or_conflict({:ok, _merged} = ok, _draft), do: ok
  defp or_conflict(:changed, draft), do: conflict(draft, "log")

  defp put_log(attrs, row) do
    log = Map.take(row.content || %{}, LogMerge.fields())

    Map.update!(attrs, "content", fn content ->
      (content || %{}) |> Map.drop(LogMerge.fields()) |> Map.merge(log)
    end)
  end

  defp conflict(%Document{doc_id: draft_id}, reason) do
    id = DraftId.published_id(draft_id)
    {:error, {:session_conflict, %{id: id, draft: DraftId.draft_id(id), reason: reason}}}
  end

  @doc "The API error for a `:session_conflict` (`Content.Errors`)."
  @spec error(map()) :: map()
  def error(conflict) do
    %{
      code: "session_conflict",
      status: 409,
      message: message(conflict),
      hint: hint(conflict),
      details: conflict
    }
  end

  @doc "The same words on one line, for Studio."
  @spec text(map()) :: String.t()
  def text(conflict), do: message(conflict) <> " " <> hint(conflict)

  defp message(%{reason: "text", draft: draft}),
    do:
      "nothing was written: the published session has another checkpoint than #{draft} " <>
        "was made from. The draft is kept."

  defp message(%{reason: "recreated", draft: draft}),
    do:
      "nothing was written: the published session was made after #{draft}, so each can " <>
        "have entries of its own. The draft is kept."

  defp message(%{draft: draft}),
    do:
      "nothing was written: the logs of #{draft} and the published session differ in " <>
        "more than added entries. The draft is kept."

  # The unpublish combines the entries of both (`keep_log/2`). What to know about
  # a step is said before the steps.
  defp hint(%{reason: "recreated", id: id, draft: draft}) do
    "Keep the draft, do not discard it: it can have entries of its own. " <>
      "Step 2 combines both logs, so an entry you took out of the draft is there again if " <>
      "the published session has it: take it out again in step 3, before you publish. " <>
      "The draft keeps its own text and other fields, so save those you want from the " <>
      "published session in step 1, before step 2. " <>
      "From step 2 until step 4 is done, the session cannot be read and takes no events, " <>
      "also not those sent when a task is closed or a paper is published. Pause the work " <>
      "that logs to it, and log what is missing after step 4. Until then, nobody may run " <>
      "`bp session publish` or `bp session open` on it. " <>
      "1. Save what you want from `bp session view #{id}` and `bp session view #{draft}` " <>
      "in a file, <session.json>: JSON with `slug`, `blocks` and the other fields you want " <>
      "to keep, such as `title`, `status`, `ended_at` and `transcript`. " <>
      "2. Run `bp doc unpublish session #{id}`: the draft then has the events and " <>
      "conversations of both. " <>
      "3. Read the draft with `bp session view #{draft}`. To take an event out, run " <>
      "`bp doc patch session #{id} --unset 'events[N]'`; N is its place in `events`, " <>
      "counted from 0. Older versions still show it, so a secret in it must be replaced. " <>
      "4. Run `bp doc publish session #{id}`. " <>
      "5. Run `bp session publish #{id} --file <session.json>` with what you saved. " <>
      "The events stay."
  end

  defp hint(%{id: id, draft: draft, reason: reason}) do
    save =
      "The events and conversations in the published session stay. Those that only the " <>
        "draft has are discarded with it: save them somewhere else first. "

    keep =
      "To keep the text of both, read them with `bp session view #{id}` and " <>
        "`bp session view #{draft}`, and save what you want in a file, <session.json>: JSON " <>
        "with `slug`, `blocks` and the other fields you want to keep, such as `title`, " <>
        "`status`, `ended_at` and `transcript`. " <>
        "Run `bp session publish #{id} --file <session.json>`. " <>
        "Last, run `bp doc discard-draft session #{id}`."

    if reason == "log", do: save <> pause() <> keep <> " " <> remove(id), else: save <> keep
  end

  defp pause do
    "If you also take an event out (last): from `bp doc unpublish` until it is published " <>
      "again, the session cannot be read and takes no events, also not those sent when a " <>
      "task is closed or a paper is published. Pause the work that logs to it, and " <>
      "log what is missing afterwards. In that time, nobody may run `bp session publish` or " <>
      "`bp session open` on it. " <>
      "Older versions still show the event, so a secret in it must be replaced. "
  end

  defp remove(id) do
    "To take an event out on purpose, finish the steps above first. Then run " <>
      "`bp doc unpublish session #{id}`, `bp doc patch session #{id} --unset 'events[N]'` " <>
      "and `bp doc publish session #{id}`; N is its place in `events`, counted from 0."
  end
end
