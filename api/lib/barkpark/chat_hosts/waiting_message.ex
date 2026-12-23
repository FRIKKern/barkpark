defmodule Barkpark.ChatHosts.WaitingMessage do
  @moduledoc """
  A message sent while the bot still answers an earlier one
  (task-99aabf1cbf8c059d).

  A host runs one turn per conversation and refuses another. So
  `ChatHosts.next_commands/1` keeps a message back while an older one of the
  same conversation, on the same host, is open, and hands them out one at a
  time in the order they were sent. A Stop, an answer to an ask and any other
  command is never kept back.

  ## The host is still busy when the turn is over

  It reports `turn_completed` before the provider has exited, and refuses the
  next turn until it has. Its heartbeat says when that is, but only every 15 s.
  So a refused message is tried again (`refused?/2`, `again/1`): after 1 s, 2 s,
  4 s and so on, at most 15 s apart. The host refuses before the provider is
  given a word, so it is never run twice. The refusal ends no turn and is not
  shown: the lease it came on is closed, and the message goes on under the next
  link of its key (`LeaseChain`), with its place in the order kept.

  ## An older turn that never ends

  Whether a turn is dead is decided where it was (`ChatHosts.turn_held?/1`): its
  lease is not renewed, and 90 s after it expired the sweep ends it. A host
  that has been heard since is not waited for (`before?/2` asks for the end at
  once). A host that does not name the turns it runs (`held_leases`, older than
  #26823) renews a dead turn for ever, so no message waits for a turn there: only
  its refusals make one wait, and the messages after it.

  ## A restart, and a host that is away

  The queue is in memory, so the message is stored on its lease (`turn_command`)
  and put back by `lost/2`. What gives the bot its Barkpark tools is not stored: it
  then answers without them, and the chat says so. A message no host was handed is
  kept until the host has been away for an hour (`overdue?/2`).
  """

  import Ecto.Query

  alias Barkpark.ChatHosts.{EventText, ExecutionLease, RegisteredHost}
  alias Barkpark.Repo
  alias Barkpark.StudioChat.Runtime.Command
  alias Barkpark.StudioChat.Session

  @longest_wait 15
  @away_limit 3600
  # A lease is stored a moment before it is on the queue.
  @queued_within 10
  @fields ~w(content cwd bot_folder mode model effort bypass_armed developer_instructions attachments)a
  @attachment_fields ~w(id media_type byte_size name)a

  @doc """
  What a lease stores of the turn it is for, or nil for any other command.
  """
  def stored(%Command{operation: :send_turn, payload: payload} = command) do
    EventText.replace_nul(%{
      "payload" => payload |> Map.take(@fields) |> Map.new(fn {k, v} -> {to_string(k), v} end),
      "provider_session_id" => command.provider_session_id
    })
  end

  def stored(_command), do: nil

  @doc "The stored turn as the command it was, but for the bot's tools."
  def command(%ExecutionLease{turn_command: %{"payload" => payload} = turn} = lease) do
    payload = known(payload, @fields)

    payload =
      if payload[:attachments],
        do:
          Map.update!(
            payload,
            :attachments,
            &Enum.map(&1, fn a -> known(a, @attachment_fields) end)
          ),
        else: payload

    %Command{
      operation: :send_turn,
      provider: lease.provider,
      session_id: lease.session_id,
      provider_session_id: turn["provider_session_id"],
      idempotency_key: lease.command_key,
      payload: payload
    }
  end

  defp known(map, keys),
    do:
      for(
        key <- keys,
        {:ok, value} <- [Map.fetch(map, to_string(key))],
        into: %{},
        do: {key, value}
      )

  @doc "A message no host was handed yet."
  def waiting, do: dynamic([l], not is_nil(l.turn_command) and is_nil(l.handed_out_at))

  def waiting?(%ExecutionLease{turn_command: turn, handed_out_at: at}),
    do: not is_nil(turn) and is_nil(at)

  @doc """
  The host's messages that were on the queue of a server since stopped: waiting,
  and not among `queued`.
  """
  def lost(host_id, queued) do
    before = DateTime.add(DateTime.utc_now(), -@queued_within)

    from(l in ExecutionLease,
      where: l.host_id == ^host_id and l.status == "leased" and is_nil(l.revoked_at),
      where: ^waiting(),
      where: l.inserted_at < ^before and l.id not in ^queued,
      order_by: [asc: l.inserted_at]
    )
    |> Repo.all()
  end

  @doc "Whether a refused message's next try is still to come."
  def later?(%ExecutionLease{turn_command: %{"not_before" => at}}, now) do
    {:ok, at, _} = DateTime.from_iso8601(at)
    DateTime.compare(now, at) == :lt
  end

  def later?(_lease, _now), do: false

  @doc """
  The open turns of the same conversation and host that were sent before `lease`
  and have not ended, as `{lease_id, expires_at, sweepable, heard_since}`;
  `sweepable` is `ChatHosts`' own rule. For a host that does not name the turns it
  runs, only the messages that wait themselves: a refused one is not passed by.
  """
  def before(%ExecutionLease{} = lease, open, sweepable) do
    from(l in ExecutionLease,
      join: s in Session,
      on: s.id == l.session_id,
      join: h in RegisteredHost,
      on:
        h.id == l.host_id and
          (h.lists_held_leases or (is_nil(l.handed_out_at) and l.status == "leased")),
      where: l.host_id == ^lease.host_id and l.session_id == ^lease.session_id,
      where: not is_nil(l.turn_command),
      where: ^open,
      where:
        l.inserted_at < ^lease.inserted_at or
          (l.inserted_at == ^lease.inserted_at and l.id < ^lease.id),
      select: %{id: l.id, expires_at: l.expires_at, heard_since?: h.last_seen_at > l.expires_at}
    )
    |> select_merge(^%{sweepable?: sweepable})
    |> Repo.all()
  end

  @doc "A waiting message whose host has been away for an hour. `ttl` is a lease's."
  def overdue(ttl, now) do
    expired = DateTime.add(now, ttl - @away_limit)
    dynamic([l], ^waiting() and l.expires_at <= ^expired)
  end

  def overdue?(%ExecutionLease{} = lease, ttl, now) do
    waiting?(lease) and
      DateTime.compare(lease.expires_at, DateTime.add(now, ttl - @away_limit)) != :gt
  end

  @doc "The host's answer to a turn it could not start: it still runs another."
  def refused?(%ExecutionLease{turn_command: %{}, last_cursor: 0}, %{
        "kind" => "terminal",
        "error" => %{"message" => message}
      })
      when is_binary(message),
      do: String.ends_with?(message, "already has an active turn")

  def refused?(_lease, _event), do: false

  @doc "`lease`'s message once more, under `key`: the lease to insert."
  def again(%ExecutionLease{turn_command: turn} = lease, key, ttl) do
    now = DateTime.utc_now()
    tries = (turn["tries"] || 0) + 1
    wait = min(Integer.pow(2, min(tries, 5) - 1), @longest_wait)

    turn =
      Map.merge(turn, %{
        "tries" => tries,
        "not_before" => now |> DateTime.add(wait) |> DateTime.to_iso8601()
      })

    %ExecutionLease{
      host_id: lease.host_id,
      workspace_id: lease.workspace_id,
      session_id: lease.session_id,
      provider: lease.provider,
      api_token_id: lease.api_token_id,
      command_key: key,
      turn_command: turn,
      expires_at: DateTime.add(now, ttl),
      # Its place among the messages, and its age, are those of the first try.
      inserted_at: lease.inserted_at
    }
  end
end
