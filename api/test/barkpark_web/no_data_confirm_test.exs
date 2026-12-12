defmodule BarkparkWeb.NoDataConfirmTest do
  @moduledoc """
  No page loads `phoenix_html.js`, the only script that reads `data-confirm`.
  LiveView's own JS ignores it, so a button with `data-confirm` acts on the
  first click and the question is never shown.

  This guard reds on any `data-confirm` or `data_confirm` under `lib/` in an
  `.ex` or `.heex` file. Confirm on the server instead: the first click sets
  an assign and shows the question in place of the button, only the confirm
  button acts, and the action is held to what the first click named (see
  `ask_delete` in `Studio.SettingsLive`, `ask` in `Studio.WebhooksLive`, or
  Desk's `DocDialog.frame`).

  `@pending` names the sites still to move. It only shrinks: a listed file
  that no longer has the attribute reds too, so the entry goes in the same
  change that fixes it.
  """
  use ExUnit.Case, async: true

  @api Path.expand("../..", __DIR__)
  @pattern ~r/data[-_]confirm/

  @pending %{
    "lib/barkpark/plugins/tickets/inbox_live.ex" => 1,
    "lib/barkpark_web/components/studio_components/modals.ex" => 1,
    "lib/barkpark_web/live/studio/sheet_grid.ex" => 1
  }

  @how """
  phoenix_html.js is not loaded, so data-confirm does nothing and the button
  acts on one click. Confirm on the server: assign what the first click asks
  for, render the question with a confirm and a Cancel button, and act only
  when the confirm event matches the pending ask (Studio.SettingsLive
  `ask_delete`, Studio.WebhooksLive `ask`, Desk's DocDialog.frame).
  """

  defp sources do
    Path.wildcard(Path.join(@api, "lib/**/*.{ex,heex}"))
  end

  defp hits do
    for path <- sources(),
        {line, n} <- path |> File.read!() |> String.split("\n") |> Enum.with_index(1),
        Regex.match?(@pattern, line),
        do: {Path.relative_to(path, @api), n, String.trim(line)}
  end

  test "the scan reads the app's source (no pass on an empty tree)" do
    files = sources()
    assert length(files) > 500, "expected the lib tree, found #{length(files)} files"
    assert Enum.any?(files, &String.ends_with?(&1, "live/studio/settings_live.ex"))
  end

  test "the pattern catches both spellings" do
    assert Regex.match?(@pattern, ~s(<button data-confirm="Sure?">))
    assert Regex.match?(@pattern, ~s|button(data_confirm: "Sure?")|)
    refute Regex.match?(@pattern, ~s(phx-click="ask_delete"))
  end

  test "no data-confirm in lib/ outside the sites still listed" do
    new =
      hits()
      |> Enum.reject(fn {path, _n, _line} -> Map.has_key?(@pending, path) end)
      |> Enum.map(fn {path, n, line} -> "  #{path}:#{n}: #{line}" end)

    assert new == [], "data-confirm found:\n#{Enum.join(new, "\n")}\n\n#{@how}"
  end

  test "each listed site still has exactly its count (the list only shrinks)" do
    counts = hits() |> Enum.frequencies_by(fn {path, _n, _line} -> path end)

    for {path, want} <- @pending do
      got = Map.get(counts, path, 0)

      assert got == want,
             "#{path}: #{got} data-confirm, listed #{want}. " <>
               if(got < want, do: "Lower or drop its @pending entry.", else: @how)
    end
  end
end
