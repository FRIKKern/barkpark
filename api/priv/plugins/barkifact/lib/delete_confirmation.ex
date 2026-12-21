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
  plug :require_delete_access when action in [:show, :confirm]
  plug RequireWithinQuota, [only: :writes, creates: []] when action == :confirm

  def url(workspace, project, dataset, id),
    do: Endpoint.url() <> confirmation_path(workspace, project, dataset, id)

  def index(conn, _params) do
    case Store.list(conn.assigns.barkifact_scope, conn.query_params) do
      {:ok, docs, cursor} ->
        next = if cursor, do: list_path(conn) <> "&" <> URI.encode_query(%{cursor: cursor})

        page(conn, :ok, "Barkifacts",
          docs: Enum.map(docs, &%{title: &1.title, href: reader_path(&1.doc_id)}),
          next: next
        )

      {:error, reason} ->
        refusal(conn, reason)
    end
  end

  def show(conn, _params), do: show_form(conn, :ok)

  def confirm(conn, _params) do
    scope = conn.assigns.barkifact_scope
    %{"id" => id} = conn.path_params
    rev = conn.body_params["ifRev"]
    confirmation = conn.body_params["confirmation"]

    case Store.confirm_delete(scope, id, rev, confirmation) do
      {:ok, _deleted} ->
        page(conn, :ok, "Barkifact deleted",
          message: "The Barkifact and all its versions were deleted.",
          link: {"Back to Barkifacts", list_path(conn)}
        )

      {:error, :confirmation_required} ->
        show_form(conn, :unprocessable_entity)

      {:error, reason} ->
        refusal(conn, reason)
    end
  end

  defp show_form(conn, status) do
    case Store.deletion_candidate(conn.assigns.barkifact_scope, conn.path_params["id"]) do
      {:ok, doc} ->
        action = confirmation_path(conn, doc.doc_id)

        page(conn, status, "Delete Barkifact",
          form: %{
            title: doc.title,
            action: action,
            cancel: reader_path(doc.doc_id),
            csrf: Plug.CSRFProtection.get_csrf_token_for(action),
            rev: doc.rev,
            error: status == :unprocessable_entity
          }
        )

      {:error, reason} ->
        refusal(conn, reason)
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
         :ok <- TenancyAuth.authorize(user, workspace.id, :read) do
      assign(conn, :barkifact_scope, %{
        dataset: dataset,
        workspace_id: workspace.id,
        caller: CallerContext.from_user(user.id),
        admin: TenancyAuth.authorize(user, workspace.id, :admin) == :ok
      })
    else
      _ -> conn |> refusal(:not_found) |> halt()
    end
  end

  defp require_delete_access(conn, _opts) do
    scope = conn.assigns.barkifact_scope

    with :ok <- TenancyAuth.authorize(conn.assigns.current_user, scope.workspace_id, :write),
         :ok <-
           LiveWriteGate.check_seat(
             caller_context: scope.caller,
             workspace_id: scope.workspace_id
           ) do
      conn
    else
      _ -> conn |> refusal(:not_found) |> halt()
    end
  end

  defp reader_path(id), do: "/a/" <> URI.encode(id, &URI.char_unreserved?/1)

  defp confirmation_path(conn, id) do
    confirmation_path(
      conn.assigns.current_workspace,
      conn.assigns.current_project,
      conn.assigns.barkifact_scope.dataset,
      id
    )
  end

  defp confirmation_path(workspace, project, dataset, id),
    do:
      studio_path(workspace, project) <>
        "/" <>
        URI.encode(id, &URI.char_unreserved?/1) <>
        "/delete?" <> URI.encode_query(%{dataset: dataset.slug})

  defp list_path(conn) do
    studio_path(conn.assigns.current_workspace, conn.assigns.current_project) <>
      "?" <> URI.encode_query(%{dataset: conn.assigns.barkifact_scope.dataset.slug})
  end

  defp studio_path(workspace, project),
    do: "/w/#{workspace.slug}/p/#{project.slug}/studio/barkifacts"

  defp page(conn, status, title, assigns) do
    conn
    |> put_status(status)
    |> put_resp_header("cache-control", "private, no-store")
    |> put_view(html: __MODULE__)
    |> put_layout(false)
    |> render(
      :page,
      Keyword.merge(
        [page_title: title, form: nil, message: nil, link: nil, docs: nil, next: nil],
        assigns
      )
    )
  end

  def page(assigns) do
    ~H"""
    <main style="max-width: 36rem; margin: 0 auto; padding: clamp(24px, 6vw, 64px) 20px; overflow-wrap: anywhere">
      <section style="padding: clamp(20px, 5vw, 32px); border: 1px solid var(--border); border-radius: var(--radius-md); background: var(--bg-card)">
        <h1 style="font-size: var(--text-2xl); line-height: 1.25; margin: 0 0 12px">
          {@page_title}
        </h1>

        <p :if={@message} style="color: var(--fg-muted); margin: 0 0 20px">{@message}</p>

        <form :if={@form} action={@form.action} method="post">
          <p style="color: var(--fg-muted); margin: 0 0 24px">
            Deleting <strong style="color: var(--fg)">“{@form.title}”</strong>
            permanently removes the Barkifact and all its versions.
          </p>
          <input type="hidden" name="_csrf_token" value={@form.csrf} />
          <input type="hidden" name="ifRev" value={@form.rev} />
          <div class="form-group">
            <label class="form-label" for="barkifact-confirmation">Type the Barkifact title</label>
            <input
              type="text"
              class="form-input"
              id="barkifact-confirmation"
              name="confirmation"
              autocomplete="off"
              spellcheck="false"
              aria-invalid={@form.error && "true"}
              aria-describedby={@form.error && "barkifact-confirmation-error"}
              required
            />
            <p :if={@form.error} id="barkifact-confirmation-error" role="alert" style="color: var(--destructive); margin-top: 8px">
              Type the Barkifact title as shown above to confirm deletion.
            </p>
          </div>
          <div style="display: flex; flex-wrap: wrap; gap: 8px; margin-top: 20px">
            <button type="submit" class="btn btn-destructive">Delete Barkifact</button>
            <a class="btn" href={@form.cancel}>Cancel</a>
          </div>
        </form>

        <a :if={@link} class="btn" href={elem(@link, 1)}>{elem(@link, 0)}</a>

        <p :if={@docs == []}>No Barkifacts to show.</p>
        <ul :if={@docs not in [nil, []]} style="padding-left: 20px">
          <li :for={doc <- @docs}><a href={doc.href}>{doc.title}</a></li>
        </ul>
        <a :if={@next} class="btn" href={@next}>Next page</a>
      </section>
    </main>
    """
  end

  defp refusal(conn, {:conflict, doc}) do
    page(conn, :conflict, "Barkifact changed",
      message:
        "The Barkifact changed after you opened this form. To review the latest version, reload this page.",
      link: {"Reload confirmation", confirmation_path(conn, doc.doc_id)}
    )
  end

  defp refusal(conn, :forbidden) do
    page(conn, :forbidden, "You can’t delete this Barkifact",
      message: "Only the owner or a workspace admin can delete this Barkifact.",
      link: {"Back to Barkifacts", list_path(conn)}
    )
  end

  defp refusal(conn, :not_found),
    do: page(conn, :not_found, "Barkifact not found", message: "Check the link and workspace.")

  defp refusal(conn, {:invalid, _message}),
    do:
      page(conn, :unprocessable_entity, "Invalid request",
        message: "Open the original link and try again."
      )

  defp refusal(conn, _reason),
    do:
      page(conn, :service_unavailable, "Barkifacts are unavailable",
        message: "Try again in a moment."
      )
end
