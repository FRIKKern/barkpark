defmodule BarkparkWeb.BarkparkMark do
  @moduledoc """
  The Barkpark mark: the sitting spitz with its tongue out (the look6 marks,
  `mark-barkpark`, the owner's pick of 2026-12-02). One chart of 16 by 16
  square stitches, drawn at a whole number of px a stitch: 16 px is one px a
  stitch, 32 px is two. The dog is ink (`currentColor`, so the page's
  foreground paints it). The one stitch of colour is the tongue, hanging below
  the jaw at cell (13,6), in the same warm rose in light and dark.

  It replaces the evergreen tree glyph on the login, MFA and reset pages and
  the "B" square in Studio. Barkpark Cloud draws the same chart inline in
  `cloud/priv/static/index.html` and `app.js`.
  """
  use Phoenix.Component

  # The dog's ink stitches, one rect per run of a row (viewBox 0 0 16 16).
  @ink "M9 0h1v1h-1zM11 0h1v1h-1zM9 1h3v1h-3zM8 2h5v1h-5zM8 3h2v1h-2zM11 3h3v1h-3zM8 4h7v1h-7zM8 5h6v1h-6zM7 6h5v1h-5zM2 7h3v1h-3zM6 7h6v1h-6zM1 8h1v1h-1zM5 8h7v1h-7zM1 9h1v1h-1zM4 9h8v1h-8zM2 10h10v1h-10zM2 11h10v1h-10zM2 12h7v1h-7zM10 12h2v1h-2zM2 13h7v1h-7zM10 13h2v1h-2zM2 14h7v1h-7zM10 14h2v1h-2zM1 15h8v1h-8zM10 15h3v1h-3z"

  # The tongue: one stitch at (13,6).
  @tongue "M13 6h1v1h-1z"

  # The mark's own colour (look6 Marks.tongue). It is the same in light and dark
  # and is not a theme token: the tongue is the one stitch of colour on an ink
  # mark, and no skin changes it.
  # lit-allow-next-line: the mark's tongue, its own colour in every skin and mode
  @tongue_fill "#e5577a"

  @doc """
  The mark as an inline SVG. `size` is the px it is drawn at and must be a
  multiple of 16, so every stitch is whole px.
  """
  attr(:size, :integer, default: 16)
  attr(:class, :string, default: nil)
  attr(:rest, :global)

  def dog(assigns) do
    if rem(assigns.size, 16) != 0 or assigns.size < 16 do
      raise ArgumentError, "the mark is drawn at a multiple of 16 px, got #{assigns.size}"
    end

    assigns = assign(assigns, ink: @ink, tongue: @tongue, tongue_fill: @tongue_fill)

    ~H"""
    <svg
      class={@class}
      viewBox="0 0 16 16"
      width={@size}
      height={@size}
      shape-rendering="crispEdges"
      aria-hidden="true"
      data-mark="barkpark-dog"
      {@rest}
    >
      <path fill="currentColor" d={@ink} />
      <path fill={@tongue_fill} d={@tongue} data-mark-tongue />
    </svg>
    """
  end
end
