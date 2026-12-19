defmodule BarkparkWeb.PressAnswer do
  @moduledoc """
  The press answer (`Hooks.PressAnswer` in root.html.heex) run for real, in
  node, over a LiveViewTest render — no browser.

  `notice/3` cuts the hook's object out of the layout, builds a stub DOM from
  the rendered page plus the layout's `#bp-press-answer` region, mounts the
  hook on `#studio-bar`, clicks one element and returns the region's text
  before and after. The stub is `press_answer_harness.mjs`; a selector it
  cannot read throws, so the test fails rather than matching nothing.

  Node is a hard dependency of this job (see `SheetGrid.JsHarnessTest`), so a
  missing node fails.
  """

  import ExUnit.Assertions, only: [flunk: 1]

  @root Path.expand("../../lib/barkpark_web/layouts/root.html.heex", __DIR__)
  @harness Path.expand("press_answer_harness.mjs", __DIR__)

  @doc """
  Clicks the element `target` names in `html` (a list of selectors, each
  looked for inside the last) with the page at `location`, and returns
  `%{"before" => text, "after" => text}` for `#bp-press-answer`.
  """
  def notice(html, location, target) when is_list(target) do
    node = System.find_executable("node") || flunk("node is required for this test")

    layout = File.read!(@root)
    [_, rest] = String.split(layout, "\n    Hooks.PressAnswer = ", parts: 2)
    [hook, _] = String.split(rest, "\n    };\n", parts: 2)

    # The answer region is the layout's, a sibling after the LiveView root.
    [region] = Regex.run(~r/<div\s+id="bp-press-answer"[^>]*><\/div>/, layout)

    tree =
      (html <> region) |> LazyHTML.from_fragment() |> LazyHTML.to_tree() |> Enum.map(&js_node/1)

    dir = Path.join(System.tmp_dir!(), "press-answer-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    try do
      File.write!(Path.join(dir, "hook.js"), hook <> "\n    }")

      File.write!(
        Path.join(dir, "in.json"),
        Jason.encode!(%{tree: tree, location: location, target: target})
      )

      case System.cmd(node, [@harness, dir], stderr_to_stdout: true) do
        {out, 0} -> Jason.decode!(out)
        {out, code} -> flunk("press answer harness exited #{code}:\n#{out}")
      end
    after
      File.rm_rf(dir)
    end
  end

  defp js_node({tag, attrs, children}),
    do: %{t: tag, a: Map.new(attrs), c: Enum.map(children, &js_node/1)}

  defp js_node({:comment, _}), do: ""
  defp js_node(text) when is_binary(text), do: text
end
