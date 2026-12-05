defmodule Barkpark.Plugins.Sheets.TextSplitTest do
  @moduledoc "TEXTBEFORE, TEXTAFTER and TEXTSPLIT through the formula engine."
  use ExUnit.Case, async: true

  alias Barkpark.Plugins.Sheets.Engine

  defp run(cells) do
    %{"tabs" => [%{"name" => "T", "cells" => cells}]}
    |> Engine.recompute()
    |> get_in(["tabs", Access.at(0), "cells"])
  end

  defp eval!(formula, cells \\ %{}), do: run(Map.put(cells, "Z99", %{"f" => formula}))["Z99"]["v"]

  describe "TEXTBEFORE / TEXTAFTER" do
    test "the nth delimiter, and a negative instance counts from the end" do
      assert eval!(~s{TEXTBEFORE("a-b-c","-",2)}) == "a-b"
      assert eval!(~s{TEXTAFTER("a-b-c","-",-1)}) == "c"
      assert eval!(~s{TEXTBEFORE("a-b-c","-",-1)}) == "a-b"
    end

    test "a missing delimiter is #N/A unless if_not_found answers" do
      assert eval!(~s{TEXTBEFORE("abc","-")}) == "#N/A"
      assert eval!(~s{TEXTAFTER("a-b","-",3)}) == "#N/A"
      assert eval!(~s{TEXTAFTER("abc","-",1,0,0,"none")}) == "none"
    end

    test "instance 0 or longer than the text is #VALUE!" do
      assert eval!(~s{TEXTBEFORE("a-b","-",0)}) == "#VALUE!"
      assert eval!(~s{TEXTBEFORE("a-b","-",4)}) == "#VALUE!"
    end

    test "match_mode 1 ignores case; other modes are #VALUE!" do
      assert eval!(~s{TEXTAFTER("aXb","x")}) == "#N/A"
      assert eval!(~s{TEXTAFTER("aXb","x",1,1)}) == "b"
      assert eval!(~s{TEXTAFTER("aXb","x",1,2)}) == "#VALUE!"
    end

    test "match_end treats the end (or the start, going back) as a delimiter" do
      assert eval!(~s{TEXTBEFORE("a-b","-",2,0,1)}) == "a-b"
      assert eval!(~s{TEXTAFTER("a-b","-",2,0,1)}) == ""
      assert eval!(~s{TEXTAFTER("a-b","-",-2,0,1)}) == "a-b"
    end

    test "an array of delimiters matches any of them; offsets stay on characters" do
      assert eval!(~s[TEXTAFTER("æ,ø;å",{";",","})]) == "ø;å"
      assert eval!(~s{TEXTBEFORE("æøå","ø")}) == "æ"
    end

    test "a cell's text and an error in the text both flow" do
      assert eval!(~s{TEXTAFTER(A1,"@")}, %{"A1" => %{"v" => "me@host"}}) == "host"
      assert eval!(~s{TEXTAFTER(1/0,"@")}) == "#DIV/0!"
    end
  end

  describe "TEXTSPLIT" do
    test "column and row delimiters spill a 2x2 grid of text" do
      out = run(%{"A1" => %{"f" => ~s{=TEXTSPLIT("a,b;c,d",",",";")}}})

      assert [out["A1"]["v"], out["B1"]["v"]] == ["a", "b"]
      assert [out["A2"]["v"], out["B2"]["v"]] == ["c", "d"]
      assert out["A1"]["spill_dims"] == [2, 2]
    end

    test "=TEXTSPLIT(A1,\",\") spills across the row, not stale" do
      out = run(%{"A1" => %{"v" => "x,y,z"}, "B1" => %{"f" => ~s{=TEXTSPLIT(A1,",")}}})

      assert Enum.map(~w(B1 C1 D1), &out[&1]["v"]) == ["x", "y", "z"]
      refute Map.has_key?(out["B1"], "stale")
    end

    test "a short row pads with #N/A, or with pad_with" do
      out = run(%{"A1" => %{"f" => ~s{=TEXTSPLIT("a,b;c",",",";")}}})
      assert out["B2"]["v"] == "#N/A"
      assert out["B2"]["t"] == "e"

      out = run(%{"A1" => %{"f" => ~s{=TEXTSPLIT("a,b;c",",",";",FALSE,0,"-")}}})
      assert out["B2"]["v"] == "-"
    end

    test "ignore_empty drops empty pieces" do
      out = run(%{"A1" => %{"f" => ~s{=TEXTSPLIT("a,,b",",",";",TRUE)}}})
      assert out["A1"]["spill_dims"] == [1, 2]
      assert [out["A1"]["v"], out["B1"]["v"]] == ["a", "b"]
    end

    test "no delimiter at all is #VALUE!" do
      assert eval!(~s{TEXTSPLIT("abc","")}) == "#VALUE!"
    end

    test "a blocked spill is #SPILL! and writes nothing else" do
      out = run(%{"A1" => %{"f" => ~s{=TEXTSPLIT("a,b",",")}}, "B1" => %{"v" => 9}})

      assert out["A1"]["v"] == "#SPILL!"
      assert out["B1"] == %{"v" => 9}
    end
  end
end
