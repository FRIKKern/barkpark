defmodule BarkparkWeb.ChatUserTurn do
  @moduledoc """
  The user's turn on `POST /v1/chat/sessions/:id/messages`: the body's
  `attachments` list, the content the runtime receives, and the user row the
  transcript keeps.

  The body is `{content, attachments?}`. `attachments` is a list of 0 to 4
  entries naming distinct attachments already stored for THIS session through
  `POST /v1/chat/sessions/:id/attachments`. An entry is the sha256 content
  address as a string, or `{"id": sha256, "name": name}`
  (`/papers/chat-host-file-attachments-plan`). An image may have a name; a
  text file or PDF must have one. A name is refused, never cleaned, unless
  `AttachmentName.valid?/1` holds.

  Two steps, in this order in the controller:

    * `validate_ids/1` checks the SHAPE before the session is looked up, like
      every other body check: the ids, the keys and the names. Nothing is read.
    * `resolve/3` runs only after the tenant oracle (`fetch_scoped/2`) has
      returned the session. Each id is read through
      `Attachments.fetch(session.id, id)`, which looks only under that
      session's own store directory. An id stored for another session, in this
      workspace or another, is therefore the same miss as an id stored nowhere,
      and every miss answers one fixed message that never echoes the id. A
      file it does hold needs a name and a `registered_host` session: a managed
      claude or codex session would get a document block it may not read.

  With no attachments the content stays the caller's string, exactly what the
  runtime received before attachments existed. With attachments it becomes the
  block list the Studio composer sends (`Attachments.user_content/2`), plus a
  document block titled with the name for each file, and the user row carries
  the same `Attachments.pointer_json/1` pointers a Studio-sent row does (with
  `name` when one was given), so `GET /v1/chat/sessions/:id` and the event
  stream's history rows project them as references.
  """

  require Logger

  import Ecto.Query, only: [where: 3, order_by: 3, limit: 2]

  alias Barkpark.ChatHosts
  alias Barkpark.Repo
  alias Barkpark.StudioChat
  alias Barkpark.StudioChat.{AttachmentName, Attachments, Message}

  # The Studio composer's cap (its allow_upload max_entries).
  @max_attachments 4

  @not_held "attachments names an id this session does not hold"
  @file_needs_name "attachments names a text or PDF file without a name"
  @file_needs_host "attachments names a text or PDF file, which only a registered_host session takes"
  @bad_name "attachments name must be 1 to #{AttachmentName.max_bytes()} bytes of UTF-8 with no control or format character, no / or \\, and not . or .."

  @media_types Attachments.media_types()
  @file_types Attachments.file_types()

  @typedoc "One `attachments` entry after the shape check."
  @type entry :: %{id: String.t(), name: String.t() | nil}

  @typedoc "What a send's answer says about the user row it stored."
  @type stored_row :: %{id: pos_integer(), seq: pos_integer()}

  @doc "The most attachments one message may name."
  @spec max_attachments() :: pos_integer()
  def max_attachments, do: @max_attachments

  @doc """
  Refuses a chat body whose top-level text holds U+0000. Postgres refuses it
  in any text column or parameter (22021), so such text fails the same way
  every time: the chat routes answer it as a 400 before anything is
  dispatched or stored (task-c663ef1789269e86). Run it after the unknown-key
  check, so the key it names is one the route takes. An attachment name is
  refused by `AttachmentName.valid?/1`, which already rejects control
  characters.
  """
  @spec reject_nul(map()) :: :ok | {:error, String.t()}
  def reject_nul(params) when is_map(params) do
    case Enum.find(params, fn {_key, value} -> is_binary(value) and nul?(value) end) do
      nil -> :ok
      {key, _value} -> {:error, "#{key} must not contain a NUL character"}
    end
  end

  defp nul?(text), do: String.contains?(text, <<0>>)

  @doc """
  The shape check on the body's `attachments` value. Absent (`nil`) is no
  attachments. Anything else must be a list of at most four entries, each a
  well-formed id or an `{"id", "name"}` object with a valid name, and no id
  may repeat.
  """
  @spec validate_ids(term()) :: {:ok, [entry()]} | {:error, String.t()}
  def validate_ids(nil), do: {:ok, []}

  def validate_ids(entries) when is_list(entries) do
    if length(entries) > @max_attachments do
      {:error, "attachments exceeds #{@max_attachments} entries"}
    else
      with {:ok, parsed} <- parse_entries(entries) do
        ids = Enum.map(parsed, & &1.id)

        if length(Enum.uniq(ids)) == length(ids),
          do: {:ok, parsed},
          else: {:error, "attachments must not repeat an id"}
      end
    end
  end

  def validate_ids(_), do: {:error, "attachments must be a list of attachment ids"}

  defp parse_entries(entries) do
    Enum.reduce_while(entries, {:ok, []}, fn entry, {:ok, acc} ->
      case parse_entry(entry) do
        {:ok, parsed} -> {:cont, {:ok, [parsed | acc]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      error -> error
    end
  end

  defp parse_entry(entry) when is_binary(entry), do: parse_entry(%{"id" => entry})

  defp parse_entry(%{"id" => id} = entry) do
    cond do
      Map.keys(entry) -- ["id", "name"] != [] ->
        {:error, "attachments entries may only carry id and name"}

      not Attachments.valid_id?(id) ->
        {:error, "attachments entries must be 64-character lowercase sha256 hex ids"}

      Map.has_key?(entry, "name") and not AttachmentName.valid?(entry["name"]) ->
        {:error, @bad_name}

      true ->
        {:ok, %{id: id, name: entry["name"]}}
    end
  end

  defp parse_entry(_),
    do: {:error, "attachments entries must be sha256 hex ids or {\"id\", \"name\"} objects"}

  @doc """
  The turn for `session`: `%{content, metadata}`, where `content` goes to
  `Runtime.send_turn/3` and `metadata` onto the persisted user row. Call it
  only with a session the tenant oracle returned, and with the entries
  `validate_ids/1` returned.
  """
  @spec resolve(StudioChat.Session.t(), String.t(), [entry()]) ::
          {:ok, %{content: String.t() | [map()], metadata: map()}} | {:error, String.t()}
  def resolve(_session, text, []), do: {:ok, %{content: text, metadata: %{"origin" => "api"}}}

  def resolve(%StudioChat.Session{} = session, text, entries) do
    with {:ok, attachments} <- fetch_all(session, entries) do
      {:ok,
       %{
         content: Attachments.user_content(text, attachments),
         metadata: %{
           "origin" => "api",
           "attachments" => Enum.map(attachments, &Attachments.pointer_json/1)
         }
       }}
    end
  end

  # Every id must read back, under this session's own store, as an image or as
  # a file. `fetch/2` re-sniffs the bytes, so anything else is the same miss as
  # an absent id. Only an id the session holds can say it is a file, so the two
  # file refusals reveal nothing about another session.
  defp fetch_all(session, entries) do
    Enum.reduce_while(entries, {:ok, []}, fn entry, {:ok, acc} ->
      case Attachments.fetch(session.id, entry.id) do
        {:ok, %{media_type: type} = attachment} when type in @media_types ->
          {:cont, {:ok, [Map.put(attachment, :name, entry.name) | acc]}}

        {:ok, %{media_type: type}} when type in @file_types and is_nil(entry.name) ->
          {:halt, {:error, @file_needs_name}}

        {:ok, %{media_type: type}}
        when type in @file_types and session.execution_target != "registered_host" ->
          {:halt, {:error, @file_needs_host}}

        {:ok, %{media_type: type} = attachment} when type in @file_types ->
          {:cont, {:ok, [Map.put(attachment, :name, entry.name) | acc]}}

        _ ->
          {:halt, {:error, @not_held}}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      error -> error
    end
  end

  @doc """
  Whether a send may use its Idempotency-Key. Call it before the turn is
  dispatched.

  The key store forgets a key after 24 hours, but the row stored under it
  keeps it, and so does a registered host's lease: a turn sent under it again
  is taken as the first one. So the same key with other words or attachments
  is `{:error, :idempotency_key_reused}`, the refusal `Plugs.Idempotency`
  gives within the 24 hours. The same send is `:ok`, a resend. When the row
  cannot be read, nothing has been sent and the client may retry:
  `{:error, :turn_not_stored}`.

  An unkeyed send, and the first in a session with no messages, reads nothing.
  """
  @spec check_key(StudioChat.Session.t(), String.t(), map(), String.t()) ::
          :ok | {:error, :idempotency_key_reused | :turn_not_stored}
  def check_key(%StudioChat.Session{} = session, text, metadata, command_key) do
    if (session.message_count || 0) > 0 and command_key == Barkpark.Idempotency.held_key() do
      case stored_row(session.id, user_row(text, metadata, command_key)) do
        {:ok, nil} -> {:error, :idempotency_key_reused}
        :unknown -> {:error, :turn_not_stored}
        _ -> :ok
      end
    else
      :ok
    end
  end

  @doc """
  Store the user's row for a turn that was just dispatched, and say what the
  send's answer is (task-583b6031c13b28ac).

  The row is the caller's turn as a `role:"user"` row, so the session's
  replayable history carries the human side (the Studio composer persists its
  own rows). Its metadata is `resolve/3`'s (`origin: "api"` plus any
  attachment pointers) and the turn's `command_key`, the key a registered
  host's lease is made under (task-f2b66baab8a251f2).

  `{:ok, %{id, seq}}` (202) when the row is stored, naming that row and no
  other: it is the insert's own result, or the row found under this turn's
  `command_key` when it holds the same words and attachments
  (task-24937c842104d1a4). A failed store is tried once more, so
  a passing fault does not lose the row for good. When it still fails, the
  answer follows the turn: a registered-host lease the server ends
  (`ChatHosts.withdraw_turn/2`, under the `command_key` the turn was leased
  with) is never run, so it is `{:error, :turn_not_stored}`, the retryable
  `runtime_unavailable`, and the client may send again. A turn the server
  cannot take back runs: a managed turn is already in the provider process,
  a host may already have started the lease, and a lease the server could not
  end is still handed to the host. That answer is `{:ok, nil}`, a 202 that
  names no row, because a 5xx would invite a second send of a turn that went.

  A store never raises: a refused insert and a database fault are logged and
  count as failed. `append` is `StudioChat.append_message/2`; a test passes
  its own to play a fault.
  """
  @spec persist_sent(StudioChat.Session.t(), String.t(), map(), String.t(), function()) ::
          {:ok, stored_row() | nil} | {:error, :turn_not_stored}
  def persist_sent(
        %StudioChat.Session{} = session,
        text,
        metadata,
        command_key,
        append \\ &StudioChat.append_message/2
      ) do
    row = user_row(text, metadata, command_key)

    # An insert can commit and still raise (the reply to COMMIT is lost), so
    # a failed store looks for the turn's row before it stores again and
    # before it withdraws the lease. Found, or not knowable: the turn stays
    # sent, never stored twice, never answered "not sent" (task-f2b66baab8a251f2).
    with {:error, _reason} <- persist(session.id, row, append),
         nil <- stored_row(session.id, row),
         {:error, _reason} <- persist(session.id, row, append),
         nil <- stored_row(session.id, row),
         "registered_host" <- session.execution_target,
         :ok <- ChatHosts.withdraw_turn(session.id, command_key) do
      {:error, :turn_not_stored}
    else
      {:ok, %{id: _, seq: _}} = stored -> stored
      _ -> {:ok, nil}
    end
  end

  @doc """
  `persist_sent/4` for a send that may be a resend: when `command_key` is the
  request's Idempotency hash (`Barkpark.Idempotency.held_key/0`), a turn
  already stored under it is not stored again (task-3c949e2977c56597) and is
  the row the answer names. Any other send stores as `persist_sent/4` does,
  with no extra read.
  """
  @spec persist_sent_once(StudioChat.Session.t(), String.t(), map(), String.t()) ::
          {:ok, stored_row() | nil} | {:error, :turn_not_stored}
  def persist_sent_once(%StudioChat.Session{} = session, text, metadata, command_key) do
    with true <- command_key == Barkpark.Idempotency.held_key(),
         {:ok, _row} = stored <-
           stored_row(session.id, user_row(text, metadata, command_key)) do
      stored
    else
      _ -> persist_sent(session, text, metadata, command_key)
    end
  end

  defp user_row(text, metadata, command_key) do
    %{
      role: "user",
      source_markdown: text,
      metadata: Map.put(metadata, "command_key", command_key)
    }
  end

  # The row stored under `row`'s key: one query, on the failure path and
  # before a keyed send is dispatched and stores (above). `{:ok, nil}` when its
  # words or attachments are not `row`'s. `nil` when there is none, `:unknown`
  # when the read fails too.
  defp stored_row(session_id, %{metadata: %{"command_key" => command_key}} = row) do
    Message
    |> where([m], m.session_id == ^session_id and m.role == "user")
    |> where([m], fragment("?->>'command_key' = ?", m.metadata, ^command_key))
    |> order_by([m], m.seq)
    |> limit(1)
    |> Repo.one()
    |> case do
      nil -> nil
      stored -> {:ok, if(same_send?(stored, row), do: Map.take(stored, [:id, :seq]))}
    end
  rescue
    _ -> :unknown
  catch
    :exit, _ -> :unknown
  end

  # The key holds the sender (`Barkpark.Idempotency.hash_key/4`), so the same
  # key, words and attachments are the same send. The words are read through
  # the changeset that stored them: it keeps blank text as nil.
  defp same_send?(stored, row) do
    sent = Message.changeset(%Message{}, row)

    stored.source_markdown == Ecto.Changeset.get_field(sent, :source_markdown) and
      stored.metadata == row.metadata
  end

  defp persist(session_id, row, append) do
    case append.(session_id, row) do
      {:ok, message} -> {:ok, Map.take(message, [:id, :seq])}
      {:error, reason} -> persist_failed(reason)
    end
  rescue
    exception -> persist_failed(exception)
  catch
    :exit, reason -> persist_failed({:exit, reason})
  end

  defp persist_failed(reason) do
    Logger.warning("chat transport: failed to persist user turn: #{inspect(reason)}")
    {:error, reason}
  end
end
