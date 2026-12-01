defmodule BarkparkWeb.Studio.ArrayReadOnlyChipsStyleTest do
  @moduledoc """
  An arrayOf whose `of` names no type draws its items as read-only chips
  (`ArrayField`, `.bp-array-read-only-items` with `.tag` spans). The desk
  styles them under `.dk`; the old Studio needs its own rule, else the chips
  run together ('alpha' 'beta' reads 'alphabeta') and long JSON items clip.
  """
  use ExUnit.Case, async: true

  @root Path.expand("../../../../lib/barkpark_web/layouts/root.html.heex", __DIR__)

  defp rule(css, selector) do
    pattern = ~r/(?:^|\})\s*#{Regex.escape(selector)}\s*\{([^}]*)\}/m

    case Regex.run(pattern, css) do
      [_, body] -> body
      nil -> nil
    end
  end

  test "old Studio styles read-only array chips" do
    css = File.read!(@root)

    list = rule(css, ".bp-array-read-only-items")
    assert list, "root.html.heex has no unscoped .bp-array-read-only-items rule"
    assert list =~ ~r/display:\s*flex/
    assert list =~ ~r/flex-wrap:\s*wrap/
    assert list =~ ~r/gap:\s*\S/

    chip = rule(css, ".bp-array-read-only-items .tag")
    assert chip, "root.html.heex has no unscoped .bp-array-read-only-items .tag rule"
    assert chip =~ ~r/overflow-wrap:\s*anywhere/
    refute chip =~ ~r/#[0-9a-fA-F]{3,8}\b|hsl\(\s*\d/, "chip colours come from theme tokens"
  end
end
