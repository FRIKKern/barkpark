defmodule BarkparkWeb.Studio.ChatQueued do
  @moduledoc """
  The live '⧗ queued' badge of a message sent while a turn runs (charter D43).

  The stored fact is the row's `metadata.queued`; the badge is on the open page
  alone, and goes when the message's turn begins: at Claude's `system/init`, or
  when a registered host says so (`Barkpark.ChatHosts.WaitingMessage`).
  """

  import Phoenix.Component, only: [assign: 2]

  @doc "The messages without the badge."
  def clear(messages) do
    Enum.map(messages, fn m ->
      if Map.get(m, :queued), do: Map.put(m, :queued, false), else: m
    end)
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
