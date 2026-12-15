defmodule Barkpark.Studio.Desk.CommitQueue do
  @moduledoc """
  Serializes one actor's edits to one draft across Desk processes on a node.

  Each panel calls `open/3` with the same unique Registry and DynamicSupervisor.
  The first panel seeds the revision and sets the limits. A commit runs under
  the task supervisor with the edit and the latest confirmed base. Return
  `{status, receipt}` with a full field revision map and the server's event ID
  on success.

  Panels receive `{CommitQueue, queue_pid, message}`. A successful edit produces
  one `{:committed, id, edit, receipt}` per panel for its undo history. A failure
  sends `{:frozen, id, reason, freeze_token}` and keeps all edits and selections.
  The snapshot status is then `{:frozen, {id, reason, freeze_token}}`. After
  `commit_timeout_ms` (default 30_000), the worker is killed and the queue
  freezes with `:commit_timeout`. The server may have applied the write.
  Check the server state before resuming or discarding with that freeze's token.

  `max_pending` (default 256) includes the active edit. Panels must retain
  edits rejected with `{:error, :queue_full}`. The queue remembers the last
  `max_confirmed_ids` distinct event IDs (default 1_000). Older echoes are
  treated as remote events. During a commit or freeze, it buffers up to
  `max_buffered_events` (default 256) across panels. On overflow, panels get
  `:listen_refresh_required` instead of a partial stream when delivery resumes.

  Disconnecting removes a panel's buffered events. With no panels, the queue
  drains accepted edits and stops when empty. A frozen queue retains its
  bounded unsaved work in memory for a panel reopening the same key.
  """

  use GenServer, restart: :temporary

  @type freeze_token :: pos_integer()
  @type resolution :: :ok | {:error, :not_frozen | :stale_freeze_token}
  @type key :: {term(), term(), term(), term(), term()}
  @type base :: %{rev: String.t(), field_revs: map()}
  @type edit :: %{optional(atom()) => term(), draft: term(), selection: term()}
  @type commit :: (edit(), base() -> {integer(), map()} | {:error, term()})

  defstruct [
    :base,
    :tasks,
    :flight,
    :failure,
    :commit_timeout_ms,
    :max_pending,
    :max_confirmed_ids,
    :max_buffered_events,
    panels: %{},
    pending: :queue.new(),
    echoes: MapSet.new(),
    confirmed: :queue.new(),
    listening: []
  ]

  @doc "Join the FIFO for {actor_id, project_id, dataset, doc_type, draft_id}."
  @spec open(key(), base(), keyword()) :: GenServer.on_start()
  def open({_, _, _, _, _} = key, %{rev: rev, field_revs: fields} = base, opts)
      when is_binary(rev) and is_map(fields) do
    name = {:via, Registry, {Keyword.fetch!(opts, :registry), key}}
    supervisor = Keyword.fetch!(opts, :supervisor)

    case DynamicSupervisor.start_child(supervisor, {__MODULE__, {name, base, opts}}) do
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
  def start_link({name, base, opts}) do
    GenServer.start_link(__MODULE__, {base, opts}, name: name)
  end

  @doc "Keep the edit intact until confirmed. New edits can also queue while frozen."
  @spec enqueue(pid(), edit(), commit()) :: reference() | {:error, :queue_full}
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
  @spec resume(pid(), base(), freeze_token()) :: resolution()
  def resume(queue, %{rev: rev, field_revs: fields} = base, freeze_token)
      when is_binary(rev) and is_map(fields),
      do: GenServer.call(queue, {:resolve, :resume, base, freeze_token})

  @doc "Drop all frozen edits and adopt the base accepted by the user."
  @spec discard(pid(), base(), freeze_token()) :: resolution()
  def discard(queue, %{rev: rev, field_revs: fields} = base, freeze_token)
      when is_binary(rev) and is_map(fields),
      do: GenServer.call(queue, {:resolve, :discard, base, freeze_token})

  @impl true
  def init({base, opts}) do
    {:ok,
     %__MODULE__{
       base: base,
       tasks: Keyword.get(opts, :task_supervisor, Barkpark.TaskSupervisor),
       commit_timeout_ms: limit(opts, :commit_timeout_ms, 30_000),
       max_pending: limit(opts, :max_pending, 256),
       max_confirmed_ids: limit(opts, :max_confirmed_ids, 1_000),
       max_buffered_events: limit(opts, :max_buffered_events, 256)
     }}
  end

  # Reject invalid bounds before starting a worker. send_after/3 takes a 32-bit delay.
  defp limit(opts, key, default) do
    case Keyword.get(opts, key, default) do
      n when is_integer(n) and n in 1..4_294_967_295 -> n
      _ -> raise ArgumentError, "invalid limit for #{key}"
    end
  end

  @impl true
  def handle_call(:join, {pid, _}, state) do
    panels = Map.put_new_lazy(state.panels, pid, fn -> Process.monitor(pid) end)
    {:reply, :ok, %{state | panels: panels}}
  end

  def handle_call({:enqueue, edit, commit}, _, state) do
    if :queue.len(state.pending) >= state.max_pending do
      {:reply, {:error, :queue_full}, state}
    else
      id = make_ref()
      pending = :queue.in({id, edit, commit}, state.pending)
      {:reply, id, dispatch(%{state | pending: pending})}
    end
  end

  def handle_call(:snapshot, _, state) do
    pending = for {id, edit, _} <- :queue.to_list(state.pending), do: {id, edit}
    {:reply, %{base: state.base, status: status(state), pending: pending}, state}
  end

  def handle_call({:resolve, _, _, _}, _, %{failure: nil} = state) do
    {:reply, {:error, :not_frozen}, state}
  end

  def handle_call({:resolve, action, base, token}, _, %{failure: {_, _, token}} = state) do
    pending = if action == :discard, do: :queue.new(), else: state.pending
    broadcast(state, {:resolved, action, base})
    state = %{state | base: base, failure: nil, pending: pending}
    state = state |> flush_listening() |> dispatch()
    if done?(state), do: {:stop, :normal, :ok, state}, else: {:reply, :ok, state}
  end

  def handle_call({:resolve, _, _, _}, _, state) do
    {:reply, {:error, :stale_freeze_token}, state}
  end

  defp status(%{failure: {_, _, _} = failure}), do: {:frozen, failure}
  defp status(%{flight: nil}), do: :idle
  defp status(_), do: :committing

  defp dispatch(%{flight: nil, failure: nil} = state) do
    case :queue.peek(state.pending) do
      :empty ->
        state

      {:value, {_, edit, commit}} ->
        base = state.base

        case start_task(state.tasks, fn -> commit.(edit, base) end) do
          {:ok, task} ->
            timer =
              Process.send_after(self(), {:commit_timeout, task.ref}, state.commit_timeout_ms)

            %{state | flight: {task, timer}}

          {:error, reason} ->
            freeze(state, {:dispatch_failed, reason})
        end
    end
  end

  defp dispatch(state), do: state

  defp start_task(supervisor, fun) do
    {:ok, Task.Supervisor.async_nolink(supervisor, fun)}
  rescue
    exception -> {:error, exception}
  catch
    :exit, reason -> {:error, reason}
  end

  @impl true
  def handle_cast({:listen, pid, event}, state) do
    cond do
      not Map.has_key?(state.panels, pid) or MapSet.member?(state.echoes, event.event_id) ->
        {:noreply, state}

      state.listening == :overflow ->
        {:noreply, state}

      state.flight != nil or state.failure != nil ->
        listening =
          if length(state.listening) < state.max_buffered_events,
            do: [{pid, event} | state.listening],
            else: :overflow

        {:noreply, %{state | listening: listening}}

      true ->
        notify(pid, {:listen, event})
        {:noreply, state}
    end
  end

  @impl true
  def handle_info({ref, result}, %{flight: {%Task{ref: ref}, _}} = state) do
    Process.demonitor(ref, [:flush])
    finish(state, result)
  end

  def handle_info({:DOWN, ref, :process, _, reason}, %{flight: {%Task{ref: ref}, _}} = state) do
    finish(state, {:error, {:dispatch_exit, reason}})
  end

  def handle_info({:commit_timeout, ref}, %{flight: {%Task{ref: ref} = task, _}} = state) do
    Task.shutdown(task, :brutal_kill)
    settle(freeze(%{state | flight: nil}, :commit_timeout))
  end

  def handle_info({:DOWN, ref, :process, pid, _}, %{panels: panels} = state)
      when :erlang.map_get(pid, panels) == ref do
    panels = Map.delete(panels, pid)

    listening =
      cond do
        map_size(panels) == 0 -> []
        state.listening == :overflow -> :overflow
        true -> Enum.reject(state.listening, fn {panel, _} -> panel == pid end)
      end

    settle(%{state | panels: panels, listening: listening})
  end

  # A cancelled timer or a reply from an old worker can race the next dispatch.
  def handle_info({:commit_timeout, _}, state), do: {:noreply, state}
  def handle_info({ref, _}, state) when is_reference(ref), do: {:noreply, state}
  def handle_info({:DOWN, _, :process, _, _}, state), do: {:noreply, state}

  defp finish(%{flight: {_, timer}} = state, result) do
    Process.cancel_timer(timer)
    state = confirm(%{state | flight: nil}, result)
    settle(dispatch(state))
  end

  defp flush_listening(%{listening: :overflow} = state) do
    broadcast(state, :listen_refresh_required)
    %{state | listening: []}
  end

  defp flush_listening(state) do
    for {pid, event} <- Enum.reverse(state.listening),
        not MapSet.member?(state.echoes, event.event_id) do
      notify(pid, {:listen, event})
    end

    %{state | listening: []}
  end

  defp confirm(state, {status, %{rev: rev, field_revs: fields, event_id: event_id} = receipt})
       when status in 200..299 and is_binary(rev) and rev != "" and is_map(fields) and
              is_integer(event_id) do
    {{:value, {id, edit, _}}, rest} = :queue.out(state.pending)
    broadcast(state, {:committed, id, edit, receipt})

    %{state | pending: rest, base: %{rev: rev, field_revs: fields}}
    |> remember(event_id)
    |> flush_listening()
  end

  # This includes 412 precondition_failed, 422 field_revision_conflict and
  # ambiguous outcomes. Never retry a write without an explicit decision.
  defp confirm(state, result), do: freeze(state, result)

  defp remember(state, event_id) do
    if MapSet.member?(state.echoes, event_id) do
      state
    else
      confirmed = :queue.in(event_id, state.confirmed)
      echoes = MapSet.put(state.echoes, event_id)

      if MapSet.size(echoes) > state.max_confirmed_ids do
        {{:value, oldest}, rest} = :queue.out(confirmed)
        %{state | confirmed: rest, echoes: MapSet.delete(echoes, oldest)}
      else
        %{state | confirmed: confirmed, echoes: echoes}
      end
    end
  end

  defp freeze(state, reason) do
    {:value, {id, _, _}} = :queue.peek(state.pending)
    token = System.unique_integer([:positive, :monotonic])
    broadcast(state, {:frozen, id, reason, token})
    %{state | failure: {id, reason, token}}
  end

  defp settle(state) do
    if done?(state), do: {:stop, :normal, state}, else: {:noreply, state}
  end

  defp done?(state), do: map_size(state.panels) == 0 and :queue.is_empty(state.pending)

  defp broadcast(state, message) do
    for pid <- Map.keys(state.panels), do: notify(pid, message)
  end

  defp notify(pid, message), do: send(pid, {__MODULE__, self(), message})
end
