defmodule BarkparkWeb.ProposalController do
  @moduledoc """
  Review text edits under /w/:workspace_slug/p/:project_slug/v1/data/proposals/:dataset/:type.

  POST accepts doc_id, ifRevisionID, selection and instruction. GET lists the
  latest 100 proposals. GET /:id includes visible rows and decision metadata.
  These routes require propose permission. Tokens see only their own proposals.

  POST /:id/apply and /:id/undo require Idempotency-Key. POST /:id/reject
  accepts an optional reason. POST /:id/publish requires separate publishApproval
  for the whole reviewed draft and its published base.
  Retries return the original published revision. All four actions require a
  signed-in browser account, x-requested-with and write permission. Publishing
  also requires publish permission.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content.{CallerContext, ProposalService}
  alias Barkpark.Tenancy.Auth
  alias BarkparkWeb.ErrorResponse

  plug :authorize_proposal

  def index(conn, _params), do: respond(conn, ProposalService.index(conn.assigns.proposal_scope))

  def show(conn, %{"id" => id}),
    do: respond(conn, ProposalService.show(conn.assigns.proposal_scope, id))

  def propose(conn, params) do
    result =
      ProposalService.propose(
        conn.assigns.proposal_scope,
        params["doc_id"],
        params["ifRevisionID"],
        params["selection"],
        params["instruction"]
      )

    respond(conn, result, 201)
  end

  def approve(conn, %{"id" => id}) do
    case ProposalService.apply(conn.assigns.proposal_scope, id, key(conn)) do
      {:ok, receipt} ->
        result = receipt |> Map.drop([:rows]) |> Map.put(:_rev, receipt.rev_after)
        json(conn, %{result: result})

      error ->
        respond(conn, error)
    end
  end

  def reject(conn, %{"id" => id} = params),
    do: respond(conn, ProposalService.reject(conn.assigns.proposal_scope, id, params["reason"]))

  def undo(conn, %{"id" => id}) do
    case ProposalService.undo_proposal(conn.assigns.proposal_scope, id, key(conn)) do
      {:ok, rev} -> json(conn, %{result: %{_rev: rev}})
      error -> respond(conn, error)
    end
  end

  def publish(conn, %{"id" => id} = params),
    do:
      respond(
        conn,
        ProposalService.publish(conn.assigns.proposal_scope, id, params["publishApproval"])
      )

  defp key(conn) do
    case get_req_header(conn, "idempotency-key") do
      [key] -> key
      _ -> nil
    end
  end

  defp authorize_proposal(conn, _) do
    ws = conn.assigns.current_workspace.id
    action = action_name(conn)
    token = conn.assigns[:api_token]
    user = conn.assigns[:current_user]

    with {:ok, class} <- principal(conn, action, token, user),
         :ok <- Auth.authorize(token || user, ws, permission(action)) do
      assign(conn, :proposal_scope, %{
        workspace_id: ws,
        project_id: conn.assigns.current_project.id,
        dataset: conn.path_params["dataset"],
        type: conn.path_params["type"],
        caller_context: CallerContext.from_conn(conn),
        actor_class: class,
        token_class: token && token.token_class
      })
    else
      _ -> ErrorResponse.emit(conn, {:error, :forbidden})
    end
  end

  defp permission(action) when action in [:index, :show, :propose], do: :propose
  defp permission(:publish), do: :publish
  defp permission(_), do: :write

  # A valid API credential always wins over a simultaneous account cookie.
  defp principal(_, action, %Barkpark.Auth.ApiToken{} = token, _)
       when action in [:index, :show, :propose] do
    {:ok, if(token.token_class == "b3_propose", do: :b3_propose, else: :agent)}
  end

  defp principal(conn, action, nil, %Barkpark.Accounts.User{id: id}) do
    cond do
      action in [:index, :show] ->
        {:ok, :human}

      conn.assigns[:current_user_via] == :cookie and conn.assigns[:session_csrf_verified] == true and
          conn.private[:verified_account_id] == id ->
        {:ok, :human}

      true ->
        :forbidden
    end
  end

  defp principal(_, _, _, _), do: :forbidden

  @messages %{
    proposal_rejected: "This proposal was rejected.",
    proposal_already_applied: "This proposal was already applied.",
    proposal_not_applied: "Apply this proposal before publishing or undoing it.",
    proposal_undone: "This approval was undone.",
    proposal_stale: "The review no longer matches. Review the current version again.",
    proposal_expired: "This proposal expired. Create a new proposal.",
    undo_conflict: "The approved fields have changed.",
    invalid_reason: "Provide a text reason of at most 4096 bytes.",
    invalid_selection: "Select existing text fields or paragraphs.",
    invalid_instruction: "Provide one plain text replacement per selection.",
    missing_precondition: "Provide the current revision in ifRevisionID.",
    missing_idempotency_key: "Send an Idempotency-Key header of 1 to 255 bytes."
  }

  defp respond(conn, result, status \\ 200)

  defp respond(conn, {:ok, result}, status),
    do: conn |> put_status(status) |> json(%{result: result})

  defp respond(conn, {:question, text}, _), do: json(conn, %{result: %{question: text}})

  defp respond(conn, {:error, %{code: code, status: status} = error}, _) do
    case @messages[code] do
      nil ->
        ErrorResponse.emit(conn, {:error, code})

      message ->
        ErrorResponse.emit_custom(
          conn,
          status,
          Atom.to_string(code),
          message,
          Map.take(error, [:paths])
        )
    end
  end

  defp respond(conn, {:error, _} = error, _), do: ErrorResponse.emit(conn, error)
end
