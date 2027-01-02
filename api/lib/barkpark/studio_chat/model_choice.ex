defmodule Barkpark.StudioChat.ModelChoice do
  @moduledoc """
  Which model a chat runs on, and which one answered (task-d0fa3f8e9d43fce5).

  A turn always names its model. The model is the one stored on the
  conversation (`model_choice`), else the server's default, which is then
  stored on the conversation. Without either the turn is refused
  (`:no_chat_model`) and nothing starts: the provider's program would
  otherwise use its own setting, or the model an older conversation last ran on.

  The default is one setting, `config :barkpark, :studio_chat, default_model:`,
  shipped in config.exs and set per host with `BARKPARK_CHAT_DEFAULT_MODEL`
  (runtime.exs). It counts only when it is a name the provider takes (`known?/2`:
  one from the menu, or a full name such as `claude-opus-4-8`), so a misspelt
  value is no default rather than a surprise, and `missing_default/0` says so.
  A provider that offers no choice of model (Codex today) has nothing to pick or
  default, and is not refused.

  `observe/3` records the model that answered in the conversation's `model`
  column, beside `model_choice`. When the two are different models it stores one
  system line in the transcript, so every client shows it.
  """

  import Ecto.Query, only: [from: 2]

  alias Barkpark.Repo
  alias Barkpark.StudioChat
  alias Barkpark.StudioChat.Message
  alias Barkpark.StudioChat.Recorder
  alias Barkpark.StudioChat.Runtime
  alias Barkpark.StudioChat.Session

  @unchosen [nil, "", "default"]

  @type resolved :: {:ok, String.t() | nil} | {:error, :no_chat_model}

  @doc "The models `provider` lets a person choose between."
  @spec offered(String.t()) :: [String.t()]
  def offered(provider), do: Map.get(Runtime.capabilities(provider), :models) || []

  @doc "True for a model `provider` takes: one it offers, or a full name it can pass on."
  @spec known?(String.t(), term()) :: boolean()
  def known?(provider, model) do
    is_binary(model) and
      (model in offered(provider) or Runtime.normalize_model(provider, model) == model)
  end

  @doc """
  The menu's models: the offered ones, then the server's default and `choice`
  when those are full names.
  """
  @spec menu(String.t(), String.t() | nil) :: [String.t()]
  def menu(provider, choice) do
    offered = offered(provider)

    full =
      for model <- [configured(provider), choice],
          model not in @unchosen,
          known?(provider, model),
          do: model

    if offered == [], do: [], else: Enum.uniq(offered ++ full)
  end

  @doc "The server's default model for `provider`, or nil when none is set up."
  @spec configured(String.t()) :: String.t() | nil
  def configured(provider) do
    model = setting()
    if offered(provider) != [] and known?(provider, model), do: model
  end

  @doc """
  Why there is no default to run on, for a refusal: none is set up, or the
  setting holds a name that is not known. The value itself is not shown.
  """
  @spec missing_default() :: String.t()
  def missing_default do
    if setting() in ["", "none"],
      do: "This server has no default model.",
      else: "The default model set up on this server is not a name it knows."
  end

  # The menu writes "Sonnet", so case and surrounding whitespace do not count.
  defp setting do
    :barkpark
    |> Application.get_env(:studio_chat, [])
    |> Keyword.get(:default_model)
    |> to_string()
    |> String.trim()
    |> String.downcase()
  end

  @doc """
  The model a turn runs on: `choice` when the provider takes it, else the
  server's default. `{:ok, nil}` only for a provider that offers no choice.
  """
  @spec resolve(String.t(), String.t() | nil) :: resolved()
  def resolve(provider, choice) do
    cond do
      offered(provider) == [] -> {:ok, nil}
      choice not in @unchosen and known?(provider, choice) -> {:ok, choice}
      model = configured(provider) -> {:ok, model}
      true -> {:error, :no_chat_model}
    end
  end

  @doc """
  The Recorder's own check, for a caller that named no model. A model the
  caller did name is passed on as it is.
  """
  @spec for_spawn(String.t(), String.t() | nil) :: resolved()
  def for_spawn(_provider, model) when is_binary(model) and model != "", do: {:ok, model}
  def for_spawn(provider, _model), do: resolve(provider, nil)

  @doc """
  `resolve/2` for a stored conversation, storing the default on it when it had
  no usable choice. The third element is the line to show when that moves the
  conversation to another model than the one that answered it before, else nil.
  """
  @spec settle(Session.t()) :: {:ok, String.t() | nil, String.t() | nil} | {:error, atom()}
  def settle(%Session{provider: provider, model_choice: choice} = session) do
    case resolve(provider, choice) do
      {:ok, model} when model in [nil, choice] -> {:ok, model, nil}
      {:ok, model} -> store_default(session, model)
      {:error, reason} -> {:error, reason}
    end
  end

  # Written only over the choice this caller read, so a model somebody picks at
  # the same moment is kept and used.
  defp store_default(%Session{id: id, model_choice: choice} = session, model) do
    unchanged =
      if is_nil(choice),
        do: from(s in Session, where: s.id == ^id and is_nil(s.model_choice)),
        else: from(s in Session, where: s.id == ^id and s.model_choice == ^choice)

    case Repo.update_all(unchanged, set: [model_choice: model]) do
      {1, _} ->
        line = moved_line(session, model)
        announce(id, %{choice: model, answered: nil, line: line}, %{"chosen" => model})
        {:ok, model, line}

      _ ->
        resolve_stored(session)
    end
  end

  defp resolve_stored(%Session{id: id, provider: provider}) do
    with {:ok, model} <- resolve(provider, chosen(id)), do: {:ok, model, nil}
  end

  # The stored name is not repeated: rows written before task-d0fa3f8e9d43fce5
  # can hold a helper model's name there.
  defp moved_line(%Session{model: before} = session, model)
       when is_binary(before) and before != "" do
    if differs?(model, before) do
      why(session) <> " It now uses #{label(model)}, this server's default."
    end
  end

  defp moved_line(_session, _model), do: nil

  defp why(%Session{model_choice: choice}) when choice in @unchosen,
    do: "No model was chosen for this chat."

  defp why(%Session{model_choice: choice}),
    do: "This chat's model, #{label(choice)}, is no longer offered."

  @doc "The model stored on the conversation, or nil."
  @spec chosen(String.t()) :: String.t() | nil
  def chosen(session_id) do
    case StudioChat.get_session(session_id, :global) do
      %Session{model_choice: choice} when choice not in @unchosen -> choice
      _ -> nil
    end
  end

  @doc """
  Record that `answered` answered a turn. `asked` is the choice the turn started
  with (nil: not known): a choice changed while the turn ran applies to the next
  one, so it is not compared with this answer.
  """
  @spec observe(String.t(), String.t() | nil, String.t() | nil) :: :ok
  def observe(session_id, answered, asked) when is_binary(answered) and answered != "" do
    case StudioChat.get_session(session_id, :global) do
      %Session{model_choice: choice} = session ->
        pair = %{"chosen" => choice, "answered" => answered}

        tell? = asked in [nil, choice] and differs?(choice, answered) and not told?(session, pair)

        Repo.update_all(from(s in Session, where: s.id == ^session_id), set: [model: answered])
        line = if tell?, do: differs_line(choice, answered)
        announce(session_id, %{choice: choice, answered: answered, line: line}, pair)

      nil ->
        :ok
    end
  end

  def observe(_session_id, _answered, _asked), do: :ok

  @doc """
  True when `answered` (a provider's full model name, `claude-opus-4-8`) is not
  the chosen model (`opus`). False when nothing was chosen. A full name is
  compared whole, but for a snapshot date or `[1m]`, which either side may add.
  """
  @spec differs?(String.t() | nil, String.t()) :: boolean()
  def differs?(choice, _answered) when choice in @unchosen, do: false

  def differs?("claude-" <> _ = choice, answered), do: version(choice) != version(answered)

  def differs?(choice, answered),
    do: not String.contains?(String.downcase(answered), String.downcase(choice))

  defp version(name) do
    name
    |> String.downcase()
    |> String.replace(~r/\[.*\]\z/, "")
    |> String.replace(~r/([@-]\d{8}|-latest)\z/, "")
  end

  @doc "The name a person reads for a model: `sonnet` is Sonnet, a full name stays whole."
  @spec label(String.t()) :: String.t()
  def label("claude-" <> _ = model), do: model
  def label(model), do: StudioChat.model_family(model)

  @full_example "claude-opus-4-8"

  @doc """
  The models a person may choose, as one phrase: "haiku, sonnet, opus or fable,
  or a full name such as claude-opus-4-8".
  """
  @spec offered_phrase(String.t()) :: String.t()
  def offered_phrase(provider) do
    short =
      case Enum.split(offered(provider), -1) do
        {[], last} -> Enum.join(last)
        {first, [last]} -> Enum.join(first, ", ") <> " or " <> last
      end

    if known?(provider, @full_example),
      do: short <> ", or a full name such as " <> @full_example,
      else: short
  end

  @doc "A model a request names for `provider`, or why it is refused."
  @spec accept(String.t(), term()) :: {:ok, String.t()} | {:error, String.t()}
  def accept(provider, value) do
    cond do
      not is_binary(value) -> {:error, "model must be a string"}
      known?(provider, value) -> {:ok, value}
      true -> {:error, unknown_text(provider)}
    end
  end

  defp unknown_text(provider) do
    if offered(provider) == [],
      do: "#{provider} offers no choice of model",
      else: "unknown model. Use #{offered_phrase(provider)}"
  end

  defp differs_line(choice, answered),
    do: "This chat is set to #{label(choice)}, but the answer comes from #{answered}."

  # Said once while the same model goes on answering, not under every turn.
  defp told?(%Session{model: answered} = session, %{"answered" => answered} = pair) do
    last =
      Repo.one(
        from(m in Message,
          where: m.session_id == ^session.id and m.role == "system",
          where: not is_nil(fragment("?->'model_notice'", m.metadata)),
          order_by: [desc: m.seq],
          limit: 1,
          select: m.metadata
        )
      )

    is_map(last) and last["model_notice"] == pair
  end

  defp told?(_session, _pair), do: false

  # Open tabs learn of it here; every other client reads the stored line. The
  # calling process is left out: a tab that settled its own chat has the line.
  defp announce(session_id, notice, pair) do
    if notice.line do
      StudioChat.append_message(session_id, %{
        role: "system",
        source_markdown: notice.line,
        metadata: %{"model_notice" => pair}
      })
    end

    message = {:chat_model_notice, session_id, notice}
    Phoenix.PubSub.broadcast_from(Barkpark.PubSub, self(), Recorder.topic(session_id), message)
    :ok
  end
end
