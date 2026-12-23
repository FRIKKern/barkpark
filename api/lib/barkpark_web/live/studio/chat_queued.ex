defmodule BarkparkWeb.Studio.ChatQueued do
  @moduledoc """
  The live '⧗ queued' badge of a message sent while a turn runs (charter D43).

  The stored fact is the row's `metadata.queued`; the badge is on the open page
  alone, and goes when the message's turn begins: at Claude's `system/init`, or
  when a registered host says so (`Barkpark.ChatHosts.WaitingMessage`).
  """

  import Phoenix.Component, only: [assign: 2]

  alias Barkpark.ChatHosts.WaitingMessage
  alias Barkpark.StudioChat.Runtime.Event

  @doc "The messages without the badge."
  def clear(messages) do
    Enum.map(messages, fn m ->
      if Map.get(m, :queued), do: Map.put(m, :queued, false), else: m
    end)
  end

  @doc """
  The message with these `words` waited and is not delivered after all: its badge
  goes, and nothing is under way for it.
  """
  def undelivered(socket, words, put) do
    {before, rest} =
      Enum.split_while(socket.assigns.messages, &(!(Map.get(&1, :queued) && &1.text == words)))

    socket = put.(socket, before ++ clear(Enum.take(rest, 1)) ++ Enum.drop(rest, 1))
    if socket.assigns.status == :thinking, do: assign(socket, status: :ready), else: socket
  end

  @doc """
  A turn failed. The Recorder stored what it had written, so that is an answer of
  its own here too, by the page's own `commit`, and the next turn's words do not go
  on in it. The page is ready again, but not when the error was another command's
  (an answer the host refused) and the turn goes on. An error that is tried again
  ends nothing, and neither does a malformed line.
  """
  def failed(socket, %Event{kind: kind} = event, commit) do
    if kind == :protocol_error or Event.retrying_error?(event),
      do: socket,
      else: socket |> commit.() |> assign(streaming: nil) |> ready_unless_at_work()
  end

  defp ready_unless_at_work(%{assigns: assigns} = socket) do
    if assigns.status in [:thinking, :interrupting] and
         not WaitingMessage.at_work?(assigns.store_session_id),
       do: assign(socket, status: :ready, interrupt_requested: false),
       else: socket
  end

  @doc """
  A host began on a turn. The badges go, by the page's own `put` for messages, and
  the page is at work again when the turn before it had ended.
  """
  def begun(socket, put) do
    socket = put.(socket, clear(socket.assigns.messages))

    if socket.assigns.status in [:thinking, :interrupting],
      do: socket,
      else:
        assign(socket, status: :thinking, turn_started_at_ms: System.system_time(:millisecond))
  end
end
