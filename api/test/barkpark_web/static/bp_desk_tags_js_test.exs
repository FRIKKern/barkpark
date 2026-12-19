defmodule BarkparkWeb.Static.BpDeskTagsJsTest do
  @moduledoc """
  The Enter path of a desk tags field, in the required Elixir gate
  (task-a0c1e397de0a4524, #26959).

  `paper-editor-host-tests/__tags_enter_keys.test.mjs` runs the shipped
  `priv/static/assets/bp-desk-tags.js` in node: Enter adds the trimmed tag as
  one `array_op` `add_tag` push, and the Enter that commits an IME's word
  (`isComposing`, keyCode 229) adds nothing. It needs no npm packages, so this
  case runs it as it is. `desk_tags_field_test.exs` covers the server half;
  until this file, nothing in CI ran the browser half.

  Node is a hard dependency of this job (see `SheetGrid.JsHarnessTest`), so a
  missing node is a failure, not a skip.
  """
  use ExUnit.Case, async: true

  @harness Path.expand(
             "../../../assets/paper-editor-host-tests/__tags_enter_keys.test.mjs",
             __DIR__
           )

  test "Enter adds a tag; an IME's Enter does not (node harness, with its controls)" do
    node = System.find_executable("node") || flunk("node is required for this test")
    assert File.regular?(@harness), "the harness is missing: #{@harness}"

    {out, status} = System.cmd(node, [@harness], stderr_to_stdout: true)

    assert status == 0, "bp-desk-tags.js harness failed:\n" <> out
    assert out =~ "desk tags Enter: all checks passed"
  end
end
