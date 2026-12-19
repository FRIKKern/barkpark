defmodule Barkpark.PortableDoc.SharedCasesCopyTest do
  @moduledoc """
  Cases shared with portable-doc enter this repo only through
  `scripts/copy-portable-doc-cases.mjs`, which records the portable-doc commit
  and every file's blob id in the set's SOURCE. This runs its `check` over the
  copies in the repo and its own test (a synthetic portable-doc: write, a
  tampered copy, an extra file, a moved commit, an empty SOURCE), so the
  required Elixir gate fails when a copy drifts from its recorded commit.
  """
  use ExUnit.Case, async: true

  @root Path.expand("../../../..", __DIR__)
  @script_rel "scripts/copy-portable-doc-cases.mjs"
  @script_test_rel "scripts/copy-portable-doc-cases.test.mjs"

  setup_all do
    node = System.find_executable("node") || flunk("node is required for this test")
    {:ok, node: node}
  end

  test "every shared set matches the blobs its SOURCE recorded", %{node: node} do
    {out, rc} = System.cmd(node, [@script_rel, "check"], cd: @root, stderr_to_stdout: true)
    assert rc == 0, "`node #{@script_rel} check` exited #{rc}:\n#{out}"
    assert out =~ ~r/^[1-9]\d* shared set\(s\) match their SOURCE/m, out
  end

  test "the copy script's own test passes, and has tests to pass", %{node: node} do
    {out, rc} =
      System.cmd(node, ["--test", "--test-reporter=tap", @script_test_rel],
        cd: @root,
        stderr_to_stdout: true
      )

    assert rc == 0, "`node --test #{@script_test_rel}` exited #{rc}:\n#{out}"
    [_, pass] = Regex.run(~r/^# pass (\d+)$/m, out) || flunk("no pass count in:\n#{out}")
    assert String.to_integer(pass) >= 5, out
    assert out =~ ~r/^# fail 0$/m, out
    assert out =~ ~r/^# skipped 0$/m, out
  end
end
