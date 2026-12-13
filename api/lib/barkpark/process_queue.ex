defmodule Barkpark.ProcessQueue do
  @moduledoc """
  An append-only queue owned by the calling process, held OUTSIDE its process
  dictionary (gh-36594).

  A batch queues its post-commit side effects (broadcasts, webhooks, flushed
  audit events) until it commits. Kept as a list in the process dictionary, that list
  grows with the batch: about 4.8 MB for 500 deletes. Anything that reads the
  whole dictionary then copies all of it. Oban does exactly that on every
  insert outside `testing: :disabled` (`Oban.Config.get_engine/1` calls
  `Process.info(pid, :dictionary)`), and a batch enqueues one projector job
  per document, so a test batch's cost grew with the square of its size.

  Here the items live in a private ETS table owned by the calling process. The
  dictionary holds one small value under the queue's key: the table's
  reference. Items come back in push order.

  The table is created on the first `push/2`, so a process that queues nothing
  never makes one. It is deleted by `take/1` or `drop/1`, which the queue's
  owner calls when its batch commits or rolls back, and in any case when the
  process exits. A long-lived process therefore holds no table between
  batches.

  Only the owning process can use its queues: the table is `:private`, the same
  reach the process dictionary had.
  """

  @doc "Append `item` to the queue under `key`, creating the queue if needed."
  @spec push(term(), term()) :: :ok
  def push(key, item) do
    true = :ets.insert(table(key), {:erlang.unique_integer([:monotonic]), item})
    :ok
  end

  @doc "Remove the queue under `key` and return its items in push order."
  @spec take(term()) :: [term()]
  def take(key) do
    case Process.delete(key) do
      tid when is_reference(tid) ->
        items = for {_seq, item} <- :ets.tab2list(tid), do: item
        :ets.delete(tid)
        items

      _ ->
        []
    end
  end

  @doc """
  The items under `key` in push order, leaving the queue as it is. For
  inspection and tests; a flush uses `take/1`.
  """
  @spec peek(term()) :: [term()]
  def peek(key) do
    case Process.get(key) do
      tid when is_reference(tid) -> for {_seq, item} <- :ets.tab2list(tid), do: item
      _ -> []
    end
  end

  @doc "Remove the queue under `key` and its items without returning them."
  @spec drop(term()) :: :ok
  def drop(key) do
    case Process.delete(key) do
      tid when is_reference(tid) -> :ets.delete(tid)
      _ -> :ok
    end

    :ok
  end

  # `:ordered_set` keyed by a strictly increasing integer, so `tab2list/1`
  # returns the items in the order they were pushed.
  defp table(key) do
    case Process.get(key) do
      tid when is_reference(tid) ->
        tid

      _ ->
        tid = :ets.new(__MODULE__, [:ordered_set, :private])
        Process.put(key, tid)
        tid
    end
  end
end
