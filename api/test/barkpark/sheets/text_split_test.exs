defmodule Barkpark.Sheets.TextSplitTest do
  use ExUnit.Case, async: true

  alias Barkpark.Plugins.Sheets.Engine

  defp run(cells) do
    %{"tabs" => [%{"name" => "T", "cells" => cells}]}
    |> Engine.recompute()
    |> get_in(["tabs", Access.at(0), "cells"])
  end

  defp eval!(formula, cells \\ %{}), do: run(Map.put(cells, "Z99", %{"f" => formula}))["Z99"]["v"]

  test "TEXTBEFORE / TEXTAFTER take the nth delimiter, from the start or the end" do
    assert eval!(~S|TEXTBEFORE("a-b-c","-",2)|) == "a-b"
    assert eval!(~S|TEXTAFTER("a-b-c","-",-1)|) == "c"
    assert eval!(~S|TEXTAFTER("a-b-c","-")|) == "b-c"
    assert eval!(~S|TEXTAFTER("aXb","x",1,1)|) == "b"
    assert eval!(~S|TEXTBEFORE("a-b","-",2,0,1)|) == "a-b"
    assert eval!(~S|TEXTAFTER("a,b;c",{",",";"},2)|) == "c"
    assert eval!(~S|TEXTBEFORE(A1,"@")|, %{"A1" => %{"v" => "left@right"}}) == "left"
  end

  test "a missing delimiter is #N/A or if_not_found; a bad instance is #VALUE!" do
    assert eval!(~S|TEXTBEFORE("abc","-")|) == "#N/A"
    assert eval!(~S|TEXTAFTER("abc","-",1,0,0,"none")|) == "none"
    assert eval!(~S|TEXTBEFORE("a-b","-",0)|) == "#VALUE!"
    assert eval!(~S|TEXTBEFORE("a-b","-",1,2)|) == "#VALUE!"
  end

  test "TEXTSPLIT spills 2x2, pads short rows and can ignore empty pieces" do
    out = run(%{"A1" => %{"f" => ~S|=TEXTSPLIT("a,b;c,d",",",";")|}})
    assert [out["A1"]["v"], out["B1"]["v"], out["A2"]["v"], out["B2"]["v"]] == ~w(a b c d)
    assert out["A1"]["spill_dims"] == [2, 2]

    out = run(%{"A1" => %{"f" => ~S|=TEXTSPLIT("a,b;c",",",";")|}})
    assert out["B2"]["v"] == "#N/A"

    out = run(%{"A1" => %{"f" => ~S|=TEXTSPLIT("a,,b",",",";",TRUE)|}})
    assert [out["A1"]["v"], out["B1"]["v"], out["C1"]] == ["a", "b", nil]
    assert eval!(~S|TEXTSPLIT("abc","")|) == "#VALUE!"
  end

  test "a once-stale TEXTSPLIT of a cell spills across cells" do
    stale = %{"f" => ~S|=TEXTSPLIT(A1,",")|, "v" => 9, "t" => "n", "stale" => true}
    out = run(%{"A1" => %{"v" => "x,y,z"}, "A2" => stale})

    refute Map.has_key?(out["A2"], "stale")
    assert [out["A2"]["v"], out["B2"]["v"], out["C2"]["v"]] == ~w(x y z)
  end

  test "a blocked TEXTSPLIT spill is #SPILL!" do
    out = run(%{"A1" => %{"f" => ~S|=TEXTSPLIT("a,b",",")|}, "B1" => %{"v" => 5}})
    assert out["A1"]["v"] == "#SPILL!"
    assert out["B1"] == %{"v" => 5}
  end
end
