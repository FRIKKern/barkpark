defmodule Barkpark.Plugins.Sheets.WeekTest do
  @moduledoc """
  WEEKDAY and WEEKNUM return types 11..17, and ISOWEEKNUM, driven through the
  formula engine. The expected numbers follow Excel's return-type tables.
  """
  use ExUnit.Case, async: true

  doctest Barkpark.Plugins.Sheets.Week

  alias Barkpark.Plugins.Sheets.Engine

  defp eval!(formula) do
    %{"tabs" => [%{"name" => "T", "cells" => %{"Z99" => %{"f" => formula}}}]}
    |> Engine.recompute()
    |> get_in(["tabs", Access.at(0), "cells", "Z99", "v"])
  end

  # 2026-06-12 is a Friday, 2026-06-14 a Sunday.
  @fri "DATE(2026,6,12)"
  @sun "DATE(2026,6,14)"

  describe "WEEKDAY types 11..17" do
    test "count 1..7 from Monday (11) through Sunday (17)" do
      for {type, fri, sun} <- [
            {11, 5, 7},
            {12, 4, 6},
            {13, 3, 5},
            {14, 2, 4},
            {15, 1, 3},
            {16, 7, 2},
            {17, 6, 1}
          ] do
        assert eval!("WEEKDAY(#{@fri},#{type})") == fri, "type #{type} on a Friday"
        assert eval!("WEEKDAY(#{@sun},#{type})") == sun, "type #{type} on a Sunday"
      end
    end

    test "WEEKDAY(DATE(2026,12,4),16) is 7: a Friday, counted from Saturday" do
      assert eval!("WEEKDAY(DATE(2026,12,4),16)") == 7
    end

    test "11 matches 2 and 17 matches 1; a fractional type truncates" do
      assert eval!("WEEKDAY(#{@fri},11)") == eval!("WEEKDAY(#{@fri},2)")
      assert eval!("WEEKDAY(#{@sun},17)") == eval!("WEEKDAY(#{@sun},1)")
      assert eval!("WEEKDAY(#{@fri},16.9)") == 7
    end

    test "types outside 1..3 and 11..17 are #NUM!" do
      for type <- [0, 4, 10, 18, 21] do
        assert eval!("WEEKDAY(#{@fri},#{type})") == "#NUM!", "type #{type}"
      end
    end
  end

  describe "WEEKNUM types 11..17" do
    test "11 equals 2 and 17 equals 1 across a year" do
      for {m, day} <- [{1, 1}, {1, 4}, {1, 5}, {3, 1}, {7, 1}, {10, 27}, {12, 31}] do
        d = "DATE(2026,#{m},#{day})"
        assert eval!("WEEKNUM(#{d},11)") == eval!("WEEKNUM(#{d},2)"), d
        assert eval!("WEEKNUM(#{d},17)") == eval!("WEEKNUM(#{d},1)"), d
        assert is_integer(eval!("WEEKNUM(#{d},11)")), d
      end
    end

    # 2026-01-01 is a Thursday, so week 2 starts on the first start day after it.
    test "week 2 starts on the type's start day" do
      for {type, last_of_week1, first_of_week2} <- [
            {12, 5, 6},
            {13, 6, 7},
            {14, 7, 8},
            {15, 1, 2},
            {16, 2, 3}
          ] do
        assert eval!("WEEKNUM(DATE(2026,1,#{last_of_week1}),#{type})") == 1, "type #{type}"
        assert eval!("WEEKNUM(DATE(2026,1,#{first_of_week2}),#{type})") == 2, "type #{type}"
      end
    end

    test "type 18 is #NUM!" do
      assert eval!("WEEKNUM(DATE(2026,1,1),18)") == "#NUM!"
    end
  end

  describe "ISOWEEKNUM" do
    test "is WEEKNUM type 21" do
      assert eval!("ISOWEEKNUM(DATE(2027,1,1))") == 53
      assert eval!("ISOWEEKNUM(DATE(2026,1,1))") == 1
      assert eval!("ISOWEEKNUM(DATE(2026,12,4))") == eval!("WEEKNUM(DATE(2026,12,4),21)")
    end

    test "a non-date is #VALUE!" do
      assert eval!("ISOWEEKNUM(7)") == "#VALUE!"
    end

    test "is a known function with a spec" do
      assert "ISOWEEKNUM" in Engine.function_names()
      spec = Enum.find(Engine.function_specs(), &(&1.name == "ISOWEEKNUM"))
      assert [%{name: "date", optional: false}] = spec.args
    end
  end
end
