defmodule BarkparkWeb.Studio.ClaudeFailureLine do
  @moduledoc """
  The transcript's system line for a Claude turn that failed, on this server
  (its `result` frame) or on a registered host (an `:error` event that carries
  the same frame). `choice` is the model the chat is set to.
  """

  alias Barkpark.StudioChat.ModelChoice
  alias Barkpark.StudioChat.Provider.ClaudeResult
  alias Barkpark.StudioChat.Runtime.Event
  alias BarkparkWeb.Studio.CodexFailureLine

  @doc """
  The line for a `result` frame. What Claude Code wrote about the failure is
  already in the transcript as its own message, so it is not repeated.
  """
  @spec result(map(), String.t() | nil) :: String.t()
  def result(frame, choice) do
    cond do
      ClaudeResult.model_not_found?(frame) -> model_line(choice)
      frame["subtype"] == "success" -> "The turn ended with an error."
      true -> "The turn ended with an error (#{frame["subtype"]})."
    end
  end

  @doc "The line for a failure event. A host sends no message of its own, so the reason is in it."
  @spec event(Event.t(), String.t() | nil) :: String.t()
  def event(%Event{provider: "claude", error: error} = event, choice) do
    if ClaudeResult.model_not_found?(error),
      do: model_line(choice),
      else: CodexFailureLine.line(event)
  end

  def event(event, _choice), do: CodexFailureLine.line(event)

  defp model_line(choice) do
    "Claude Code could not use #{model(choice)}. The name may be wrong, or the sign-in Claude " <>
      "Code runs on may not have access to it. Choose another model in the menu below the " <>
      "message box, then send again." <> default_line(choice)
  end

  defp model(choice) when choice in [nil, "", "default"], do: "the model this chat is set to"
  defp model(choice), do: "#{ModelChoice.label(choice)}, the model this chat is set to"

  # New chats would run into the same model, so say who can change it.
  defp default_line(choice) do
    if is_binary(choice) and choice == ModelChoice.configured("claude"),
      do:
        " It is this server's default. An administrator can change that with " <>
          "BARKPARK_CHAT_DEFAULT_MODEL.",
      else: ""
  end
end
