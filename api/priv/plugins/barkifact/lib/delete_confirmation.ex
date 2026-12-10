defmodule Barkpark.Plugins.Barkifact.DeleteConfirmation do
  @moduledoc false
  use BarkparkWeb, :controller

  import Phoenix.Component, only: [sigil_H: 2]

  alias Barkpark.Content.{CallerContext, LiveWriteGate}
  alias Barkpark.Plugins.Barkifact.Store
  alias Barkpark.Plugins.Enablement
  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.Dataset
  alias BarkparkWeb.{Endpoint, SessionIssuer}
  alias BarkparkWeb.Plugs.RequireWithinQuota

  plug :require_browser_scope
  plug RequireWithinQuota, [only: :writes, creates: []] when action == :confirm

  def url(workspace, project, dataset, id),
    do: Endpoint.url() <> path(workspace, project, dataset, id)

  def show(conn, _params) do
    scope = conn.assigns.barkifact_scope

    case Store.deletion_candidate(scope, conn.path_params["id"]) do
      {:ok, doc} ->
        action =
          path(
            conn.assigns.current_workspace,
            conn.assigns.current_project,
            scope.dataset,
            doc.doc_id
          )

        conn
        |> put_resp_header("cache-control", "private, no-store")
        |> html(
          confirmation(%{
            title: doc.title,
            action: action,
            cancel: "/a/" <> doc.doc_id,
            csrf: Plug.CSRFProtection.get_csrf_token_for(action),
            rev: doc.rev
          })
        )

      {:error, reason} ->
        refusal(conn, reason)
    end
  end

  def confirm(conn, _params) do
    scope = conn.assigns.barkifact_scope

    case Store.confirm_delete(scope, conn.path_params["id"], conn.body_params["ifRev"]) do
      {:ok, _deleted} -> html(conn, "<main><h1>Barkifact deleted</h1></main>")
      {:error, reason} -> refusal(conn, reason)
    end
  end

  defp require_browser_scope(conn, _opts) do
    with %{
           current_workspace: workspace,
           current_project: project,
           current_user: user,
           current_user_via: :cookie,
           current_user_session: session
         } <- conn.assigns,
         %{"workspace_slug" => _, "project_slug" => _} <- conn.path_params,
         true <- session.idp_mfa || !SessionIssuer.org_mfa_enrolment_blocked?(user),
         %{enabled: true} <- Enablement.effective(workspace)["barkifact"],
         dataset_slug = conn.query_params["dataset"] || "production",
         true <- Dataset.valid_slug?(dataset_slug),
         %Dataset{} = dataset <- Tenancy.get_dataset(project, dataset_slug),
         :ok <- TenancyAuth.authorize(user, workspace.id, :write),
         caller = CallerContext.from_user(user.id),
         :ok <- LiveWriteGate.check_seat(caller_context: caller, workspace_id: workspace.id) do
      assign(conn, :barkifact_scope, %{
        dataset: dataset,
        workspace_id: workspace.id,
        caller: caller,
        admin: TenancyAuth.authorize(user, workspace.id, :admin) == :ok
      })
    else
      _ -> conn |> refusal(:not_found) |> halt()
    end
  end

  defp path(workspace, project, dataset, id) do
    "/w/#{workspace.slug}/p/#{project.slug}/studio/barkifacts/#{id}/delete?" <>
      URI.encode_query(%{dataset: dataset.slug})
  end

  defp confirmation(assigns) do
    ~H"""
    <main>
      <h1>Delete Barkifact</h1>
      <p>Delete “{@title}” and all its versions? This action is permanent.</p>
      <form action={@action} method="post">
        <input type="hidden" name="_csrf_token" value={@csrf} />
        <input type="hidden" name="ifRev" value={@rev} />
        <button type="submit">Delete Barkifact</button>
        <a href={@cancel}>Cancel</a>
      </form>
    </main>
    """
    |> Phoenix.HTML.Safe.to_iodata()
  end

  defp refusal(conn, {:conflict, _doc}),
    do:
      conn |> put_status(:conflict) |> html("<p>The Barkifact changed. Open the link again.</p>")

  defp refusal(conn, :forbidden),
    do:
      conn
      |> put_status(:forbidden)
      |> html("<p>Only the owner or a workspace admin can delete this Barkifact.</p>")

  defp refusal(conn, :not_found),
    do: conn |> put_status(:not_found) |> html("<p>Barkifact not found.</p>")

  defp refusal(conn, {:invalid, _message}),
    do:
      conn
      |> put_status(:unprocessable_entity)
      |> html("<p>Open the confirmation link before deleting.</p>")

  defp refusal(conn, _reason),
    do:
      conn
      |> put_status(:service_unavailable)
      |> html("<p>The Barkifact could not be deleted.</p>")
end
