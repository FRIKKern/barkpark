defmodule Barkpark.PortableDoc.SharedCasesCopyTest do
  @moduledoc """
  Cases shared with portable-doc enter this repo only through
  `scripts/copy-portable-doc-cases.mjs`, which records the portable-doc commit
  and every file's blob id in the set's SOURCE. This runs its `check` over the
  copies in the repo and its own test, so the required Elixir gate fails when a
  copy drifts from its recorded commit.

  Which check runs depends on `PORTABLE_DOC_DIR`:

    * set: the script checks against that portable-doc checkout. The SOURCE's
      listing must be what the recorded commit holds, so a copy and its SOURCE
      forged together fail. A path that is not a checkout, or a checkout that
      lacks the commit, fails; nothing falls back.
    * unset (CI): the script compares each copy with the blob id its SOURCE
      recorded. That catches a hand edit of a copy, an extra, missing or
      symlinked file, and a SOURCE not in the script's own words, with no
      network. It cannot catch a copy and its SOURCE forged together, because
      any digest kept in this repo is recomputed by the same edit; the
      script's own test proves the checkout check catches that.

  Nothing here fetches: `mix test` never needs the network.
  """
  use ExUnit.Case, async: true

  @root Path.expand("../../../..", __DIR__)
  @script_rel "scripts/copy-portable-doc-cases.mjs"
  @script_test_rel "scripts/copy-portable-doc-cases.test.mjs"

  setup_all do
    node = System.find_executable("node") || flunk("node is required for this test")
    {:ok, node: node}
  end

  test "every shared set matches the blobs its SOURCE recorded, and the checkout when there is one",
       %{node: node} do
    {out, rc} = System.cmd(node, [@script_rel, "check"], cd: @root, stderr_to_stdout: true)
    assert rc == 0, "`node #{@script_rel} check` exited #{rc}:\n#{out}"

    case System.get_env("PORTABLE_DOC_DIR") do
      nil ->
        assert out =~ ~r/^[1-9]\d* shared set\(s\) match their SOURCE \(offline: blob ids only/m,
               out

      _dir ->
        assert out =~ ~r/^[1-9]\d* shared set\(s\) match their SOURCE and portable-doc at \//m,
               out
    end
  end

  test "the copy script's own test passes, and has tests to pass", %{node: node} do
    {out, rc} =
      System.cmd(node, ["--test", "--test-reporter=tap", @script_test_rel],
        cd: @root,
        stderr_to_stdout: true
      )

    assert rc == 0, "`node --test #{@script_test_rel}` exited #{rc}:\n#{out}"
    [_, pass] = Regex.run(~r/^# pass (\d+)$/m, out) || flunk("no pass count in:\n#{out}")
    assert String.to_integer(pass) >= 9, out
    assert out =~ ~r/^# fail 0$/m, out
    assert out =~ ~r/^# skipped 0$/m, out
  end
end
