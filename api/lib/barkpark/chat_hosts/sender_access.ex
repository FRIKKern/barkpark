defmodule Barkpark.ChatHosts.SenderAccess do
  @moduledoc """
  Who sent a waiting message, and whether they may still send it
  (task-99aabf1cbf8c059d).

  A message that waited (`Barkpark.ChatHosts.WaitingMessage`) is asked about
  again when its turn comes, by the rules of the door it came through. The lease
  keeps who sent it, by id, and which door: the chat API (`"api"`), a workspace's
  chat page in Studio (`"studio"`) or the one that names no workspace
  (`"studio_flat"`). Of a person who signed in by their identity provider's second
  factor it keeps that too (`"idp_mfa"`), as the pages ask such a person for no other.
  A message without it, also one stored before it was kept, counts as a sign-in without:
  nothing tells the two apart, and one that is not delivered stays in the chat, to be
  sent again. The rules live in the web layer, in the module named by
  `config :barkpark, :chat_sender_access`.

  `may_still_send?/2` with `hold: true` runs in the transaction that hands the
  message over. It locks every row the answer rests on for as long as that
  transaction runs, so the answer holds until the message is handed over. A row
  that is being changed right now is not waited for, and a table that is locked whole
  only for `lock_wait!/0`'s moment: the query raises, and so does any other fault. An answer is only ever yes or no; without one the message
  goes on waiting.
  """

  import Ecto.Query

  alias Barkpark.Access.Grant
  alias Barkpark.Accounts.{User, WebauthnCredential}
  alias Barkpark.Auth.ApiToken
  alias Barkpark.ChatHosts.ExecutionLease
  alias Barkpark.Repo
  alias Barkpark.StudioChat
  alias Barkpark.StudioChat.Session
  alias Barkpark.Tenancy.{Membership, Organization, Role, RolePermission, Workspace}

  @type sender :: %{String.t() => String.t() | true}

  @doc "Whether `sender` may send a message to `session` now."
  @callback may_send?(sender(), Session.t()) :: boolean()

  @doc """
  First in the transaction that hands a message over: no lock in it is waited for
  longer than half a second. A workspace import locks whole tables while it runs,
  and `NOWAIT` covers rows alone; the host's other commands would wait with it.
  """
  @spec lock_wait!() :: :ok
  def lock_wait! do
    Repo.query!("SELECT set_config('lock_timeout', '500ms', true)")
    :ok
  end

  @doc """
  Who sends, as a lease stores it, or nil for nobody. `idp_mfa?`: a person who signed
  in by their identity provider's second factor.
  """
  @spec sender(term(), String.t(), boolean()) :: sender() | nil
  def sender(who, door, idp_mfa? \\ false)

  def sender(%ApiToken{id: id}, door, _), do: %{"kind" => "token", "id" => id, "door" => door}

  def sender(%User{id: id}, door, idp_mfa?) do
    sender = %{"kind" => "user", "id" => id, "door" => door}
    if idp_mfa?, do: Map.put(sender, "idp_mfa", true), else: sender
  end

  def sender(_nobody, _door, _idp_mfa?), do: nil

  @doc """
  The sender in the options of a send: a page names it (`:sender`), and the chat API
  names its token (`:api_token_id`).
  """
  @spec of(keyword()) :: sender() | nil
  def of(opts) do
    token_id = opts[:api_token_id]
    opts[:sender] || if(token_id, do: sender(%ApiToken{id: token_id}, "api"))
  end

  @doc """
  Whether the message of `lease` may still be sent by the one who sent it, in the
  conversation as it is now. Raises when that cannot be read.
  """
  @spec may_still_send?(ExecutionLease.t(), keyword()) :: boolean()
  def may_still_send?(%ExecutionLease{turn_command: %{"sender" => %{} = sender}} = lease, opts) do
    if opts[:hold], do: hold!(sender, lease)

    case StudioChat.get_session(lease.session_id) do
      %Session{owner_workspace_id: ws} = session when ws == lease.workspace_id ->
        Application.fetch_env!(:barkpark, :chat_sender_access).may_send?(sender, session)

      _gone_or_moved ->
        false
    end
  end

  def may_still_send?(%ExecutionLease{}, _opts), do: false

  # Everything an answer may rest on: more than one door reads, never less than any.
  defp hold!(sender, lease) do
    held(from(s in Session, where: s.id == ^lease.session_id, select: s.id))
    {owner, home} = token(sender)
    people = Enum.reject([sender["id"], owner], &is_nil/1)
    held(from(u in User, where: u.id in ^people, select: u.id))

    # The chat's own, the token's, and the Default one that a token without a
    # workspace and the page that names none go by.
    default? = sender["door"] == "studio_flat" or (sender["kind"] == "token" and is_nil(home))
    near = Enum.reject([lease.workspace_id, home], &is_nil/1)

    workspaces =
      held(
        from(w in Workspace,
          where: w.id in ^near or (^default? and w.is_default),
          select: w.id
        )
      )

    from(m in Membership,
      where: m.workspace_id in ^workspaces and m.principal_id in ^people,
      select: m.role
    )
    |> held()
    |> Kernel.--(Membership.roles())
    |> hold_roles(workspaces)

    if owner && is_nil(home),
      do: held(from(g in Grant, where: g.grantee_user_id == ^owner, select: g.id))

    if sender["kind"] == "user" and sender["idp_mfa"] != true, do: hold_factor(sender["id"])
    :ok
  end

  # Whether a firm asks the person for a second factor, and they have one: by any
  # workspace they have a seat in. (An app's code is on the person's own row.)
  defp hold_factor(id) do
    held(from(c in WebauthnCredential, where: c.user_id == ^id, select: c.id))
    seats = from(m in Membership, where: m.principal_type == "user" and m.principal_id == ^id)
    seats = held(select(seats, [m], m.workspace_id))
    firms = held(from(w in Workspace, where: w.id in ^seats, select: w.organization_id))
    firms = Enum.reject(firms, &is_nil/1)
    held(from(o in Organization, where: o.id in ^firms, select: o.id))
  end

  # A token's rights rest on its owner's too, and on its own workspace.
  defp token(%{"kind" => "token", "id" => id}) do
    from(t in ApiToken, where: t.id == ^id, select: {t.owner_user_id, t.workspace_id})
    |> held()
    |> List.first({nil, nil})
  end

  defp token(_user), do: {nil, nil}

  # What a role that is not built in may do is stored. One without a workspace
  # counts in all of them.
  defp hold_roles([], _workspaces), do: :ok

  defp hold_roles(names, workspaces) do
    ids =
      held(
        from(r in Role,
          where: r.name in ^names and (r.workspace_id in ^workspaces or is_nil(r.workspace_id)),
          select: r.id
        )
      )

    held(from(p in RolePermission, where: p.role_id in ^ids, select: p.id))
  end

  defp held(query), do: query |> lock("FOR SHARE NOWAIT") |> Repo.all()
end
