defmodule BarkparkWeb.Studio.ChatModel do
  @moduledoc """
  The Studio chat tab's model menu and the acts behind it
  (task-d0fa3f8e9d43fce5). `Barkpark.StudioChat.ModelChoice` holds the rule;
  this module reads it for one tab.

  The menu shows the choice, or the server's default by name, or "Choose a
  model" when there is neither. The dim name beside it is a fact: the model
  that answered.
  """

  use Phoenix.Component

  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.StudioChat
  alias Barkpark.StudioChat.ModelChoice
  alias Barkpark.StudioChat.Runtime
  alias BarkparkWeb.Studio.ChatHostGate
  alias BarkparkWeb.Studio.ChatSteer

  attr :provider, :string, required: true
  attr :choice, :string, required: true
  attr :answered, :string, default: nil
  attr :unreported, :boolean, default: false

  def picker(assigns) do
    ~H"""
    <form phx-change="set-model" style="display: inline-flex; align-items: center; gap: 6px;">
      <span class="bp-select bp-select-strong">
        <select name="model" aria-label={gettext("Model")}>
          <option value="default" selected={@choice == "default"}>
            <%= default_label(@provider) %>
          </option>
          <option :for={m <- ModelChoice.menu(@provider, @choice)} value={m} selected={m == @choice}>
            <%= ModelChoice.label(m) %>
          </option>
        </select>
      </span>
      <span
        :if={@answered}
        class="text-xs text-dim"
        style="font-family: var(--font-mono);"
        title={gettext("The answering model, as reported by the CLI")}
      >
        <%= @answered %>
      </span>
      <span :if={@unreported} class="text-xs text-dim">
        <%= gettext("The host does not report which model answers") %>
      </span>
    </form>
    """
  end

  defp default_label(provider) do
    case {ModelChoice.offered(provider), ModelChoice.configured(provider)} do
      {[], _} -> gettext("Model")
      {_, nil} -> gettext("Choose a model")
      {_, model} -> gettext("Default: %{model}", model: ModelChoice.label(model))
    end
  end

  @doc "True when a registered host has answered without naming its model."
  @spec unreported?(String.t(), map() | nil, [map()]) :: boolean()
  def unreported?("registered_host", init, messages) when is_nil(init) or is_nil(init.model),
    do: Enum.any?(messages, &(&1.role == :assistant))

  def unreported?(_target, _init, _messages), do: false

  @doc """
  Change the tab's model: steer a live session, save it on the conversation.
  `choice` nil is the server's default. `{:ok, assigns, line}` or `{:error, line}`.
  """
  @spec change(map(), String.t() | nil) :: {:ok, keyword(), String.t()} | {:error, String.t()}
  def change(assigns, nil) do
    case {ModelChoice.offered(assigns.provider), ModelChoice.configured(assigns.provider)} do
      {[], _} ->
        switch(assigns, nil, "Model → #{provider_name(assigns.provider)}'s own default.")

      {_, nil} ->
        {:error, ModelChoice.missing_default() <> " Choose one in the model menu."}

      {_, model} ->
        line = "Model → #{ModelChoice.label(model)}, this server's default."

        with {:ok, changed, line} <- switch(assigns, model, line) do
          shown = if assigns[:store_session_id], do: model, else: "default"
          {:ok, Keyword.merge(changed, model_choice: shown, picked_model: nil), line}
        end
    end
  end

  def change(assigns, choice),
    do: switch(assigns, choice, "Model → #{ModelChoice.label(choice)}.")

  defp switch(assigns, model, line) do
    with {:ok, _} <- ChatSteer.steer(assigns, %{model: model || "default"}) do
      if sid = assigns[:store_session_id], do: StudioChat.set_model_choice(sid, model)
      {:ok, [model_choice: model || "default", picked_model: model], line}
    end
  end

  defp provider_name(provider), do: provider |> to_string() |> String.capitalize()

  @doc "What a new chat's menu starts on: the model picked in this tab, else the default."
  @spec start(map()) :: String.t()
  def start(assigns), do: Runtime.normalize_model("claude", assigns[:picked_model]) || "default"

  @doc """
  `ChatHostGate.create_session/3` with the tab's model stored on the new row.
  With no model to run on, no row is made.
  """
  @spec create_session(map(), Ecto.UUID.t(), {:workspace, binary()} | :global) ::
          {:ok, StudioChat.Session.t()} | {:error, term()}
  def create_session(assigns, id, scope) do
    with {:ok, model} <- ModelChoice.resolve(assigns.provider, assigns[:model_choice]),
         {:ok, session} <- ChatHostGate.create_session(assigns, id, scope) do
      if model, do: StudioChat.set_model_choice(id, model), else: {:ok, session}
    end
  end

  @doc "The model a spawn runs on, stored on the row (`ModelChoice.settle/1`)."
  @spec settle(map(), StudioChat.Session.t() | nil) ::
          {:ok, String.t() | nil, String.t() | nil} | {:error, atom()}
  def settle(_assigns, %StudioChat.Session{} = session), do: ModelChoice.settle(session)

  def settle(assigns, nil) do
    with {:ok, model} <- ModelChoice.resolve(assigns.provider, assigns[:model_choice]),
         do: {:ok, model, nil}
  end

  @doc """
  The tab's `runtime` as its next turn goes out. A registered host starts its
  program for every turn, so a choice changed since the last one is read from the
  row. Any other runtime is as it was.
  """
  @spec for_turn(term(), map()) :: term()
  def for_turn(%Runtime.RemoteRef{} = runtime, %{store_session_id: sid, provider: provider}) do
    case ModelChoice.resolve(provider, ModelChoice.chosen(sid)) do
      {:ok, model} when is_binary(model) -> %{runtime | model: model}
      _ -> runtime
    end
  end

  def for_turn(runtime, _assigns), do: runtime

  @doc "The assigns after a `{:chat_model_notice, _, notice}` broadcast."
  @spec noticed(map(), map()) :: keyword()
  def noticed(assigns, %{choice: choice, answered: answered}) do
    init = assigns[:init] || %{model: nil, session_id: nil, permission_mode: nil}
    [model_choice: choice || "default", init: %{init | model: answered || init.model}]
  end

  @doc "What `/model` takes."
  @spec usage_text() :: String.t()
  def usage_text, do: "Usage: /model default, " <> ModelChoice.offered_phrase("claude")

  @doc "The system line for a message that had no model to run on."
  @spec missing_text() :: String.t()
  def missing_text do
    "Choose a model in the menu below the message box, then send again. Your words were kept. " <>
      ModelChoice.missing_default() <>
      " An administrator can set one with BARKPARK_CHAT_DEFAULT_MODEL (#{ModelChoice.offered_phrase("claude")})."
  end

  @doc "The tab's status after a refused send: a missing model is not a lost session."
  @spec refused_status(term(), map()) :: atom()
  def refused_status(:no_chat_model, %{store_session_id: nil}), do: :new
  def refused_status(:no_chat_model, _assigns), do: :resumable
  def refused_status(_reason, _assigns), do: :offline
end
