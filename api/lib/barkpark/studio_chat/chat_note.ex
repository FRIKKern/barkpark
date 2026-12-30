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

  @shown 80

  @texts %{
    "message_sender_access_ended" =>
      "A message was not delivered, because its sender no longer has access to this chat. Its text is still here to copy:",
    "attachment_sender_access_ended" =>
      "A message without words was not delivered, because its sender no longer has access to this chat. What was attached is still here.",
    "message_not_delivered" =>
      "Your message was not delivered: the bot's computer was away for an hour. Send it again if you still need an answer.",
    "message_not_begun" =>
      "The bot's computer went away before it began on your message. Send it again if you still need an answer.",
    "message_host_removed" =>
      "Your message was not delivered: the bot's computer was removed before it began on it.",
    "message_host_cannot_use_bot_folder" =>
      "The chat host no longer runs a bot in its own folder, so this turn was not sent. Update barkpark-chat-host.",
    "message_host_cannot_receive_attachments" =>
      "The chat host no longer receives this turn's attachments, so it was not sent. Update barkpark-chat-host, or send the words alone.",
    "answer_without_tools" =>
      "The server was restarted before the bot got to your last message, so it answers without its Barkpark tools.",
    "question_waiting" =>
      "The bot needs an answer from you to go on. Write to it, and its question comes up.",
    "question_closed" =>
      "The bot stopped waiting for your answer after 30 quiet minutes. Write to it to go on."
  }

  # Why the server ended a message that nobody had begun on (`ChatHosts`).
  @endings %{
    "host_away" => "message_not_delivered",
    "host_silent" => "message_not_begun",
    "host_removed" => "message_host_removed",
    "host_cannot_use_bot_folder" => "message_host_cannot_use_bot_folder",
    "host_cannot_receive_attachments" => "message_host_cannot_receive_attachments"
  }

  @doc "What the chat says when its message ends for `reason` before anybody began on it."
  def text(reason), do: Map.fetch!(@texts, Map.fetch!(@endings, to_string(reason)))

  @doc "Puts that in the chat."
  def not_begun(session_id, reason), do: add(session_id, Map.fetch!(@endings, reason))

  @doc "Puts the line for `notice` in the chat."
  def add(session_id, notice) do
    text = Map.fetch!(@texts, notice)
    store(session_id, notice, text)
    tell(session_id, {:chat_note, text})
  end

  @doc """
  Stores the line that a message's sender may no longer send it, with the words it
  begins with, as several may wait. Raises when it cannot, so a caller that ends the
  message in the same transaction never ends it in silence. Returns the line, for
  `tell/2` when that is done.
  """
  def store_access_ended!(session_id, words) do
    notice = "message_sender_access_ended"

    text =
      if String.trim(words) == "",
        do: Map.fetch!(@texts, "attachment_sender_access_ended"),
        else: Map.fetch!(@texts, notice) <> " “#{shown(words)}”"

    {:ok, _row} = store(session_id, notice, text)
    text
  end

  @doc "Tells the pages the chat is open on."
  def tell(session_id, message),
    do: Phoenix.PubSub.broadcast(Barkpark.PubSub, Recorder.topic(session_id), message)

  defp store(session_id, notice, text) do
    row = %{role: "system", source_markdown: text, metadata: %{"notice" => notice}}
    StudioChat.append_message(session_id, row)
  end

  defp shown(words),
    do: if(String.length(words) > @shown, do: String.slice(words, 0, @shown) <> "…", else: words)

  @doc "A quiet chat is about to close: says so when a question or an Allow is open."
  def quiet(session_id) do
    case StudioChat.get_session(session_id) do
      %{pending_approvals: n} when n > 0 -> add(session_id, "question_closed")
      _none -> :ok
    end
  end
end
