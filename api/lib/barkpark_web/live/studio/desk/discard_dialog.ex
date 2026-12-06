defmodule BarkparkWeb.Studio.Desk.DiscardDialog do
  @moduledoc """
  The desk's discard dialog, the TanStack Studio's (`DocumentPane.tsx`, the
  `discarding` `ConfirmDialog`, J04): "Discard changes?", "Are you sure you
  want to discard all changes since last published?", and a "Discard
  changes" button. The menu item that opens it says "Discard changes" too
  (`DocMenu`), as Sanity's; the old Studio's toolbar keeps "Discard draft".

  The Studio's discard handler opens it (`discard-draft`,
  `Handlers.Discard`) and its buttons send the Studio's own events. Nothing
  here discards, reads or writes:

    * Cancel, Escape, the close button: `close-discard`.
    * "Discard changes": `confirm-discard`. The published version is kept;
      the handler's own guards (a draft over a published document, the rev
      the page shows) still decide.

  The desk keeps the old Studio's dialog out of its page (`EditorHost.pane/2`).
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  alias BarkparkWeb.Studio.Desk.DocDialog
  alias Phoenix.LiveView.JS

  attr :id, :string, required: true

  attr :return_to, :string,
    default: nil,
    doc: "the id of the pane's \"Show document actions\" button"

  @doc "The dialog, open."
  def dialog(assigns) do
    ~H"""
    <DocDialog.frame id={@id} name="discard" title={gettext("Discard changes?")} close="close-discard">
      <p>{gettext("Are you sure you want to discard all changes since last published?")}</p>
      <:actions>
        <button type="button" class="dk-dialog-btn btn" phx-click="close-discard" data-modal-focus>
          {gettext("Cancel")}
        </button>
        <button
          type="button"
          class="dk-dialog-btn btn danger"
          phx-click={confirm(@return_to)}
          data-desk-confirm="discard"
          data-test-id="confirm-discard"
        >
          {gettext("Discard changes")}
        </button>
      </:actions>
    </DocDialog.frame>
    """
  end

  # The Studio's `confirm-discard`, and the focus back to the pane's
  # document actions: the menu item that opened the dialog is gone once the
  # draft is.
  defp confirm(nil), do: "confirm-discard"

  defp confirm(return_to),
    do: JS.push("confirm-discard") |> JS.focus(to: ~s([id="#{return_to}"]))
end
