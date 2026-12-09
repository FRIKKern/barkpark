defmodule BarkparkWeb.Studio.StudioLive.Handlers.Delete do
  @moduledoc """
  Delete-with-reference-check. Behaviour-preserving extraction of the
  StudioLive handler bodies.
  """
  use Gettext, backend: BarkparkWeb.Gettext

  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView

  alias Barkpark.Content
  alias Barkpark.Content.Edges
  alias Barkpark.Content.FixedDocuments
  alias Barkpark.Plugins.Sheets.Session
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Desk.PaneComponent
  alias BarkparkWeb.Studio.PaneBuilder
  alias BarkparkWeb.Studio.SheetGrid.GridData
  alias BarkparkWeb.Studio.StudioLive.Shared

  def delete_doc(socket) do
    doc = socket.assigns[:editor_doc]
    type = socket.assigns[:editor_type]

    if doc && type do
      # Probe via the arrayOf-aware inbound-edge engine over `content_edges`
      # (the same one the unpublish guard uses) — NOT the scalar-only
      # `find_referencing_docs`, which undercounts `arrayOf`-of-`reference`
      # referencers, so the delete modal previewed FEWER affected documents than
      # the disconnect/delete would actually touch. Map each inbound edge to the
      # modal's {doc_id, type, title, field} shape.
      refs =
        doc.doc_id
        |> Content.Graph.reverse_referencers(
          [dataset: socket.assigns.dataset] ++ ScopeHelpers.scope_opts(socket)
        )
        |> Enum.map(fn r ->
          %{doc_id: r.from_doc_id, type: r.type, title: r.title, field: r.via_field}
        end)

      {:noreply, assign(socket, show_delete: true, delete_refs: refs)}
    else
      {:noreply, socket}
    end
  end

  def close_delete(socket) do
    {:noreply, assign(socket, show_delete: false, delete_refs: [])}
  end

  # The success sentence. A delete used to answer with nothing but the jump back
  # to the list (stranger walk, 2026-09-30) — the press-answer region was left to
  # narrate it as "Opened “Disconnect references and delete”." Name what went,
  # and how many references the disconnect removed.
  @doc false
  def deleted_sentence(doc, disconnected?, refs) do
    # The desk row's own name for the document (task-5443f7448d259c66): an
    # untitled draft used to be named by its raw `drafts.<type>-<hex>` id.
    title = PaneBuilder.display_title(doc)

    cond do
      disconnected? and refs >= 1 ->
        ngettext(
          "Deleted “%{title}” and removed 1 reference to it.",
          "Deleted “%{title}” and removed %{count} references to it.",
          refs,
          title: title
        )

      true ->
        gettext("Deleted “%{title}”.", title: title)
    end
  end

  def confirm_delete(params, socket) do
    doc = socket.assigns[:editor_doc]
    type = socket.assigns[:editor_type]

    # A listed fixed document is not deleted, so its referrers are left as
    # they are: the delete below meets the same refusal and says so.
    disconnect? = doc && type && params["disconnect"] == "true" && deletable?(socket, doc, type)

    # What the disconnect is about to rewrite, read first: a field in each
    # stored row, a referring draft's included (the edge index has none), so
    # the sentence counts the references it removed.
    removed =
      if disconnect?,
        do: socket |> references_held(doc) |> Enum.map(&length(&1.fields)) |> Enum.sum(),
        else: 0

    disconnect =
      if disconnect?,
        do:
          Content.disconnect_references(
            doc.doc_id,
            socket.assigns.dataset,
            Shared.disconnect_opts(socket)
          ),
        else: :ok

    case disconnect do
      {:error, {:outside_write_grant, denied}} ->
        {:noreply,
         socket
         |> assign(show_delete: false, delete_refs: [])
         |> put_flash(:error, Shared.outside_grant_disconnect_message(denied, "deleted"))}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(show_delete: false, delete_refs: [])
         |> put_flash(:error, Content.Errors.to_envelope({:error, reason}).message)}

      :ok ->
        do_confirm_delete(params, socket, doc, type, removed)
    end
  end

  defp deletable?(socket, doc, type) do
    opts = Shared.hook_opts(socket)
    FixedDocuments.check_delete(doc.doc_id, type, socket.assigns.dataset, opts) == :ok
  end

  @doc false
  def fixed_sentence(doc) do
    title = PaneBuilder.display_title(doc)
    gettext("“%{title}” is a fixed document of its type and cannot be deleted.", title: title)
  end

  defp references_held(socket, doc),
    do:
      Edges.referencing_fields(
        doc.doc_id,
        socket.assigns.dataset,
        ScopeHelpers.scope_opts(socket)
      )

  defp do_confirm_delete(params, socket, doc, type, removed) do
    if doc && type do
      case delete_open_doc(socket, doc, type) do
        {:error, {:halted, reason}} ->
          {:noreply,
           socket
           |> assign(show_delete: false, delete_refs: [])
           |> put_flash(:error, gettext("Delete cancelled: %{reason}", reason: reason))}

        {:ok, _} ->
          new_path = Enum.take(socket.assigns.nav_path, length(socket.assigns.nav_path) - 1)

          {:noreply,
           socket
           |> assign(show_delete: false, delete_refs: [])
           |> put_flash(:info, deleted_sentence(doc, params["disconnect"] == "true", removed))
           |> push_patch(to: Shared.studio_path(socket, new_path, socket.assigns.dataset))
           |> focus_after_delete(doc, type)}

        # One of the type's fixed documents (409 `fixed_document`): name it.
        {:error, {:fixed_document, :delete, _type, _id}} ->
          {:noreply,
           socket
           |> assign(show_delete: false, delete_refs: [])
           |> put_flash(:error, fixed_sentence(doc))}

        # A generic failure (not_found, rev_mismatch, …) must NOT be mistaken
        # for success: the doc still exists, so close the modal but stay put
        # and surface the error instead of silently navigating away.
        {:error, _} ->
          {:noreply,
           socket
           |> assign(show_delete: false, delete_refs: [])
           |> put_flash(:error, gettext("Failed to delete"))}
      end
    else
      {:noreply, socket}
    end
  end

  # A sheet's live session would persist its unflushed ops after the delete
  # (debounce or terminate) and upsert the sheet back. Discard it on both
  # sides of the delete: before, so nothing is pending; after, in case a
  # collaborator's edit restarted it in between.
  defp delete_open_doc(socket, doc, "sheet") do
    slug = Content.published_id(doc.doc_id)
    scope = GridData.session_scope(%{doc: doc})

    :ok = Session.discard(slug, socket.assigns.dataset, scope)

    result =
      Content.delete_document(
        doc.doc_id,
        "sheet",
        socket.assigns.dataset,
        Shared.hook_opts(socket)
      )

    :ok = Session.discard(slug, socket.assigns.dataset, scope)
    result
  end

  defp delete_open_doc(socket, doc, type) do
    Content.delete_document(doc.doc_id, type, socket.assigns.dataset, Shared.hook_opts(socket))
  end

  # The editor that held focus is gone after a delete, so focus fell to
  # <body> (task-bad96a2a1c3da132). Tell the client where the document sat in
  # its list, so it can focus the row that takes its place — or the pane's New
  # button when none is left.
  #
  # On the desk the rows are the list pane's own (`PaneComponent`), not the
  # Studio's `:items` panes, which the desk has not got: the list pane that
  # drew the document is asked, and it tells the page (task-3904bae587276669).
  # The index only steers the focus; the delete above was of `editor_doc`.
  defp focus_after_delete(%{assigns: %{desk_base: base}} = socket, doc, type)
       when is_binary(base) do
    published = Content.published_id(doc.doc_id)

    case desk_list(socket, type) do
      nil ->
        push_event(socket, "bp:focus-after-delete", %{type: type, id: published})

      pane ->
        send_update(PaneComponent, id: pane, focus_after_delete: %{type: type, id: published})
        socket
    end
  end

  defp focus_after_delete(socket, doc, type) do
    published = Content.published_id(doc.doc_id)

    index =
      (socket.assigns[:panes] || [])
      |> Enum.filter(&(Map.get(&1, :role) == :list and Map.get(&1, :type_name) == type))
      |> List.last()
      |> case do
        %{items: items} when is_list(items) ->
          Enum.find_index(items, fn item ->
            id = Map.get(item, :id)
            id == doc.doc_id or (is_binary(id) and Content.published_id(id) == published)
          end)

        _ ->
          nil
      end

    push_event(socket, "bp:focus-after-delete", %{
      type: type,
      id: published,
      index: index || 0
    })
  end

  # The desk's last list pane of `type` before the editor: the one the
  # document was opened from.
  defp desk_list(socket, type) do
    active = socket.assigns[:active]

    (socket.assigns[:desk_panes] || [])
    |> Enum.filter(fn view ->
      view.index != active and match?(%{kind: :list}, view.pane) and view.pane[:type] == type
    end)
    |> List.last()
    |> case do
      %{id: id} -> id
      nil -> nil
    end
  end
end
