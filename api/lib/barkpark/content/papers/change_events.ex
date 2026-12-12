defmodule Barkpark.Content.Papers.ChangeEvents do
  @moduledoc """
  Paper writes announce themselves on the event spine (owner ruling #40,
  task-bca599e1df6cca4b).

  `upsert_paper` (Bulldocs ingest, BPML sync) and the canvas block-op doors
  saved a revision and a paper-topic PubSub frame but no `mutation_events`
  row. So `/v1/data/listen` never streamed a paper edit, Sync pull and the
  push Outbox never saw one, webhooks never fired, and site caches stayed
  stale until their 5-minute refresh. A paper written through the generic
  mutate door already emitted, which is why the gap went unnoticed.

  The ruling chose "ingest + settled bursts":

    * `announce/3` — one event right away, for an ingest or sync write
      (`persist_blocks_doc_tail`).
    * `settle/2` — for canvas ops, which autosave every few hundred
      milliseconds. Each op (re)schedules ONE `SettleWorker` job for the paper
      `settle_seconds/0` from now (Oban `unique` + `replace: scheduled_at`), so
      an editing burst produces one combined event once the editor pauses,
      not one per keystroke batch. The job carries the rev before the burst
      as `previous_rev`; the event carries the rev after it.

  A discrete HTTP write is neither (barkdown#218). The Bulldocs `ops` and
  BPML `sync` routes and the member-token `/v1/papers/:slug/ops` pass
  `change_event: :immediate`: `write/3` writes the event (and the revision
  the door opted into) in the op's own transaction, as a core document
  update does, and `fan_out/3` sends the frames after commit. The ingest and
  create upsert writes its event the same way (`record_ingest/3`). So a
  committed write always has its event, and a rolled-back one has none.

  Each event is a `mutation_events` row (`Broadcast.save_event/6`), the
  document-list and per-doc PubSub frames, and the webhook fan-out
  (`Broadcast.broadcast_document_mutation/3` with `webhooks: true`). The six
  site-autodeploy webhooks therefore fire once per ingest, once per settled
  edit burst, and once per Bulldocs `ops`/`sync` request and per
  `/v1/papers/:slug/ops` request, whose event is written in the op's own
  transaction.

  After commit (`announce/3`, `settle/2`, `fan_out/3`), a failure is logged
  and never fails the paper write: the row is already committed and the
  paper topic already told open editors. Inside the transaction
  (`write/3`, `record_ingest/3`), a failed event insert raises and takes the
  write down with it, as `Broadcast.save_event/6` does for every core write.
  """

  require Logger

  alias Barkpark.Content.{Broadcast, CallerContext, Document}
  alias Barkpark.Repo
  alias Barkpark.Content.Papers.ChangeEvents.SettleWorker

  @default_settle_seconds 10

  @doc "Seconds an editing burst must be quiet before its event fires (config `:paper_event_settle_seconds`)."
  def settle_seconds do
    case Application.get_env(:barkpark, :paper_event_settle_seconds, @default_settle_seconds) do
      n when is_integer(n) and n >= 0 -> n
      _ -> @default_settle_seconds
    end
  end

  @doc "Record and fan out one change event for `doc` now."
  @spec announce(Document.t(), String.t(), keyword()) :: :ok
  def announce(%Document{} = doc, mutation, opts \\ []) do
    previous_rev = Keyword.get(opts, :previous_rev)
    source = Keyword.get(opts, :source, :api)
    ev = Broadcast.save_event(doc, doc.type, doc.dataset, mutation, previous_rev, source)

    Broadcast.broadcast_document_mutation(doc, mutation,
      event_id: ev.id,
      previous_rev: previous_rev,
      webhooks: true
    )
  rescue
    e ->
      Logger.error(
        "paper change event FAILED for #{inspect(doc.doc_id)} (#{mutation}): " <>
          Exception.message(e) <> " — the paper write itself is committed"
      )

      :ok
  end

  @doc """
  Run a block op's row write (`update`, answering `{:ok, saved}` or
  `{:error, reason}`), and under `change_event: :immediate` record its change
  in the SAME transaction (barkdown#218): what a core document update writes
  (`Broadcast.write_atomically/1` + `tap_broadcast/8`), the `mutation_events`
  row (`"update"`, the rev it replaced, `xact_id` from the column default)
  and the opted-into revision (`save_opted_revision/2`).

  Inside a caller's transaction (the `_once` doors, a `before_commit` check)
  this joins it; otherwise it opens one around the UPDATE and the two inserts
  only. The event insert raises on failure and takes the write with it, so a
  committed op always has its event and a rolled-back one (a fence miss, a
  refused check) has none. A failed revision insert is logged and the write
  continues (`Broadcast.save_revision/6` takes a savepoint), as on every
  other write path. Returns `{:ok, saved}` with `event_id` set.

  Without `:immediate` (the canvas autosave) it is `update.()` alone.
  """
  @spec write(Document.t(), keyword(), (-> {:ok, Document.t()} | {:error, term()})) ::
          {:ok, Document.t()} | {:error, term()}
  def write(%Document{} = before, opts, update) when is_function(update, 0) do
    if immediate?(opts) do
      in_transaction(fn ->
        with {:ok, saved} <- update.() do
          save_opted_revision(saved, opts)
          {:ok, record_event(saved, "update", before.rev, opts)}
        end
      end)
    else
      update.()
    end
  end

  defp immediate?(opts), do: Keyword.get(opts, :change_event) == :immediate

  defp in_transaction(fun) do
    if Repo.in_transaction?() do
      fun.()
    else
      Repo.transaction(fn ->
        case fun.() do
          {:ok, saved} -> saved
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
    end
  end

  @doc """
  After a block op commits: under `:immediate`, the frames of the event
  `write/3` recorded (`fan_out/3`, from `previous_rev`). Otherwise the
  opted-into revision and the settled-burst event (`settle/2`, from
  `settle_previous_rev`).
  """
  @spec after_op(Document.t(), String.t() | nil, String.t() | nil, keyword()) :: :ok
  def after_op(%Document{} = saved, previous_rev, settle_previous_rev, opts) do
    if immediate?(opts) do
      fan_out(saved, previous_rev)
    else
      save_opted_revision(saved, opts)
      settle(saved, settle_previous_rev)
    end
  end

  @doc """
  Write a revision off `saved` only when the caller passed `:revision_action`.

  A block op is a keystroke-grade write (the streaming editor emits one per
  autosave), so an unconditional revision per op would turn history into a
  keylog. Only a caller that decided this op is a historical event asks: the
  paper reader's `"edit-on-link"`, `"api-ops"`, `"bulldocs-ops"`,
  `"valueref-accept-baseline"`. The actor is `:actor_user_id` plus the stamp
  (`:actor_stamp`, else the `:caller_context`'s). A failed insert is logged,
  never raised.
  """
  @spec save_opted_revision(Document.t(), keyword()) :: :ok
  def save_opted_revision(%Document{} = saved, opts) do
    with action when is_binary(action) and action != "" <- Keyword.get(opts, :revision_action),
         stamp = Keyword.get_lazy(opts, :actor_stamp, fn -> actor_stamp(opts) end),
         {:error, reason} <-
           Broadcast.save_revision(
             saved,
             saved.type,
             saved.dataset,
             action,
             Keyword.get(opts, :actor_user_id),
             stamp
           ) do
      Logger.warning(
        "paper revision (#{action}) failed for #{inspect(saved.doc_id)}: #{inspect(reason)}"
      )
    end

    :ok
  end

  defp actor_stamp(opts), do: CallerContext.actor_stamp_from_opts(opts)

  @doc """
  The ingest/create upsert's event, in the row write's transaction next to
  its history row. `existing` (the row it replaced, or nil) makes it an
  `update` or a `create`. Raises on failure, un-writing the row.
  """
  @spec record_ingest(Document.t(), Document.t() | nil, keyword()) :: Document.t()
  def record_ingest(%Document{} = doc, existing, opts) do
    {mutation, previous_rev} = ingest_mutation(existing)
    record_event(doc, mutation, previous_rev, opts)
  end

  @doc "After the ingest/create upsert commits: the frames of the event `record_ingest/3` wrote."
  @spec announce_ingest(Document.t(), Document.t() | nil, keyword()) :: :ok
  def announce_ingest(%Document{} = doc, existing, opts) do
    {mutation, previous_rev} = ingest_mutation(existing)

    # Every paper upsert records its event in the transaction today; one that
    # did not still gets the after-commit announce rather than nothing.
    if is_integer(doc.event_id),
      do: fan_out(doc, mutation, previous_rev),
      else: announce(doc, mutation, previous_rev: previous_rev, source: opts[:source] || :api)
  end

  defp ingest_mutation(%Document{rev: rev}), do: {"update", rev}
  defp ingest_mutation(_existing), do: {"create", nil}

  defp record_event(%Document{} = saved, mutation, previous_rev, opts) do
    ev =
      Broadcast.save_event(
        saved,
        saved.type,
        saved.dataset,
        mutation,
        previous_rev,
        Keyword.get(opts, :source, :api)
      )

    %{saved | event_id: ev.id}
  end

  @doc """
  After commit: the list/doc frames `/v1/data/listen` streams and the webhook
  fan-out, for an event already written. Logged, never raised: the write and
  its event are committed. A `saved` without an integer `event_id` is logged
  and skipped.
  """
  @spec fan_out(Document.t(), String.t(), String.t() | nil) :: :ok
  def fan_out(%Document{event_id: event_id} = saved, mutation \\ "update", previous_rev) do
    if is_integer(event_id) do
      Broadcast.broadcast_document_mutation(saved, mutation,
        event_id: event_id,
        previous_rev: previous_rev,
        webhooks: true
      )
    else
      # Past commit, a write without its event id cannot be framed; skipping
      # beats raising out of a write that already succeeded.
      Logger.error(
        "paper change fan-out SKIPPED for #{inspect(saved.doc_id)}: no event id " <>
          "(#{inspect(event_id)}) — the write is committed"
      )
    end

    :ok
  rescue
    e ->
      Logger.error(
        "paper change fan-out FAILED for #{inspect(saved.doc_id)}: " <>
          Exception.message(e) <> " — the write and its event are committed"
      )

      :ok
  end

  @doc """
  Schedule (or push back) the settled-burst event for `doc`. `previous_rev`
  is the paper's rev before this op; only the FIRST op of a burst sets it,
  because a replaced job keeps its original args.
  """
  @spec settle(Document.t(), String.t() | nil) :: :ok
  def settle(%Document{} = doc, previous_rev) do
    %{
      "doc_id" => doc.doc_id,
      "dataset" => doc.dataset,
      "workspace_id" => doc.workspace_id,
      "project_id" => doc.project_id,
      "previous_rev" => previous_rev
    }
    |> SettleWorker.new(
      schedule_in: settle_seconds(),
      replace: [scheduled: [:scheduled_at]]
    )
    |> Oban.insert()

    :ok
  rescue
    e ->
      Logger.error(
        "paper settle event could not be scheduled for #{inspect(doc.doc_id)}: " <>
          Exception.message(e)
      )

      :ok
  end

  defmodule SettleWorker do
    @moduledoc """
    Fires the one combined change event for a paper's settled editing burst.
    See `Barkpark.Content.Papers.ChangeEvents`.
    """

    # One scheduled job per paper: a new op inside the window moves this job's
    # `scheduled_at` instead of adding a second one.
    use Oban.Worker,
      queue: :default,
      max_attempts: 3,
      unique: [
        keys: [:doc_id, :dataset, :workspace_id, :project_id],
        states: [:scheduled],
        period: :infinity
      ]

    alias Barkpark.Content
    alias Barkpark.Content.Papers.ChangeEvents

    @impl Oban.Worker
    def perform(%Oban.Job{args: %{"doc_id" => doc_id, "dataset" => dataset} = args}) do
      scope =
        [workspace_id: args["workspace_id"], project_id: args["project_id"]]
        |> Enum.reject(fn {_k, v} -> is_nil(v) end)

      case Content.get_document(doc_id, "paper", dataset, scope) do
        {:ok, %{rev: rev} = doc} ->
          if rev != args["previous_rev"],
            do: ChangeEvents.announce(doc, "update", previous_rev: args["previous_rev"])

          :ok

        _gone ->
          # Deleted inside the window: the delete path emitted its own event.
          :ok
      end
    end
  end
end
