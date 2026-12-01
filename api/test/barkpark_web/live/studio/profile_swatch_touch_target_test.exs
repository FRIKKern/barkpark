defmodule BarkparkWeb.Studio.ProfileSwatchTouchTargetTest do
  @moduledoc """
  The presence profile dialog's colour swatches were 28 px buttons on a
  touch phone; every other desk touch control is 44 px. Under a coarse
  pointer each swatch's label is now a 44 by 44 px hit area with the dot
  centred in it, and the row still wraps.

  ExUnit has no layout engine, so this reads the root layout's CSS and pins
  the declarations.
  """
  use ExUnit.Case, async: true

  @layout Path.expand("../../../../lib/barkpark_web/layouts/root.html.heex", __DIR__)

  setup_all do
    %{css: File.read!(@layout)}
  end

  test "coarse pointer swatch hit area is 44px", %{css: css} do
    pattern = ~r/@media \(pointer: coarse\) \{\s*\.profile-color-option \{([^}]*)\}/

    decls =
      case Regex.run(pattern, css) do
        [_, body] -> body
        nil -> flunk("no (pointer: coarse) rule for .profile-color-option in root.html.heex")
      end

    assert decls =~ ~r/(^|;)\s*min-width:\s*44px\s*(;|$)/, decls
    assert decls =~ ~r/(^|;)\s*min-height:\s*44px\s*(;|$)/, decls
    assert decls =~ ~r/(^|;)\s*align-items:\s*center\s*(;|$)/, decls
    assert decls =~ ~r/(^|;)\s*justify-content:\s*center\s*(;|$)/, decls
  end

  test "the swatch row still wraps, so a 360px screen has no sideways scroll", %{css: css} do
    assert css =~ ~r/\.profile-colors \{[^}]*flex-wrap:\s*wrap/
  end
end
