defmodule Barkpark.Studio.Desk.CommitQueue do
  @moduledoc """
  Serializes one actor's edits to one draft across Desk processes on a node.

  Each panel calls `open/3` with the same unique Registry and DynamicSupervisor.
  Only the first panel seeds the revision. A commit runs under the task supervisor
  with the edit and the latest confirmed base. Return `{status, receipt}` with
  a full field revision map and the server's event ID on success.

  Panels receive `{CommitQueue, queue_pid, message}`. A successful edit produces
  one `{:committed, id, edit, receipt}` per panel for its undo history. A failure
  sends `{:frozen, id, reason}` and keeps the head, its local state and all later
  edits. Resolve against a freshly read base before resuming or discarding.
  The queue stops when all panels have exited and it has no unsaved edits.
  """

  use GenServer, restart: :temporary

  @type key :: {term(), term(), term(), term(), term()}
  @type base :: %{rev: String.t(), field_revs: map()}
  @type edit :: %{optional(atom()) => term(), draft: term(), selection: term()}
  @type commit :: (edit(), base() -> {integer(), map()} | {:error, term()})

  defstruct [
    :base,
    :tasks,
    :flight,
    :failure,
    panels: %{},
    pending: :queue.new(),
    echoes: MapSet.new(),
    listening: []
  ]

  @doc "Join the FIFO for {actor_id, project_id, dataset, doc_type, draft_id}."
  @spec open(key(), base(), keyword()) :: GenServer.on_start()
  def open({_, _, _, _, _} = key, %{rev: rev, field_revs: fields} = base, opts)
      when is_binary(rev) and is_map(fields) do
    name = {:via, Registry, {Keyword.fetch!(opts, :registry), key}}
    supervisor = Keyword.fetch!(opts, :supervisor)
    tasks = Keyword.get(opts, :task_supervisor, Barkpark.TaskSupervisor)

    case DynamicSupervisor.start_child(supervisor, {__MODULE__, {name, base, tasks}}) do
      {:ok, pid} -> join(pid, key, base, opts)
      {:error, {:already_started, pid}} -> join(pid, key, base, opts)
      error -> error
    end
  end

  defp join(pid, key, base, opts) do
    GenServer.call(pid, :join)
    {:ok, pid}
  catch
    # The last panel can exit between the registry lookup and this call.
    :exit, {reason, _} when reason in [:normal, :noproc] -> open(key, base, opts)
  end

  @doc false
  def start_link({name, base, tasks}) do
    GenServer.start_link(__MODULE__, {base, tasks}, name: name)
  end

  @doc "Keep the edit intact until confirmed. New edits can also queue while frozen."
  @spec enqueue(pid(), edit(), commit()) :: reference()
  def enqueue(queue, %{draft: _, selection: _} = edit, commit) when is_function(commit, 2) do
    GenServer.call(queue, {:enqueue, edit, commit})
  end

  @doc """
  Forward a remote listen event to the calling panel as `{:listen, event}`.
  Hold events that race a commit until its server-assigned event ID is known.
  """
  def listen(queue, %{event_id: _} = event) do
    GenServer.cast(queue, {:listen, self(), event})
  end

  @doc "Read the confirmed base, queue status and all unsaved edits in FIFO order."
  def snapshot(queue), do: GenServer.call(queue, :snapshot)

  @doc "Retry the frozen head on the base accepted by the user."
  def resume(queue, %{rev: rev, field_revs: fields} = base)
      when is_binary(rev) and is_map(fields),
      do: GenServer.call(queue, {:resolve, :resume, base})

  @doc "Drop all frozen edits and adopt the base accepted by the user."
  def discard(queue, %{rev: rev, field_revs: fields} = base)
      when is_binary(rev) and is_map(fields),
      do: GenServer.call(queue, {:resolve, :discard, base})

  @impl true
  def init({base, tasks}), do: {:ok, %__MODULE__{base: base, tasks: tasks}}

  @impl true
  def handle_call(:join, {pid, _}, state) do
    panels = Map.put_new_lazy(state.panels, pid, fn -> Process.monitor(pid) end)
    {:reply, :ok, %{state | panels: panels}}
  end

  def handle_call({:enqueue, edit, commit}, _, state) do
    id = make_ref()
    pending = :queue.in({id, edit, commit}, state.pending)
    {:reply, id, dispatch(%{state | pending: pending})}
  end

  def handle_call(:snapshot, _, state) do
    pending = for {id, edit, _} <- :queue.to_list(state.pending), do: {id, edit}
    {:reply, %{base: state.base, status: status(state), pending: pending}, state}
  end

  def handle_call({:resolve, _, _}, _, %{failure: nil} = state) do
    {:reply, {:error, :not_frozen}, state}
  end

  def handle_call({:resolve, action, base}, _, state) do
    pending = if action == :discard, do: :queue.new(), else: state.pending
    broadcast(state, {:resolved, action, base})
    {:reply, :ok, dispatch(%{state | base: base, failure: nil, pending: pending})}
  end

  defp status(%{failure: {_, _} = failure}), do: {:frozen, failure}
  defp status(%{flight: nil}), do: :idle
  defp status(_), do: :committing

  defp dispatch(%{flight: nil, failure: nil} = state) do
    case :queue.peek(state.pending) do
      :empty ->
        state

      {:value, {_, edit, commit}} ->
        base = state.base
        task = Task.Supervisor.async_nolink(state.tasks, fn -> commit.(edit, base) end)
        %{state | flight: task.ref}
    end
  end

  defp dispatch(state), do: state

  @impl true
  def handle_cast({:listen, pid, event}, state) do
    cond do
      MapSet.member?(state.echoes, event.event_id) ->
        {:noreply, state}

      state.flight != nil ->
        {:noreply, %{state | listening: [{pid, event} | state.listening]}}

      true ->
        notify(pid, {:listen, event})
        {:noreply, state}
    end
  end

  @impl true
  def handle_info({ref, result}, %{flight: ref} = state) when is_reference(ref) do
    Process.demonitor(ref, [:flush])
    finish(state, result)
  end

  def handle_info({:DOWN, ref, :process, _, reason}, %{flight: ref} = state) do
    finish(state, {:error, {:dispatch_exit, reason}})
  end

  def handle_info({:DOWN, ref, :process, pid, _}, %{panels: panels} = state)
      when :erlang.map_get(pid, panels) == ref do
    settle(%{state | panels: Map.delete(panels, pid)})
  end

  defp finish(state, result) do
    state = confirm(%{state | flight: nil}, result)

    for {pid, event} <- Enum.reverse(state.listening),
        not MapSet.member?(state.echoes, event.event_id) do
      notify(pid, {:listen, event})
    end

    settle(dispatch(%{state | listening: []}))
  end

  defp confirm(state, {status, %{rev: rev, field_revs: fields, event_id: event_id} = receipt})
       when status in 200..299 and is_binary(rev) and rev != "" and is_map(fields) and
              is_integer(event_id) do
    {{:value, {id, edit, _}}, rest} = :queue.out(state.pending)
    broadcast(state, {:committed, id, edit, receipt})

    %{
      state
      | pending: rest,
        base: %{rev: rev, field_revs: fields},
        echoes: MapSet.put(state.echoes, event_id)
    }
  end

  # This includes 412 precondition_failed, 422 field_revision_conflict and
  # ambiguous outcomes. Never retry a write without an explicit decision.
  defp confirm(state, result) do
    {:value, {id, _, _}} = :queue.peek(state.pending)
    broadcast(state, {:frozen, id, result})
    %{state | failure: {id, result}}
  end

  defp settle(state) do
    if map_size(state.panels) == 0 and :queue.is_empty(state.pending),
      do: {:stop, :normal, state},
      else: {:noreply, state}
  end

  defp broadcast(state, message) do
    for pid <- Map.keys(state.panels), do: notify(pid, message)
  end

  defp notify(pid, message), do: send(pid, {__MODULE__, self(), message})
end
