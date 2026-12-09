defmodule BarkparkWeb.Studio.Desk.InspectLookTest do
  @moduledoc """
  LOOKS C3 (audit screen 10): the desk's Inspect dialog is the TanStack
  Studio's card (barkpark-studio `app/src/styles.css` `.dialog.inspect`,
  `.inspect-tabs`, `.inspect-body`, `.json-tree`, `--syntax-*`): radius 6,
  no border, the popover shadow, the title in italics, pill tabs, the body
  in a monospace with the syntax colours light and dark, and no green focus
  ring. Pure: renders the stylesheet to a string.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]

  alias BarkparkWeb.Studio.Desk.Style

  @css Style.sheet(%{}) |> rendered_to_string()

  defp rule(selector) do
    case Regex.run(~r/(?:^|[}\s])#{Regex.escape(selector)}\s*\{([^}]*)\}/, @css) do
      [_, body] -> body
      nil -> flunk("no rule for #{selector} in the desk stylesheet")
    end
  end

  test "the card has a raised surface, a visible border and knit corners" do
    card = rule(".dk .dk-inspect")

    for want <- [
          "border: 1px solid var(--bark-raised-input)",
          "corner-shape: var(--bark-knit)",
          "background: var(--bark-raised-background)"
        ],
        do: assert(card =~ want)

    assert rule(".dk .dk-inspect-head h2 em") =~ "font-style: italic"
  end

  # Final re-shoot, tell 3: TanStack's `.inspect-backdrop` dims the doc
  # pane's form only, the card 12 px in and stretched across, centred while
  # short (`place-items: center stretch`), and the whole window below 600 px.
  test "Inspect is TanStack's layer over the edit pane's form, not the page's backdrop" do
    refute @css =~ ".dk-inspect::backdrop"

    layer = rule(".dk .dk-inspect-layer")

    for want <- [
          "position: absolute",
          "position-anchor: --dk-edit-body",
          "top: anchor(top)",
          "right: anchor(right)",
          "bottom: anchor(bottom)",
          "left: anchor(left)",
          "place-items: center stretch",
          "padding: 12px",
          "background: color-mix(in srgb, var(--bark-base-background) 65%, transparent)"
        ],
        do: assert(layer =~ want, "the layer has #{want}")

    # The form is the anchor and stays unpositioned: the Studio's own
    # dialogs in it mean the page (see Style's moduledoc).
    body = rule(".dk .dk-edit-body")
    assert body =~ "anchor-name: --dk-edit-body"
    refute body =~ "position"

    assert rule(".dk .dk-inspect-layer:not(:has(> dialog[open]))") =~ "display: none"

    assert @css =~
             ~r/@media \(max-width: 599px\) \{ \.dk \.dk-inspect-layer \{ position: fixed; inset: 0; \} \}/

    card = rule(".dk .dk-inspect")

    for want <- ["position: static", "margin: 0", "width: auto", "max-height: 100%"],
        do: assert(card =~ want)
  end

  # Anchor positioning is in Chrome 125+, Safari 26+ and Firefox 147+, not
  # in older Safari or Firefox ESR 140. There the card is today's: centred on
  # the page over a dimmed window, never left unplaced.
  test "with no anchor positioning, Inspect is the page-centred card" do
    [_, block] =
      Regex.run(~r/@supports not \(anchor-name: --x\) \{(.*?\})\s*\}/s, @css) ||
        flunk("no @supports not (anchor-name) fallback for Inspect")

    [_, layer] = Regex.run(~r/\.dk \.dk-inspect-layer \{([^}]*)\}/, block)
    for want <- ["position: fixed", "inset: 0", "place-items: center"], do: assert(layer =~ want)

    [_, card] = Regex.run(~r/\.dk \.dk-inspect \{([^}]*)\}/, block)
    assert card =~ "width: min(774px, calc(100vw - 32px))"
    assert card =~ "max-height: calc(100vh - 64px)"
  end

  test "the tabs keep their spacing and use the BarkUI selected fill" do
    tab = rule(~s(.dk .dk-inspect-tabs [role="tab"]))
    assert tab =~ "padding: 3px 8px"
    assert tab =~ "corner-shape: var(--bark-knit)"
    assert tab =~ "font-weight: 500"

    assert rule(~s(.dk .dk-inspect-tabs [role="tab"][aria-selected="true"])) =~
             "background: var(--bark-base-selected); color: var(--bark-base-foreground);"
  end

  test "the tree uses monospace and BarkUI syntax colours" do
    assert rule(".dk .dk-inspect-body") =~
             "font-family: ui-monospace, SFMono-Regular, Menlo, monospace"

    assert rule(".dk .dk-inspect-key") =~ "margin-right: 1ch; color: var(--bark-base-info-text)"

    assert rule(~s(.dk .dk-inspect-value[data-type="string"])) =~
             "color: var(--bark-base-success-text)"

    assert rule(".dk .dk-inspect-count, .dk .dk-inspect-value") =~
             "color: var(--bark-base-warning-text)"

    assert rule(".dk .dk-inspect-tree details[open] > summary::before") =~ ~s(content: "▾")
  end

  test "Inspect inherits the shared keyboard focus ring" do
    assert @css =~ "outline: var(--bark-desk-focus-width) solid var(--bark-desk-focus-ink);"
    assert @css =~ "outline-offset: var(--bark-desk-focus-offset);"
  end

  test "the search box is TanStack's: the UI font at 15/23, a ringed input, the magnifier inside" do
    assert rule(".dk .dk-inspect-search") =~ "font: 15px/23px 'Inter Variable', Inter"
    assert rule(".dk .dk-inspect-search > svg") =~ "left: 6px"
    input = rule(".dk .dk-inspect-search-input")
    assert input =~ "padding: 6px 12px 6px 35px"
    assert input =~ "box-shadow: inset 0 0 0 1px var(--bark-base-input)"
    assert rule(".dk .dk-inspect-search-input:focus") =~ "var(--bark-base-ring-border)"
    assert rule(".dk .dk-inspect-tree li[hidden]") =~ "display: none"
  end
end
