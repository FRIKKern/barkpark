defmodule Barkpark.Plugins.Barkifact.Web.PaneLive do
  @moduledoc """
  The Studio "Barkifacts" pane: `/w/:ws/p/:proj/studio/barkifacts` (the list)
  and `/w/:ws/p/:proj/studio/barkifacts/:id` (one page: preview, versions,
  roll back, delete).

  Mounted on the `:public` plugin bucket, so the scoped copy rides
  `live_session :scoped_plugin_public`: the URL workspace is membership-gated
  by `ResolveWorkspace`, and `PluginScopeSession :scope` binds it. Every read
  goes through `Pages` with the viewer's own caller context, so the row ACL
  decides what the list holds: my pages, or every page for a workspace admin.
  The flat `/studio/barkifacts` copy redirects to `/studio` and reads nothing.

  The preview IS the shell (`/a/:id`) in a frame: page code never runs in
  Studio's own document. Titles and notes are rendered as escaped text.

  **Delete** is the one delete door in Barkifact (`Pages.delete/3`). It needs
  a signed-in PERSON (a user session; a token session is refused) who types
  the page id, after seeing the id, the owner and when it was created. The
  link `bp barkifact delete` prints (`?confirm=delete`) opens that box; it
  never deletes by itself.
  """
  use BarkparkWeb, :live_view

  alias Barkpark.Content.CallerContext
  alias Barkpark.Plugins.Barkifact.{Config, Pages}
  alias BarkparkWeb.ScopeHelpers

  @impl true
  def mount(params, _session, socket) do
    case socket.assigns[:current_workspace] do
      %{id: ws_id, slug: slug} when is_binary(ws_id) ->
        if params["workspace_slug"] == slug do
          {:ok,
           assign(socket,
             page_title: "Barkifacts",
             enabled?: Config.enabled_for?(ws_id),
             flash_msg: nil
           )}
        else
          {:ok, redirect(socket, to: "/studio")}
        end

      _ ->
        {:ok, redirect(socket, to: "/studio")}
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply, load(socket, params)}
  end

  defp load(%{assigns: %{enabled?: false}} = socket, _params), do: assign(socket, view: :off)

  defp load(socket, %{"id" => id} = params) do
    scope = scope(socket)

    case Pages.get(scope, id) do
      {:ok, doc} ->
        versions =
          case Pages.versions(scope, id) do
            {:ok, v} -> v
            _ -> []
          end

        assign(socket,
          view: :show,
          doc: doc,
          versions: versions,
          confirm?: params["confirm"] == "delete",
          person?: person?(socket)
        )

      _ ->
        assign(socket, view: :missing)
    end
  end

  defp load(socket, _params),
    do: assign(socket, view: :index, pages: Pages.list(scope(socket)), base: base_path(socket))

  @impl true
  # Every event re-asks whether Barkifact is still on, and acts only on the
  # page this view loaded through the viewer's own row ACL. A forged event
  # (no loaded page, or the plugin turned off meanwhile) does nothing.
  def handle_event(event, params, socket) do
    cond do
      socket.assigns[:view] != :show ->
        {:noreply, socket}

      not Config.enabled_for?(socket.assigns.current_workspace.id) ->
        {:noreply, assign(socket, flash_msg: "Barkifacts are off in this workspace.")}

      true ->
        do_event(event, params, socket)
    end
  end

  defp do_event("rollback", %{"rev" => rev}, %{assigns: %{doc: doc}} = socket) when is_binary(rev) do
    case Pages.rollback(scope(socket), doc.doc_id, rev, doc.rev) do
      {:ok, _} ->
        {:noreply, socket |> assign(flash_msg: "Rolled back: a new version now holds that one.") |> reload()}

      {:error, {:rev_mismatch, _}} ->
        {:noreply, socket |> assign(flash_msg: "The page changed meanwhile. Reloaded; try again.") |> reload()}

      _ ->
        {:noreply, assign(socket, flash_msg: "Roll back was refused.")}
    end
  end

  defp do_event("delete", %{"typed" => typed}, %{assigns: %{doc: doc}} = socket) when is_binary(typed) do
    case Pages.delete(scope(socket), doc.doc_id, String.trim(typed)) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Deleted. The page and its link are gone.")
         |> push_navigate(to: base_path(socket))}

      {:error, :confirmation_mismatch} ->
        {:noreply, assign(socket, flash_msg: "Type the page id exactly to delete it.")}

      {:error, :needs_human} ->
        {:noreply, assign(socket, flash_msg: "Only a signed-in person can delete a page.")}

      _ ->
        {:noreply, assign(socket, flash_msg: "Delete was refused.")}
    end
  end

  defp do_event(_event, _params, socket), do: {:noreply, socket}

  defp reload(socket), do: load(socket, %{"id" => socket.assigns.doc.doc_id})

  defp scope(socket), do: ScopeHelpers.scope_opts(socket)

  defp person?(socket) do
    match?(%CallerContext{principal_type: :user}, scope(socket)[:caller_context])
  end

  defp base_path(socket) do
    "/w/#{socket.assigns.current_workspace.slug}/p/#{socket.assigns.current_project.slug}/studio/barkifacts"
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="bp-bf" data-test-id="barkifact-pane">
      <style>
        .bp-bf { padding:20px 24px; font-family:var(--font); display:flex; flex-direction:column; gap:16px; flex:1; min-height:0; }
        .bp-bf h2 { margin:0; font-size:18px; }
        .bp-bf table { border-collapse:collapse; width:100%; }
        .bp-bf td, .bp-bf th { text-align:left; padding:6px 8px; border-bottom:1px solid var(--border-muted); font-size:13px; }
        .bp-bf .muted { color:var(--muted-text); }
        .bp-bf .note { padding:8px 12px; border:1px solid var(--border-muted); border-radius:8px; }
        .bp-bf iframe { width:100%; min-height:60vh; border:1px solid var(--border-muted); border-radius:8px; }
        .bp-bf .danger { border-color:var(--danger, #b42318); }
        .bp-bf .row { display:flex; gap:12px; align-items:center; flex-wrap:wrap; }
      </style>
      <p :if={@flash_msg} class="note" data-test-id="barkifact-msg">{@flash_msg}</p>
      <%= case @view do %>
        <% :off -> %>
          <h2>Barkifacts</h2>
          <p class="muted">Barkifacts are off in this workspace. An admin can turn them on in the workspace's plugin settings.</p>
        <% :index -> %>
          <h2>Barkifacts</h2>
          <p :if={@pages == []} class="muted">No pages yet. Publish one with <code>bp barkifact publish</code>.</p>
          <table :if={@pages != []} data-test-id="barkifact-list">
            <tr><th>Title</th><th>Version</th><th>Updated</th><th></th></tr>
            <tr :for={p <- @pages}>
              <td><.link navigate={@base <> "/" <> p.doc_id}>{(p.content || %{})["pageTitle"]}</.link></td>
              <td>v{(p.content || %{})["version"]}</td>
              <td class="muted">{p.updated_at}</td>
              <td><a href={"/a/" <> p.doc_id} target="_blank" rel="noopener">Open</a></td>
            </tr>
          </table>
        <% :missing -> %>
          <h2>Not found</h2>
          <p class="muted">No such page, or it isn't yours to see.</p>
        <% :show -> %>
          <div class="row">
            <h2 data-test-id="barkifact-title">{@doc.content["pageTitle"]}</h2>
            <span class="muted">v{@doc.content["version"]}</span>
            <a href={"/a/" <> @doc.doc_id} target="_blank" rel="noopener">Open the share link</a>
          </div>
          <iframe src={"/a/" <> @doc.doc_id} title="Preview" data-test-id="barkifact-preview"></iframe>
          <h3>Versions</h3>
          <table data-test-id="barkifact-history">
            <tr><th>Version</th><th>Note</th><th>When</th><th></th></tr>
            <tr :for={v <- @versions}>
              <td>v{v.version}{if v.current, do: " (current)"}</td>
              <td>{v.note}</td>
              <td class="muted">{v.at}</td>
              <td>
                <button :if={!v.current} phx-click="rollback" phx-value-rev={v.rev} data-test-id="barkifact-rollback">
                  Roll back to v{v.version}
                </button>
              </td>
            </tr>
          </table>
          <details class="note danger" open={@confirm?} data-test-id="barkifact-delete">
            <summary>Delete this page</summary>
            <p>
              Deleting is permanent: every version and the share link stop working.
              Page id <code>{@doc.doc_id}</code>, owner <code>{@doc.owner_id}</code>,
              created {@doc.inserted_at}.
            </p>
            <%= if @person? do %>
              <form phx-submit="delete" class="row">
                <label>Type the page id to confirm <input name="typed" autocomplete="off" /></label>
                <button type="submit">Delete permanently</button>
              </form>
            <% else %>
              <p class="muted">Only a person signed in to Studio can delete a page.</p>
            <% end %>
          </details>
      <% end %>
    </div>
    """
  end

end
