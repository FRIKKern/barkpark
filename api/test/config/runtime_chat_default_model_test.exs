defmodule Barkpark.Config.RuntimeChatDefaultModelTest do
  # NOT async: mutates the process-global env var config/runtime.exs reads at
  # eval time (same pattern as RuntimeShapeTest), and the app's :studio_chat.
  use ExUnit.Case, async: false

  alias Barkpark.StudioChat.ModelChoice

  # BARKPARK_CHAT_DEFAULT_MODEL, from the variable to the model a chat runs on:
  # config.exs and runtime.exs as the server reads them, then ModelChoice.

  @config_exs Path.join(File.cwd!(), "config/config.exs")
  @runtime_exs Path.join(File.cwd!(), "config/runtime.exs")
  @name "BARKPARK_CHAT_DEFAULT_MODEL"

  # The shipped default (config.exs).
  @shipped "opus"

  @none "This server has no default model."
  @unknown "The default model set up on this server is not a name it knows."

  setup do
    prev_env = System.get_env(@name)
    prev_config = Application.get_env(:barkpark, :studio_chat)

    on_exit(fn ->
      if prev_env, do: System.put_env(@name, prev_env), else: System.delete_env(@name)

      if prev_config,
        do: Application.put_env(:barkpark, :studio_chat, prev_config),
        else: Application.delete_env(:barkpark, :studio_chat)
    end)
  end

  defp resolved(value) do
    if value, do: System.put_env(@name, value), else: System.delete_env(@name)

    studio_chat =
      @config_exs
      |> Config.Reader.read!(env: :test)
      |> Config.Reader.merge(Config.Reader.read!(@runtime_exs, env: :test))
      |> get_in([:barkpark, :studio_chat])

    assert studio_chat[:endpoint] == BarkparkWeb.Endpoint
    Application.put_env(:barkpark, :studio_chat, studio_chat)
    ModelChoice.resolve("claude", nil)
  end

  test "unset or empty keeps the shipped default" do
    assert resolved(nil) == {:ok, @shipped}
    assert resolved("") == {:ok, @shipped}
  end

  test "a model from the menu is the default, case and whitespace ignored" do
    assert resolved("haiku") == {:ok, "haiku"}
    assert resolved(" Sonnet ") == {:ok, "sonnet"}
    assert resolved("FABLE") == {:ok, "fable"}
  end

  test "a full model name is the default, case and whitespace ignored" do
    assert resolved("claude-opus-4-8") == {:ok, "claude-opus-4-8"}
    assert resolved(" Claude-Sonnet-5-5 ") == {:ok, "claude-sonnet-5-5"}

    # Stored on the conversation, it goes on being its model.
    assert ModelChoice.resolve("claude", "claude-opus-4-8") == {:ok, "claude-opus-4-8"}
    assert ModelChoice.resolve("claude", "claude-opus-4-8; rm") == {:ok, "claude-sonnet-5-5"}
  end

  test "none means no default" do
    for value <- ["none", "None"] do
      assert resolved(value) == {:error, :no_chat_model}
      assert ModelChoice.missing_default() == @none
    end
  end

  test "a name this server does not know is no default, and is said to be unknown" do
    assert resolved("sonet") == {:error, :no_chat_model}
    assert ModelChoice.missing_default() == @unknown
  end

  test "the names a person may use are said, a full one included" do
    assert ModelChoice.offered_phrase("claude") ==
             "haiku, sonnet, opus or fable, or a full name such as claude-opus-4-8"
  end

  test "a full name is shown whole, and is the model that answers under it" do
    assert ModelChoice.label("claude-opus-4-8") == "claude-opus-4-8"
    assert ModelChoice.label("opus") == "Opus"

    refute ModelChoice.differs?("claude-opus-4-8", "claude-opus-4-8")
    refute ModelChoice.differs?("claude-opus-4-8[1m]", "claude-opus-4-8")
    refute ModelChoice.differs?("claude-opus-4-5@20251101", "claude-opus-4-5-20251101")
    refute ModelChoice.differs?("claude-haiku-4-5", "claude-haiku-4-5-20251001")
    assert ModelChoice.differs?("claude-opus-4-8", "claude-opus-5-5")
    assert ModelChoice.differs?("claude-opus-5", "claude-opus-5-5")
  end
end
