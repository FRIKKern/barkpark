defmodule BarkparkWeb.Studio.StudioLive.Handlers.Discard do
  @moduledoc """
  Discard-draft flow (open/close/confirm). Behaviour-preserving extraction of
  the StudioLive handler bodies.
  """
  use Gettext, backend: BarkparkWeb.Gettext

  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView

  alias Barkpark.Content
  alias Barkpark.Content.DraftId
  alias BarkparkWeb.Studio.StudioLive.Handlers.{Fields, Lifecycle}
  alias BarkparkWeb.Studio.StudioLive.Shared
  alias BarkparkWeb.Studio.StudioLive.Shared.Paper

  def discard_draft(socket) do
    doc = socket.assigns[:editor_doc]
    is_draft = socket.assigns[:editor_is_draft] == true
    has_published = socket.assigns[:editor_has_published] == true

    if doc && is_draft && has_published do
      {:noreply, assign(socket, show_discard: true)}
    else
      {:noreply, socket}
    end
  end

  def close_discard(socket) do
    {:noreply, assign(socket, show_discard: false)}
  end

  def confirm_discard(socket) do
    doc = socket.assigns[:editor_doc]
    type = socket.assigns[:editor_type]
    is_draft = socket.assigns[:editor_is_draft] == true
    has_published = socket.assigns[:editor_has_published] == true

    if doc && type && is_draft && has_published do
      pub_id = Content.published_id(doc.doc_id)

      case discard(socket, pub_id, type) do
        {:ok, _} ->
          base = Enum.take(socket.assigns.nav_path, length(socket.assigns.nav_path) - 1)
          new_path = base ++ [pub_id]

          {:noreply,
           socket
           |> assign(show_discard: false)
           |> put_flash(:info, gettext("Draft discarded"))
           |> Paper.push_published_blocks(pub_id, type)
           |> push_patch(to: Shared.studio_path(socket, new_path, socket.assigns.dataset))}

        {:error, {:rev_mismatch, _}} ->
          {:noreply, socket} = Fields.reload_remote_doc(assign(socket, show_discard: false))

          {:noreply,
           put_flash(
             socket,
             :error,
             gettext("The document changed since you loaded it — reload and retry.")
           )}

        {:error, _} ->
          {:noreply,
           socket
           |> assign(show_discard: false)
           |> put_flash(:error, gettext("Failed to discard draft"))}
      end
    else
      {:noreply, assign(socket, show_discard: false)}
    end
  end

  # Fenced on the draft this page shows: a newer one (a save this page never
  # heard) is kept, and the page reads it (task-1c2abacebe9e2402). The page
  # shows the newest draft this tab has seen (`Lifecycle.base_doc/1`): its own
  # last save, or another editor's frame it took in, with the frame's rev. A
  # shown version with no draft rev deletes nothing: it is refused as a newer
  # draft is, and the page reads the store.
  #
  # Under the banner the form kept A's edits over a frame it took in, so the
  # frame's words are not on the screen (task-de64c0aaa54ed835): the draft
  # shown is the one A's form was drawn from, this tab's own row.
  defp discard(socket, pub_id, type) do
    case shown_doc(socket) do
      %{doc_id: id, rev: rev} when is_binary(rev) and rev != "" ->
        if DraftId.draft?(id),
          do:
            Content.discard_draft(
              pub_id,
              type,
              socket.assigns.dataset,
              [expected_rev: rev] ++ Shared.hook_opts(socket)
            ),
          else: {:error, {:rev_mismatch, :not_a_draft}}

      _ ->
        {:error, {:rev_mismatch, :no_rev}}
    end
  end

  defp shown_doc(%{assigns: %{doc_conflict: true, editor_doc: own}}), do: own
  defp shown_doc(socket), do: Lifecycle.base_doc(socket)
end
