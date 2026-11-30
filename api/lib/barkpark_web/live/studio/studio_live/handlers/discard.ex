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

      opts = shown_rev(socket) ++ Shared.hook_opts(socket)

      case Content.discard_draft(pub_id, type, socket.assigns.dataset, opts) do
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
  # last save, or another editor's frame it took in.
  defp shown_rev(socket) do
    case Lifecycle.base_doc(socket) do
      %{doc_id: id, rev: rev} when is_binary(rev) ->
        if DraftId.draft?(id), do: [expected_rev: rev], else: []

      _ ->
        []
    end
  end
end
