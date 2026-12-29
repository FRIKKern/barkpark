defmodule Barkpark.WaitingMessages do
  @moduledoc """
  A conversation on a registered host, for the tests of a message that waits
  (`Barkpark.ChatHosts.WaitingMessage`): who may send in it, and what its host is
  given.
  """

  import Barkpark.AccountsFixtures, only: [register_user: 1]
  import Ecto.Query

  alias Barkpark.{Auth, ChatHosts, Repo, StudioChat, Tenancy}
  alias Barkpark.ChatHosts.{ExecutionLease, SenderAccess}
  alias Barkpark.StudioChat.Runtime.Command
  alias Barkpark.Tenancy.{Role, RolePermission}
  alias Barkpark.Tenancy.Auth, as: Seats

  @claude %{
    "installed" => true,
    "auth_ready" => true,
    "operations" => ~w(send_turn steer interrupt answer_approval close),
    "task_hands" => true
  }

  @doc "A conversation in `ws`, or in a new workspace."
  def conversation(ws \\ nil) do
    ws = ws || workspace!()
    caps = %{"protocol_version" => 1, "providers" => %{"claude" => @claude}}

    {:ok, issued} =
      ChatHosts.issue_enrollment(ws.id, %{
        name: "host-#{unique()}",
        approved_roots: [System.tmp_dir!()],
        capabilities: caps
      })

    {:ok, enrolled} = ChatHosts.enroll(issued.enrollment_token, %{capabilities: caps})
    {:ok, host} = ChatHosts.authenticate(enrolled.credential)
    {:ok, _} = ChatHosts.heartbeat(host, %{held_leases: []})
    %{ws: ws, host: host, sid: chat!(host)}
  end

  def chat!(host) do
    sid = Ecto.UUID.generate()
    on = %{execution_target: "registered_host", execution_host_id: host.id}
    row = Map.merge(%{id: sid, mode: "plan", provider: "claude"}, on)
    {:ok, _} = StudioChat.create_session(row, host.workspace_id)
    sid
  end

  def workspace! do
    {:ok, ws} = Tenancy.create_workspace(%{slug: "waits-#{unique()}", name: "W"})
    {:ok, _} = Tenancy.create_project(ws, %{slug: "default", name: "P"})
    ws
  end

  @doc "A person with a seat in `ws`."
  def person!(ws, role) do
    user = register_user("waits-#{unique()}@example.test")
    {:ok, _} = Seats.create_membership(ws.id, user.id, role, "user")
    user
  end

  @doc "A role of `ws`, or of every workspace for nil, that may do `actions`."
  def role!(ws, actions, name \\ "own-#{unique()}") do
    role = Repo.insert!(%Role{workspace_id: ws && ws.id, name: name})
    for act <- actions, do: Repo.insert!(%RolePermission{role_id: role.id, action: act})
    name
  end

  @doc "`{token, raw}`; a token of `ws` has the seat its permissions give."
  def token!(ws, permissions, opts \\ []) do
    {own, opts} = Keyword.pop(opts, :self_minted, false)
    raw = "waits-#{unique()}"
    {:ok, token} = Auth.create_token(raw, "sends", "production", permissions, ws && ws.id, opts)
    {if(own, do: Repo.update!(Ecto.Changeset.change(token, self_minted: true)), else: token), raw}
  end

  @doc "A message sent a minute ago, that waits."
  def waits!(%{host: host, sid: sid}, who, door, words \\ "The words") do
    StudioChat.append_message(sid, %{role: "user", source_markdown: words})
    sender = SenderAccess.sender(who, door)
    id = lease!(host, sid, :send_turn, %{cwd: "/tmp", content: words}, sender: sender)
    sent = DateTime.add(DateTime.utc_now(), -60)
    Repo.update_all(where(ExecutionLease, id: ^id), set: [inserted_at: sent])
    id
  end

  def lease!(host, sid, operation, payload, opts \\ []) do
    command = %Command{
      operation: operation,
      provider: "claude",
      session_id: sid,
      idempotency_key: Ecto.UUID.generate(),
      payload: payload
    }

    {:ok, %{lease_id: id}} = ChatHosts.lease_and_enqueue(host, command, opts)
    id
  end

  def lease(id), do: Repo.get!(ExecutionLease, id)
  def polled(host), do: host |> ChatHosts.next_commands() |> Enum.map(& &1.lease_id)

  @doc "The server's own lines in the chat."
  def notes(sid),
    do:
      for(%{role: "system"} = m <- StudioChat.list_messages(sid, :global), do: m.source_markdown)

  def unique, do: System.unique_integer([:positive])
end
