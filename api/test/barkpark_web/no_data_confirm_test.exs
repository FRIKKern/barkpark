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
  """
  use ExUnit.Case, async: true

  @api Path.expand("../..", __DIR__)
  @pattern ~r/data[-_]confirm/

  @how """
  phoenix_html.js is not loaded, so data-confirm does nothing and the button
  acts on one click. Confirm on the server: assign what the first click asks
  for, render the question with a confirm and a Cancel button, and act only
  when the confirm event matches the pending ask (Studio.SettingsLive
  `ask_delete`, Studio.WebhooksLive `ask`, Desk's DocDialog.frame).
  """

  defp sources do
    Barkpark.RawPath.wildcard(Path.join(@api, "lib/**/*.{ex,heex}"))
  end

  defp hits do
    for path <- sources(),
        {line, n} <- path |> Barkpark.RawFile.read!() |> String.split("\n") |> Enum.with_index(1),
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

  test "no data-confirm in lib/" do
    found = Enum.map(hits(), fn {path, n, line} -> "  #{path}:#{n}: #{line}" end)
    assert found == [], "data-confirm found:\n#{Enum.join(found, "\n")}\n\n#{@how}"
  end
end
