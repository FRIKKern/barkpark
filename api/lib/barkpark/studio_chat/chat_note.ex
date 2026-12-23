defmodule Barkpark.StudioChat.ChatNote do
  @moduledoc """
  A line of the server's own in a chat, about something the person would otherwise
  only notice as silence (task-99aabf1cbf8c059d).

  It is a stored message of role `system`, so every client reads it, now and after
  a reload, and `metadata.notice` names what happened for one that has its own
  words. An open Studio page is told at once.
  """

  alias Barkpark.StudioChat
  alias Barkpark.StudioChat.Recorder

  @texts %{
    "message_not_delivered" =>
      "Your message was not delivered: the bot's computer was away for an hour. Send it again if you still need an answer.",
    "message_not_begun" =>
      "The bot's computer went away before it began on your message. Send it again if you still need an answer.",
    "answer_without_tools" =>
      "The server was restarted before the bot got to your last message, so it answers without its Barkpark tools.",
    "question_waiting" =>
      "The bot needs an answer from you to go on. Write to it, and its question comes up.",
    "question_closed" =>
      "The bot stopped waiting for your answer after 30 quiet minutes. Write to it to go on."
  }

  @doc "Puts the line for `notice` in the chat."
  def add(session_id, notice) do
    text = Map.fetch!(@texts, notice)
    row = %{role: "system", source_markdown: text, metadata: %{"notice" => notice}}
    StudioChat.append_message(session_id, row)
    Phoenix.PubSub.broadcast(Barkpark.PubSub, Recorder.topic(session_id), {:chat_note, text})
  end

  @doc "A quiet chat is about to close: says so when a question or an Allow is open."
  def quiet(session_id) do
    case StudioChat.get_session(session_id) do
      %{pending_approvals: n} when n > 0 -> add(session_id, "question_closed")
      _none -> :ok
    end
  end
end
