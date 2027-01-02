defmodule BarkparkWeb.Studio.ClaudeFailureLineTest do
  @moduledoc """
  The line a person reads when a Claude turn failed (task-d0fa3f8e9d43fce5).
  Every failed call ends the turn with `subtype: "success"`, so the old line said
  "ended with an error (success)", and a host's Claude was called codex.
  """
  use ExUnit.Case, async: false

  alias Barkpark.StudioChat.Runtime.Event
  alias BarkparkWeb.Studio.ClaudeFailureLine

  @not_found "../../fixtures/claude_chat/model_not_found_stream.ndjson"
             |> Path.expand(__DIR__)
             |> File.read!()
             |> String.split("\n", trim: true)
             |> Enum.map(&Jason.decode!/1)
             |> Enum.find(&(&1["type"] == "result"))

  setup do
    prev = Application.get_env(:barkpark, :studio_chat, [])
    on_exit(fn -> Application.put_env(:barkpark, :studio_chat, prev) end)
    Application.put_env(:barkpark, :studio_chat, Keyword.put(prev, :default_model, "opus"))
  end

  test "a model that cannot be used is named, with what to do" do
    line = ClaudeFailureLine.result(@not_found, "claude-opus-9-9")

    assert line =~ "Claude Code could not use claude-opus-9-9, the model this chat is set to."
    assert line =~ "The name may be wrong, or the sign-in Claude Code runs on may not have access"
    assert line =~ "Choose another model in the menu below the message box, then send again."
    refute line =~ "BARKPARK_CHAT_DEFAULT_MODEL"
  end

  test "when it is the server's default, it says who can change that, and where" do
    assert ClaudeFailureLine.result(@not_found, "opus") =~
             "It is this server's default. An administrator can change that with " <>
               "BARKPARK_CHAT_DEFAULT_MODEL."
  end

  test "a chat with no choice on it is not given a name" do
    assert ClaudeFailureLine.result(@not_found, "default") =~
             "Claude Code could not use the model this chat is set to."
  end

  test "another failure is not called a success, and other endings keep their name" do
    assert ClaudeFailureLine.result(%{"subtype" => "success", "is_error" => true}, "opus") ==
             "The turn ended with an error."

    assert ClaudeFailureLine.result(%{"subtype" => "error_max_turns"}, "opus") ==
             "The turn ended with an error (error_max_turns)."
  end

  test "a registered host's Claude: the same line, else its own reason" do
    assert event("claude", @not_found) == ClaudeFailureLine.result(@not_found, "sonnet")

    login = %{"type" => "result", "result" => "Not logged in · Please run /login"}

    assert event("claude", login) ==
             "The turn ended with an error — Not logged in · Please run /login."

    assert event("claude", %{"message" => "claude: exit status 1"}) ==
             "The turn ended with an error — claude: exit status 1."
  end

  test "codex keeps its own line" do
    assert event("codex", %{"message" => "boom"}) == "The codex turn ended with an error — boom."
  end

  defp event(provider, error),
    do: ClaudeFailureLine.event(%Event{provider: provider, kind: :error, error: error}, "sonnet")
end
