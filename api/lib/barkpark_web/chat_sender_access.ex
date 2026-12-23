defmodule BarkparkWeb.ChatSenderAccess do
  @moduledoc """
  Whether the sender of a message that waited may still send it
  (`Barkpark.ChatHosts.SenderAccess`, task-99aabf1cbf8c059d): whether the door it came
  through would let them send it if they came to it now. For Studio that is a page
  opened now.

  No rule is written here. Each door's rules are functions the door calls itself, and
  these are the same ones, so a rule that is added to one of them counts here too.

    * `"api"`, the chat API: `RequireToken` (`Auth.token_live?/1`),
      `DeriveWorkspaceFromToken.workspace_for/1`, `RequireChatAccess.chat_scope/1`,
      `ChatSessionDoor.fetch/3`.
    * `"studio"`, a workspace's chat page: `LiveAuth.admin_page?/2`,
      `LiveScope.admits_seat?/2`.
    * `"studio_flat"`, the chat page that names no workspace: `LiveAuth.admin_page?/1`,
      `ChatHostGate.permits_owner?/2`.
    * All of them end with `HostExecutionGate.may_see_session?/2` and
      `authorize_turn/2`.

  Left out, as they are not about who may send: the rate limit and the format of a
  request, whether chat is on or the server is being switched, and the project in a
  page's address.
  """

  @behaviour Barkpark.ChatHosts.SenderAccess

  alias Barkpark.Accounts.User
  alias Barkpark.Auth
  alias Barkpark.Auth.ApiToken
  alias Barkpark.{Repo, Tenancy}
  alias BarkparkWeb.{ChatSessionDoor, HostExecutionGate, LiveAuth, LiveScope}
  alias BarkparkWeb.Plugs.{DeriveWorkspaceFromToken, RequireChatAccess}
  alias BarkparkWeb.Studio.ChatHostGate

  @impl true
  def may_send?(%{"kind" => kind, "id" => id, "door" => door}, session) do
    principal = principal(kind, id)

    not is_nil(principal) and through?(door, principal, session) and
      HostExecutionGate.may_see_session?(principal, session) and
      HostExecutionGate.authorize_turn(principal, session) == :ok
  end

  defp principal("user", id), do: Repo.get(User, id)

  defp principal("token", id) do
    token = Repo.get(ApiToken, id)
    if token && Auth.token_live?(token), do: token
  end

  defp through?("api", token, session) do
    with {:ok, _workspace} <- DeriveWorkspaceFromToken.workspace_for(token),
         scope when not is_nil(scope) <- RequireChatAccess.chat_scope(token),
         do: not is_nil(ChatSessionDoor.fetch(token, scope, session.id)),
         else: (_ -> false)
  end

  defp through?("studio", principal, session) do
    ws = Tenancy.get_workspace_by_id(session.owner_workspace_id)

    not is_nil(ws) and LiveAuth.admin_page?(principal, ws) and
      LiveScope.admits_seat?(principal, ws)
  end

  defp through?("studio_flat", principal, session),
    do:
      LiveAuth.admin_page?(principal) and
        ChatHostGate.permits_owner?(principal, session.owner_workspace_id)
end
