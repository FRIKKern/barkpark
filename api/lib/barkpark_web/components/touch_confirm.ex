defmodule BarkparkWeb.Components.TouchConfirm do
  @moduledoc """
  The touch target of a server-side confirm (the question with its confirm
  and Cancel buttons that replaced the browser `confirm()` dialogs). On a
  touch screen (`pointer: coarse`) each button in a group carrying
  `class="bp-touch-confirm"` is at least 44 × 44 px, as the desk's comments
  panel and dialogs do. A mouse keeps the page's own button sizes.

  Render `<TouchConfirm.style />` inside the group: the rule travels with the
  confirm, whatever page or layout draws it. Two groups on one page give two
  identical rules, which is harmless.
  """
  use Phoenix.Component

  @doc "The class a confirm group carries."
  def class, do: "bp-touch-confirm"

  @doc "The `pointer: coarse` rule for `.bp-touch-confirm` buttons."
  def style(assigns) do
    ~H"""
    <style>
      @media (pointer: coarse) { .bp-touch-confirm button { min-width: 44px; min-height: 44px; } }
    </style>
    """
  end
end
