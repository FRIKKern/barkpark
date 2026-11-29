defmodule BarkparkWeb.Studio.RowDrewTest do
  @moduledoc "task-0a49ab89a2f9b949: `RowDrew`, a keyless row's value as drawn."
  use ExUnit.Case, async: true
  alias BarkparkWeb.Studio.StudioLive.Handlers.RowDrew

  @p %{"_type" => "row", "note" => "p", "rt" => []}
  @q %{"_type" => "row", "note" => "q", "rt" => []}

  test "a row's digest is its value's, its key aside" do
    assert RowDrew.digest(@p) =~ ~r/\A[0-9a-f]{16}\z/
    assert RowDrew.digest(@p) == RowDrew.digest(Map.put(@p, "_key", ""))
    assert RowDrew.digest(@p) != RowDrew.digest(@q)
    assert RowDrew.value("doc[rows][0]", @p) == "doc[rows][0]|" <> RowDrew.digest(@p)
    assert RowDrew.value("doc[rows][0]", nil) == nil
  end

  test "reads a post's draws by row path" do
    d = RowDrew.digest(@p)

    assert RowDrew.posted(["doc[rows][0]|#{d}", "doc[s][1].items[2]|#{d}"]) ==
             %{["rows", 0] => d, ["s", 1, "items", 2] => d}
  end

  test "one bad entry, a row named twice, a list too long, or not a list gives none" do
    d = RowDrew.digest(@p)

    for bad <- [
          "rows[0]|#{d}",
          "doc[rows][0]",
          "doc[rows][0]|#{String.upcase(d)}",
          "doc[rows][0]|#{d}0",
          "doc[rows]|#{d}",
          "doc[rows][" <> <<0xFF>> <> "]|#{d}",
          String.duplicate("doc[", 200) <> "|#{d}",
          7
        ] do
      assert RowDrew.posted(["doc[rows][1]|#{d}", bad]) == %{}, inspect(bad)
    end

    assert RowDrew.posted(["doc[rows][0]|#{d}", "doc[rows][0]|#{d}"]) == %{}
    assert RowDrew.posted(for(i <- 0..500, do: "doc[rows][#{i}]|#{d}")) == %{}
    assert map_size(RowDrew.posted(for(i <- 0..499, do: "doc[rows][#{i}]|#{d}"))) == 500
    assert RowDrew.posted(nil) == %{}
    assert RowDrew.posted("doc[rows][0]|#{d}") == %{}
  end

  test "a row drawn as another row: the form's row i was drawn at j, or i's draw is at j now" do
    form = %{"rows" => [@p, %{"_key" => "r2", "note" => "n3"}]}
    {dp, dq} = {RowDrew.digest(@p), RowDrew.digest(@q)}

    # The page drew [Q, P]; Q was removed: P now at 0.
    assert RowDrew.over(form, %{["rows", 0] => dq, ["rows", 1] => dp}) ==
             MapSet.new([["rows", 0]])

    # The page drew [P]: nothing moved.
    assert RowDrew.over(form, %{["rows", 0] => dp}) == MapSet.new()
    # Row 0 changed, with no sign of another row there (F5): not over.
    assert RowDrew.over(form, %{["rows", 0] => dq}) == MapSet.new()
  end
end
