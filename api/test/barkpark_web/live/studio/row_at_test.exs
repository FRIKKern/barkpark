defmodule BarkparkWeb.Studio.RowAtTest do
  @moduledoc """
  task-a9d2941b9310bf0b: the place counts a post carries (`_bp_row_at[]`)
  come from the page, so they are read bounded, as `RowMounts.parse/1`
  reads its counts. A value that is not one gives none, and the post is
  read as a page that sends none: the banner shows.
  """
  use ExUnit.Case, async: true

  alias BarkparkWeb.Studio.StudioLive.Handlers.RowAt

  test "reads doc row prefixes with their counts" do
    assert RowAt.posted(%{"_bp_row_at" => ["doc[rows][0]|0", "doc[s][1].items[2]|7"]}) ==
             %{"doc[rows][0]" => 0, "doc[s][1].items[2]" => 7}
  end

  test "none from a post without them, or not a list" do
    assert RowAt.posted(%{}) == %{}
    assert RowAt.posted(%{"_bp_row_at" => "doc[rows][0]|1"}) == %{}
    assert RowAt.posted(%{"_bp_row_at" => %{"0" => "doc[rows][0]|1"}}) == %{}
  end

  test "one entry that is not doc[…]|n gives none" do
    for bad <- [
          "rows[0]|1",
          "doc[rows][0]",
          "doc[rows][0]|",
          "doc[rows][0]|-1",
          "doc[rows][0]|1x",
          "doc[rows][0]|1234567",
          "doc[rows][0]|100001",
          "doc[a|b]|1",
          String.duplicate("doc[", 200) <> "|1",
          # Not valid UTF-8 (#29396 review): never drawn or logged raw.
          "doc[rows][" <> <<0xFF, 0xFE>> <> "]|1",
          "doc[" <> <<0xC3>> <> "]|1",
          7,
          nil
        ] do
      assert RowAt.posted(%{"_bp_row_at" => ["doc[rows][0]|1", bad]}) == %{}, inspect(bad)
    end
  end

  # A page draws each prefix once; a post that names one twice is read at
  # its lowest count, so it cannot raise a count past A's mark (#29396 review).
  test "a prefix named twice is read at its lowest count, in either order" do
    assert RowAt.posted(%{"_bp_row_at" => ["doc[rows][0]|1", "doc[rows][0]|9"]}) ==
             %{"doc[rows][0]" => 1}

    assert RowAt.posted(%{"_bp_row_at" => ["doc[rows][0]|9", "doc[rows][0]|1"]}) ==
             %{"doc[rows][0]" => 1}
  end

  test "more than 500 entries give none" do
    entries = for i <- 0..500, do: "doc[rows][#{i}]|1"
    assert RowAt.posted(%{"_bp_row_at" => entries}) == %{}
    assert map_size(RowAt.posted(%{"_bp_row_at" => Enum.take(entries, 500)})) == 500
  end

  test "a row's count adds its outer rows'" do
    mounts = %{{:at, "doc[s][1]"} => 2, {:at, "doc[s][1].items[0]"} => 3, "doc[s][1]" => 9}
    assert RowAt.count(mounts, "doc[s][1].items[0]") == 5
    assert RowAt.value(mounts, "doc[s][0]") == "doc[s][0]|0"
  end
end
