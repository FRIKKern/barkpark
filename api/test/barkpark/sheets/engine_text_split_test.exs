defmodule Barkpark.Plugins.Sheets.EngineTextSplitTest do
  @moduledoc """
  TEXTBEFORE, TEXTAFTER and TEXTSPLIT through `Engine.recompute/1`: Excel's
  instance, match-mode, match-end and if-not-found rules, and TEXTSPLIT's spill.
  """
  use ExUnit.Case, async: true

  doctest Barkpark.Plugins.Sheets.TextSplit

  alias Barkpark.Plugins.Sheets.Engine

  defp run(cells) do
    %{"tabs" => [%{"name" => "T", "cells" => cells}]}
    |> Engine.recompute()
    |> get_in(["tabs", Access.at(0), "cells"])
  end

  defp eval!(formula, cells \\ %{}), do: run(Map.put(cells, "Z99", %{"f" => formula}))["Z99"]["v"]

  describe "TEXTBEFORE / TEXTAFTER" do
    test "instance_num counts from the start, or from the end when negative" do
      assert eval!(~s|TEXTBEFORE("a-b-c", "-", 2)|) == "a-b"
      assert eval!(~s|TEXTAFTER("a-b-c", "-", -1)|) == "c"
      assert eval!(~s|TEXTBEFORE("a-b-c", "-")|) == "a"
      assert eval!(~s|TEXTAFTER("a-b-c", "-")|) == "b-c"
      assert eval!(~s|TEXTBEFORE("a-b-c", "-", -1)|) == "a-b"
    end

    test "a missing delimiter is #N/A, or if_not_found when given" do
      assert eval!(~s|TEXTBEFORE("abc", "-")|) == "#N/A"
      assert eval!(~s|TEXTAFTER("a-b", "-", 2)|) == "#N/A"
      assert eval!(~s|TEXTAFTER("abc", "-", 1, 0, 0, "none")|) == "none"
    end

    test "match_mode 1 ignores case; 0 does not" do
      assert eval!(~s|TEXTAFTER("aXb", "x")|) == "#N/A"
      assert eval!(~s|TEXTAFTER("aXb", "x", 1, 1)|) == "b"
      assert eval!(~s|TEXTAFTER("aXb", "x", 1, 2)|) == "#VALUE!"
    end

    test "match_end treats the end of the text as a delimiter" do
      assert eval!(~s|TEXTBEFORE("a-b", "-", 2)|) == "#N/A"
      assert eval!(~s|TEXTBEFORE("a-b", "-", 2, 0, 1)|) == "a-b"
    end

    test "instance_num 0, or past the text's length, is #VALUE!" do
      assert eval!(~s|TEXTBEFORE("a-b", "-", 0)|) == "#VALUE!"
      assert eval!(~s|TEXTBEFORE("a-b", "-", 4)|) == "#VALUE!"
    end

    test "reads its text from a cell and propagates an error" do
      assert eval!("TEXTAFTER(A1, \"@\")", %{"A1" => %{"v" => "ann@example.org"}}) ==
               "example.org"

      assert eval!("TEXTBEFORE(1/0, \"-\")") == "#DIV/0!"
    end
  end

  describe "TEXTSPLIT" do
    test "splits by column and row delimiters and spills 2x2" do
      out = run(%{"A1" => %{"f" => ~s|=TEXTSPLIT("a,b;c,d", ",", ";")|}})

      assert Enum.map(~w(A1 B1 A2 B2), &out[&1]["v"]) == ~w(a b c d)
      assert out["A1"]["spill_dims"] == [2, 2]
    end

    test "=TEXTSPLIT(A1, \",\") spills across cells" do
      out = run(%{"A1" => %{"v" => "x,y,z"}, "A2" => %{"f" => ~s|=TEXTSPLIT(A1, ",")|}})

      assert Enum.map(~w(A2 B2 C2), &out[&1]["v"]) == ~w(x y z)
      refute Map.has_key?(out["A2"], "stale")
    end

    test "short rows pad with #N/A, or pad_with" do
      out = run(%{"A1" => %{"f" => ~s|=TEXTSPLIT("a,b;c", ",", ";")|}})
      assert out["B2"]["v"] == "#N/A"

      out = run(%{"A1" => %{"f" => ~s|=TEXTSPLIT("a,b;c", ",", ";", FALSE, 0, "-")|}})
      assert out["B2"]["v"] == "-"
    end

    test "ignore_empty drops empty parts" do
      assert run(%{"A1" => %{"f" => ~s|=TEXTSPLIT("a,,b", ",")|}})["A1"]["spill_dims"] == [1, 3]

      out = run(%{"A1" => %{"f" => ~s|=TEXTSPLIT("a,,b", ",", ";", TRUE)|}})
      assert out["A1"]["spill_dims"] == [1, 2]
      assert out["B1"]["v"] == "b"
    end

    test "a blocked spill is #SPILL!" do
      out = run(%{"A1" => %{"f" => ~s|=TEXTSPLIT("a,b", ",")|}, "B1" => %{"v" => 9}})

      assert out["A1"]["v"] == "#SPILL!"
      assert out["B1"] == %{"v" => 9}
    end

    test "a stale import flips live once the engine knows the name" do
      cells = run(%{"A1" => %{"f" => ~s|=TEXTSPLIT("p q", " ")|, "v" => "p", "stale" => true}})

      refute Map.has_key?(cells["A1"], "stale")
      assert cells["B1"]["v"] == "q"
    end
  end

  test "all three are in function_names/0 and function_specs/0" do
    specs = Map.new(Engine.function_specs(), &{&1.name, &1})

    for n <- ~w(TEXTBEFORE TEXTAFTER TEXTSPLIT) do
      assert n in Engine.function_names()
      assert %{args: [%{name: "text", optional: false} | _], doc: doc} = specs[n]
      assert String.ends_with?(doc, ".")
    end
  end
end
