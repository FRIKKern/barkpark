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

  test "a post's new block keys do not change a row's digest" do
    blocks = fn k ->
      [
        %{
          "_key" => k,
          "_type" => "block",
          "children" => [%{"_key" => k <> "s", "text" => "same"}]
        }
      ]
    end

    a = Map.put(@p, "rt", blocks.("a1"))
    assert RowDrew.digest(a) == RowDrew.digest(Map.put(@p, "rt", blocks.("zz")))
    refute RowDrew.digest(a) == RowDrew.digest(@p)
  end

  test "a digest drawn or held at two indexes proves no move" do
    {dp, dq} = {RowDrew.digest(@p), RowDrew.digest(@q)}
    x = Map.put(@p, "note", "x")

    # The page drew P twice; A typed in row 0: its draw at 0 is the form's row 1.
    assert RowDrew.over(%{"rows" => [x, @p]}, %{["rows", 0] => dp, ["rows", 1] => dp}) ==
             MapSet.new()

    # A's edit made row 0 equal row 1 (Q): the form holds Q twice.
    assert RowDrew.over(%{"rows" => [@q, @q]}, %{["rows", 0] => dp, ["rows", 1] => dq}) ==
             MapSet.new()
  end

  test "a list grown under the page: a row whose draw is not the form's there is over" do
    {dp, dq} = {RowDrew.digest(@p), RowDrew.digest(@q)}
    n = Map.put(@p, "note", "n")

    # The page drew [P, Q, Q]; B put N in at 1 (task-31d1e52f7d9ad65c): the
    # page's rows 1 and 2 are not the form's there, though Q is drawn twice.
    draws = %{["rows", 0] => dp, ["rows", 1] => dq, ["rows", 2] => dq}

    assert RowDrew.over(%{"rows" => [@p, n, @q, @q]}, draws) ==
             MapSet.new([["rows", 1]])

    # The same rows, B's edit of row 0 and no row put in: not over (F5).
    assert RowDrew.over(%{"rows" => [n, @q, @q]}, draws) == MapSet.new()

    # A keyed row B put in is not counted: the fold drops a keyless post
    # over it (`KeylessRowPost`), and the rows after it are drawn as held.
    assert RowDrew.over(%{"rows" => [@p, Map.put(n, "_key", "k9"), @q, @q]}, draws) ==
             MapSet.new()
  end
end
