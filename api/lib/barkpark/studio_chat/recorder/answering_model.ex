defmodule Barkpark.StudioChat.Recorder.AnsweringModel do
  @moduledoc """
  The Recorder's view of which model answers a turn (task-d0fa3f8e9d43fce5).

  On this server Claude names the model on each `assistant` frame. Its `result`
  frame lists every model the turn used, helpers included, so that list alone
  names the answering model only when it holds one. On a registered host the
  event carries it as `model` (`Event.observed_model`); a host that sends none
  is recorded as unknown, never guessed.

  Two keys on the Recorder's state: `:asked_model`, the model the turn was sent
  with, and `:answering_model`, the name read off the turn so far. On a
  registered host a message can wait (`ChatHosts.WaitingMessage`), and the
  choice can change before its turn starts, so there the lease says which model
  it was sent with.
  """

  alias Barkpark.ChatHosts.{EventText, WaitingMessage}
  alias Barkpark.StudioChat.ModelChoice
  alias Barkpark.StudioChat.Runtime.Event

  @doc "A turn starts: remember the model it runs on. `lease_id` is a registered host's."
  @spec turn_started(map(), Ecto.UUID.t() | nil) :: map()
  def turn_started(state, lease_id \\ nil) do
    asked = WaitingMessage.model(lease_id) || ModelChoice.chosen(state.session_id)
    Map.merge(state, %{asked_model: asked, answering_model: nil})
  end

  @doc "Read the model off an `assistant` frame; a sub-agent's frame is not the answer."
  @spec note_frame(map(), map()) :: map()
  def note_frame(state, %{"parent_tool_use_id" => parent}) when is_binary(parent), do: state

  # "<synthetic>" marks a line the CLI wrote itself, such as an API error.
  def note_frame(state, %{"message" => %{"model" => model}})
      when is_binary(model) and model not in ["", "<synthetic>"],
      do: Map.put(state, :answering_model, EventText.replace_nul(model))

  def note_frame(state, _frame), do: state

  @doc "The turn's `{answering model, context window}` at its `result` frame; nil when unknown."
  @spec from_result(map(), map()) :: {String.t() | nil, term()}
  def from_result(state, result) do
    usage = if is_map(result["modelUsage"]), do: result["modelUsage"], else: %{}
    model = named(state[:answering_model], Map.keys(usage))
    {model, window(usage, model)}
  end

  # The list's own spelling wins: it adds the window size (`claude-opus-4-8[1m]`).
  defp named(nil, [only]), do: only
  defp named(nil, _names), do: nil

  defp named(model, names),
    do: Enum.find(names, model, &(&1 == model or String.starts_with?(&1, model <> "[")))

  defp window(usage, model) do
    case {usage[model], Map.values(usage)} do
      {%{"contextWindow" => window}, _} -> window
      {_, [%{"contextWindow" => window}]} -> window
      _ -> nil
    end
  end

  @doc """
  The model that answers, as a host's program names it. A host that sends no
  `model` (every one before task-d0fa3f8e9d43fce5) leaves it unknown.
  """
  @spec reported(term()) :: String.t() | nil
  def reported(model) when is_binary(model) do
    case model |> String.trim() |> String.slice(0, 200) do
      "" -> nil
      name -> name
    end
  end

  def reported(_model), do: nil

  @doc "Read a runtime event: a registered host's, or Codex on this server."
  @spec note_event(map(), Event.t(), Ecto.UUID.t() | nil) :: map()
  def note_event(state, %Event{} = event, lease_id) do
    state = if starts_turn?(state, event), do: turn_started(state, lease_id), else: state
    ModelChoice.observe(state.session_id, event.observed_model, state[:asked_model])
    state
  end

  defp starts_turn?(_state, %Event{kind: :session_started}), do: true

  defp starts_turn?(state, %Event{kind: :turn_started}),
    do: not Map.get(state, :runtime_turn_open?, false)

  defp starts_turn?(_state, _event), do: false
end
