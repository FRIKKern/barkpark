defmodule BarkparkWeb.Studio.DeskDarkSurfacesTest do
  @moduledoc "Desk containers use the same BarkUI surface as their edit pane."
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]

  defp sheet, do: rendered_to_string(BarkparkWeb.Studio.Desk.DocStyle.sheet(%{}))

  test "boxed fields, array rows and selected references take the Desk base surface" do
    rule =
      Regex.run(~r/([^{}]*fieldset\.bp-field-array[^{}]*)\{([^}]*)\}/, sheet(),
        capture: :all_but_first
      )

    assert [selectors, body] = rule
    assert body =~ "background: var(--bark-base-background);"

    parts = selectors |> String.split(",") |> Enum.map(&String.trim/1)

    assert parts == [
             ~s(.dk .dk-edit fieldset.bp-field-array),
             ~s(.dk .dk-edit .bp-field-composite),
             ~s(.dk .dk-edit .bp-field-codelist),
             ~s(.dk .dk-edit .bp-field-localized),
             ~s(.dk .dk-edit .bp-array-row),
             ~s(.dk .dk-edit .ref-selected)
           ]
  end
end
