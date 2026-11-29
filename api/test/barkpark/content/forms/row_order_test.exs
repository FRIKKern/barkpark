defmodule Barkpark.Content.Forms.RowOrderTest do
  @moduledoc "task-6547318e3684303f: `RowOrder.theirs/3` weaves both sides' row changes."
  use ExUnit.Case, async: true
  alias Barkpark.Content.Forms.RowOrder

  defp r(keys), do: Enum.map(keys, &%{"_type" => "row", "_key" => &1})
  defp theirs(m, b, t), do: RowOrder.theirs(r(m), r(b), r(t))

  test "the store changed nothing: as posted" do
    assert theirs(~w(a b x), ~w(a b), ~w(a b)) == :posted
  end

  test "the post kept the base: the store's rows" do
    assert theirs(~w(a b c), ~w(a b c), ~w(c a)) == {:ok, ~w(c a)}
  end

  test "both added: each after the row before it on its own side" do
    assert theirs(~w(a x b c), ~w(a b c), ~w(y a b c)) == {:ok, ~w(y a x b c)}
    assert theirs(~w(x a b), ~w(a b), ~w(a b y)) == {:ok, ~w(x a b y)}
    assert theirs(~w(a b x1 x2), ~w(a b), ~w(a b)) == :posted
    assert theirs(~w(a b x1 x2), ~w(a b), ~w(a y b)) == {:ok, ~w(a y b x1 x2)}
  end

  # A desk Save posts the form the socket took B's insert in: the post
  # holds B's row too, and it is one row (retarget INS+EDIT, EDIT-INS).
  test "a row both sides hold that the base did not: put in once" do
    assert theirs(~w(r0 r1 r2), ~w(r1 r2), ~w(r0 r1 r2)) == {:ok, ~w(r0 r1 r2)}
    assert theirs(~w(r0 r1 r2 x), ~w(r1 r2), ~w(r0 r1 r2)) == {:ok, ~w(r0 r1 r2 x)}
    assert theirs(~w(r2 r0 r1), ~w(r1 r2), ~w(r0 r1 r2)) == {:ok, ~w(r2 r0 r1)}
  end

  test "both removed: both stay removed" do
    assert theirs(~w(b c), ~w(a b c), ~w(a b)) == {:ok, ~w(b)}
  end

  test "an added row after a row the other side removed goes after the one before that" do
    assert theirs(~w(a b x c), ~w(a b c), ~w(a c)) == {:ok, ~w(a x c)}
  end

  test "A moved, B inserted or removed: A's order with B's change" do
    assert theirs(~w(b a c), ~w(a b c), ~w(a b c d)) == {:ok, ~w(b a c d)}
    assert theirs(~w(b a c), ~w(a b c), ~w(a b)) == {:ok, ~w(b a)}
  end

  test "B moved, A added or removed: B's order with A's change" do
    assert theirs(~w(a b c x), ~w(a b c), ~w(c b a)) == {:ok, ~w(c x b a)}
    assert theirs(~w(a c), ~w(a b c), ~w(c b a)) == {:ok, ~w(c a)}
  end

  test "both reordered: as posted" do
    assert theirs(~w(b a c), ~w(a b c), ~w(a c b)) == :posted
  end

  test "keyless or repeated keys: as posted" do
    assert RowOrder.theirs([%{"_type" => "row"}], r(~w(a)), r(~w(a b))) == :posted
    assert theirs(~w(a a), ~w(a), ~w(a b)) == :posted
  end
end
