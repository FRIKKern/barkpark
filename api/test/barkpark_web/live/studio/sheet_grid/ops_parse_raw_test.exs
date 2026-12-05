defmodule BarkparkWeb.Studio.SheetGrid.OpsParseRawTest do
  @moduledoc """
  Pure-unit coverage for `BarkparkWeb.Studio.SheetGrid.Ops.parse_raw/1`, the
  coercion every cell entry, paste and CSV import runs. No socket, no DB.
  """
  use ExUnit.Case, async: true

  alias BarkparkWeb.Studio.SheetGrid.Ops

  test "a leading dot is a number" do
    assert Ops.parse_raw(".5") === 0.5
    assert Ops.parse_raw("-.5") === -0.5
    assert Ops.parse_raw("+.25") === 0.25
  end

  test "a trailing dot is a number" do
    assert Ops.parse_raw("5.") === 5.0
    assert Ops.parse_raw("-5.") === -5.0
  end

  test "surrounding spaces do not make a number text" do
    assert Ops.parse_raw(" 42 ") === 42
    assert Ops.parse_raw("\t1.5\n") === 1.5
    assert Ops.parse_raw(" .5 ") === 0.5
  end

  test "plain numbers still parse" do
    assert Ops.parse_raw("42") === 42
    assert Ops.parse_raw("-3") === -3
    assert Ops.parse_raw("1.25") === 1.25
  end

  test "a formula passes through as written" do
    assert Ops.parse_raw("=A1") == "=A1"
    assert Ops.parse_raw("=SUM(A1:A3)") == "=SUM(A1:A3)"
  end

  test "booleans coerce, case-blind and padded" do
    assert Ops.parse_raw("TRUE") === true
    assert Ops.parse_raw("false") === false
    assert Ops.parse_raw(" true ") === true
  end

  test "text stays text, spaces kept" do
    assert Ops.parse_raw("abc") == "abc"
    assert Ops.parse_raw(" abc ") == " abc "
    assert Ops.parse_raw(".") == "."
    assert Ops.parse_raw("-.") == "-."
    assert Ops.parse_raw("1.5.") == "1.5."
    assert Ops.parse_raw("") == ""
    assert Ops.parse_raw("   ") == "   "
  end
end
