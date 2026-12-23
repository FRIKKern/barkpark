defmodule Barkpark.StudioChat.Recorder.ClosedChat do
  @moduledoc """
  An answer that comes while its chat is closed (task-99aabf1cbf8c059d).

  A chat's Recorder writes the bot's answers into it. After 30 quiet minutes, or a
  restart of the server, there is none until somebody writes, but a host may still
  answer a message: its events are kept, and the answer stood in the chat only the
  next time a Recorder started. For the person that was no answer.

  So when a turn ends and its chat has no Recorder, the kept events are written
  here, once, as a Recorder writes them when it starts: the answer is stored, and
  an open page or app is told. The chat stays closed: nothing runs on after it,
  and the bot is given nothing. A question can only be answered in an open chat,
  so the chat says that one waits.

  A Recorder that starts meanwhile waits for this to finish (`alone/2`), and one
  that has started does the work itself, so no answer is written twice.
  """

  import Ecto.Query, only: [from: 2, where: 2, where: 3]

  require Logger

  alias Barkpark.ChatHosts.{ExecutionEvent, ExecutionLease}
  alias Barkpark.Repo
  alias Barkpark.StudioChat.{ChatNote, Recorder}

  @doc """
  Runs `fun` while nothing else reads or writes the session's kept events. The read
  inside a write is the same turn at them: `:global` lets go of a lock when a
  process that took it twice is done with the second.
  """
  def alone(session_id, fun) do
    key = {__MODULE__, session_id}

    if Process.get(key),
      do: fun.(),
      else: :global.trans({key, self()}, holding(key, fun), [node()])
  end

  defp holding(key, fun) do
    fn ->
      Process.put(key, true)

      try do
        fun.()
      after
        Process.delete(key)
      end
    end
  end

  @doc "A message's `lease` took `event`, and no Recorder was there. `over?`: its turn ended."
  def took(%ExecutionLease{turn_command: %{}, session_id: id} = lease, event, over?) do
    cond do
      Recorder.whereis(id) -> :ok
      over? and closed_question?(event) -> Barkpark.ChatHosts.mark_projected(event.id)
      over? -> alone(id, fn -> if closed?(lease), do: write(lease) end)
      event.kind == "approval_requested" -> ChatNote.add(id, "question_waiting")
      true -> :ok
    end
  end

  def took(_lease, _event, _over?), do: :ok

  # The host stopped the turn because the chat was closed on its question. The chat
  # has said so; the bot's process ending is no error to show. With more of the turn
  # still to be written, the ending belongs to it: a question asked after the chat
  # was closed would else come up as if it could be answered.
  defp closed_question?(%ExecutionEvent{id: ending, lease_id: id, kind: "terminal"}) do
    of_the_turn = from(e in ExecutionEvent, where: e.lease_id == ^id and e.id != ^ending)

    Repo.exists?(where(of_the_turn, kind: "approval_requested")) and
      not Repo.exists?(where(of_the_turn, [e], is_nil(e.projected_at)))
  end

  defp closed_question?(_event), do: false

  # Not in the middle of another turn: its answer is not whole yet. A host runs one
  # at a time, so an older one there is over, and so is one whose lease ran out: a
  # server and a host that both restarted may have left it open for good.
  defp closed?(%ExecutionLease{id: id, session_id: session_id} = lease) do
    is_nil(Recorder.whereis(session_id)) and
      not Repo.exists?(
        from(l in ExecutionLease,
          where: l.session_id == ^session_id and l.id != ^id and l.last_cursor > 0,
          where: l.status in ["leased", "running"] and is_nil(l.revoked_at),
          where: not is_nil(l.turn_command) and l.expires_at > ^DateTime.utc_now(),
          where: l.host_id != ^lease.host_id or l.inserted_at > ^lease.inserted_at
        )
      )
  end

  # The kept events stay as they are when this fails: the next Recorder has them.
  defp write(%ExecutionLease{session_id: id, provider: provider, workspace_id: workspace_id}) do
    state = Recorder.new_state(id, nil, provider, nil, nil, nil, nil, workspace_id)
    {:noreply, state} = Recorder.handle_info(:replay_registered_host_events, state)
    for timer <- [state.timer, state.agent_state_timer], timer, do: Process.cancel_timer(timer)
    :ok
  rescue
    error ->
      Logger.warning("studio chat: answer kept for later: #{Exception.message(error)}")
  end
end
