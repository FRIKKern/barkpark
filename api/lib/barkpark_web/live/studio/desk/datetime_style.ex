defmodule BarkparkWeb.Studio.Desk.DatetimeStyle do
  @moduledoc """
  The look of a date-time field in the desk's form (`DeskDatetime`), the
  TanStack Studio's (barkpark-studio `app/src/styles.css`: `.datetime`), in
  the desk's own colour tokens, so it follows light and dark.

    * The text box fills the field's width.
    * A box that does not read as a date is tinted, and the alert under it is
      in the danger ink.
    * On a touch screen (`pointer: coarse`) the box is at least 44 px tall.

  `DocStyle.sheet/1` draws these rules with the rest of the edit pane's.
  """

  @doc "The rules, for the edit pane's sheet."
  @spec css() :: String.t()
  def css do
    """
    .dk .dk-edit .datetime { position: relative; }
    .dk .dk-edit .datetime-box { position: relative; }
    .dk .dk-edit .datetime-box .form-input { width: 100%; box-sizing: border-box; }
    .dk .dk-edit .datetime[data-invalid] .form-input { background: var(--dk-diff-bg); }
    .dk .dk-edit .datetime .field-error { margin: 6px 0 0; font-size: 13px; line-height: 19px; color: var(--dk-danger-text); }
    @media (pointer: coarse) {
      .dk .dk-edit .datetime-box .form-input { min-height: 44px; }
    }
    """
  end
end
