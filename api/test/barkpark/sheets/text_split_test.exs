defmodule Barkpark.Plugins.Sheets.TextSplitTest do
  @moduledoc """
  TEXTBEFORE, TEXTAFTER and TEXTSPLIT through `Engine.recompute/1`, the way a
  sheet runs them: Excel's instance, match-mode and match-end rules, #N/A when
  the delimiter is missing, and TEXTSPLIT's spill.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Plugins.Sheets.Engine

  defp run(cells) do
    %{"tabs" => [%{"name" => "T", "cells" => cells}]}
    |> Engine.recompute()
    |> get_in(["tabs", Access.at(0), "cells"])
  end

  defp eval!(formula), do: run(%{"Z99" => %{"f" => formula}})["Z99"]["v"]

  describe "TEXTBEFORE / TEXTAFTER" do
    test "instance_num picks the nth match; a negative one counts from the end" do
      assert eval!(~s|TEXTBEFORE("a-b-c","-",2)|) == "a-b"
      assert eval!(~s|TEXTAFTER("a-b-c","-",-1)|) == "c"
      assert eval!(~s|TEXTBEFORE("a-b-c","-")|) == "a"
      assert eval!(~s|TEXTAFTER("a-b-c","-")|) == "b-c"
      assert eval!(~s|TEXTBEFORE("a-b-c","-",-1)|) == "a-b"
    end

    test "a missing delimiter is #N/A, or if_not_found" do
      assert eval!(~s|TEXTBEFORE("abc","-")|) == "#N/A"
      assert eval!(~s|TEXTAFTER("a-b","-",3)|) == "#N/A"
      assert eval!(~s|TEXTAFTER("abc","-",1,0,0,"none")|) == "none"
    end

    test "instance_num 0, or past the text's length, is #VALUE!" do
      assert eval!(~s|TEXTBEFORE("a-b","-",0)|) == "#VALUE!"
      assert eval!(~s|TEXTBEFORE("a-b","-",4)|) == "#VALUE!"
    end

    test "match_mode 1 ignores case" do
      assert eval!(~s|TEXTBEFORE("aXbxc","x")|) == "aXb"
      assert eval!(~s|TEXTBEFORE("aXbxc","x",1,1)|) == "a"
    end

    test "match_end counts the end of the text, or its start from the end, as a delimiter" do
      assert eval!(~s|TEXTBEFORE("a-b","-",2,0,1)|) == "a-b"
      assert eval!(~s|TEXTAFTER("a-b","-",-2,0,1)|) == "a-b"
    end

    test "multi-byte text slices on whole characters" do
      assert eval!(~s|TEXTAFTER("æ-ø-å","-",-1)|) == "å"
      assert eval!(~s|TEXTBEFORE("æ-ø-å","-",2)|) == "æ-ø"
    end
  end

  describe "TEXTSPLIT" do
    test "column and row delimiters spill a 2x2 grid" do
      out = run(%{"A1" => %{"f" => ~s|TEXTSPLIT("a,b;c,d",",",";")|}})

      assert Enum.map(~w(A1 B1 A2 B2), &out[&1]["v"]) == ~w(a b c d)
      assert out["A1"]["spill_dims"] == [2, 2]
    end

    test "=TEXTSPLIT(A1,\",\") spills across, and a stale import goes live" do
      out =
        run(%{
          "A1" => %{"v" => "x,y,z"},
          "B1" => %{
            "f" => ~s|TEXTSPLIT(A1,",")|,
            "v" => "x",
            "stale" => true,
            "stale_fn" => "TEXTSPLIT"
          }
        })

      assert Enum.map(~w(B1 C1 D1), &out[&1]["v"]) == ~w(x y z)
      refute Map.has_key?(out["B1"], "stale")
      refute Map.has_key?(out["B1"], "stale_fn")
    end

    test "a short row pads with #N/A, or pad_with" do
      out = run(%{"A1" => %{"f" => ~s|TEXTSPLIT("a,b;c",",",";")|}})
      assert out["B2"]["v"] == "#N/A"

      out = run(%{"A1" => %{"f" => ~s|TEXTSPLIT("a,b;c",",",";",FALSE,0,"-")|}})
      assert out["B2"]["v"] == "-"
    end

    test "an array of delimiters splits on any of them; ignore_empty drops empty pieces" do
      out = run(%{"A1" => %{"f" => ~s|TEXTSPLIT("a,b;c",{",",";"})|}})
      assert Enum.map(~w(A1 B1 C1), &out[&1]["v"]) == ~w(a b c)

      out = run(%{"A1" => %{"f" => ~s|TEXTSPLIT("a,,b",",","",TRUE)|}})
      assert Enum.map(~w(A1 B1), &out[&1]["v"]) == ~w(a b)
      refute Map.has_key?(out, "C1")
    end

    test "a blocked spill is #SPILL!" do
      out = run(%{"A1" => %{"f" => ~s|TEXTSPLIT("a,b",",")|}, "B1" => %{"v" => "in the way"}})

      assert out["A1"]["v"] == "#SPILL!"
      assert out["B1"] == %{"v" => "in the way"}
    end
  end

  test "all three have function specs" do
    names = Enum.map(Engine.function_specs(), & &1.name)
    assert Enum.all?(~w(TEXTBEFORE TEXTAFTER TEXTSPLIT), &(&1 in names))
  end
end
