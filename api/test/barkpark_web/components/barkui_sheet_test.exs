defmodule BarkparkWeb.Components.BarkuiSheetTest do
  use ExUnit.Case, async: true

  @design_dir Path.expand("../../../../design", __DIR__)

  # The Elixir gate dispatches both api/** and design/** changes to this suite.
  test "BarkUI sheet names and values match the design" do
    run_suite("theme-emit.test.mjs")
  end

  @tag skip: is_nil(System.get_env("CI")) && "runs in CI with headless Chrome"
  @tag timeout: 240_000
  test "BarkUI schemes and surfaces nest in the browser" do
    run_suite("barkui-scheme-runtime.test.mjs")
  end

  defp run_suite(file) do
    node = System.find_executable("node") || flunk("Node is required to run #{file}")

    {output, status} =
      System.cmd(node, ["--test", "--test-reporter=tap", file],
        cd: @design_dir,
        stderr_to_stdout: true
      )

    assert status == 0, "#{file} failed (exit #{status}):\n#{output}"

    # Node can report a file with zero registered tests as one pass.
    assert output =~ ~r/^# pass (?:[2-9]|[1-9]\d+)$/m and output =~ ~r/^# skipped 0$/m,
           "#{file} must run at least two tests with no skips:\n#{output}"
  end
end
