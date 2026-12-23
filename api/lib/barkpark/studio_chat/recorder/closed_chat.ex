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

  import Ecto.Query, only: [from: 2]

  require Logger

  alias Barkpark.ChatHosts.{ExecutionEvent, ExecutionLease}
  alias Barkpark.Repo
  alias Barkpark.StudioChat.{ChatNote, Recorder}

  @doc "Runs `fun` while nothing else reads or writes the session's kept events."
  def alone(session_id, fun),
    do: :global.trans({{__MODULE__, session_id}, self()}, fun, [node()])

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
  # has said so; the bot's process ending is no error to show.
  defp closed_question?(%ExecutionEvent{lease_id: id, kind: "terminal"}),
    do:
      Repo.exists?(
        from(e in ExecutionEvent, where: e.lease_id == ^id and e.kind == "approval_requested")
      )

  defp closed_question?(_event), do: false

  # Not in the middle of another host's turn: its answer is not whole yet.
  defp closed?(%ExecutionLease{id: id, session_id: session_id}) do
    is_nil(Recorder.whereis(session_id)) and
      not Repo.exists?(
        from(l in ExecutionLease,
          where: l.session_id == ^session_id and l.id != ^id and l.last_cursor > 0,
          where: l.status in ["leased", "running"] and is_nil(l.revoked_at),
          where: not is_nil(l.turn_command)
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
