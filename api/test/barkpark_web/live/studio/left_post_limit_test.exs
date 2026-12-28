defmodule BarkparkWeb.Studio.LeftPostLimitTest do
  @moduledoc """
  Plug decodes at most 10,000 params, and LiveView has no setting for it. A form
  past that comes packed under `_bp_left` (bp-large-form.js), and `LeftPost`
  decodes it with a limit of its own.
  """
  use ExUnit.Case, async: true

  alias BarkparkWeb.Studio.StudioLive.LeftPost

  # Rows of ten untouched text fields, as the page sends them: two params each.
  defp query(rows) do
    Enum.map_join(0..(rows * 10 - 1), "&", fn i ->
      {row, f} = {"doc[rows][#{div(i, 10)}]", rem(i, 10)}
      "#{row}[_unused_f#{f}]=&#{row}[f#{f}]=v#{f}"
    end)
  end

  test "LiveView's own decoding refuses a form of 6,000 untouched text fields" do
    assert_raise Plug.Conn.InvalidQueryError, ~r/10000/, fn ->
      Plug.Conn.Query.decode(query(600))
    end
  end

  test "the same form, packed, is decoded whole" do
    params =
      LeftPost.params(%{
        "_bp_left" => query(600),
        "_bp_doc" => "d",
        "_target" => ["doc", "title"]
      })

    assert %{"_bp_doc" => "d", "_target" => ["doc", "title"], "doc" => %{"rows" => rows}} = params
    refute Map.has_key?(params, "_bp_left")
    assert map_size(rows) == 600
    assert %{"f0" => "v0", "f9" => "v9"} = rows["599"]
  end

  test "a packed post is unpacked once: the key does not come out of it" do
    query = URI.encode_query([{"doc[title]", "Outer"}, {"_bp_left", "doc[title]=Inner"}])
    assert LeftPost.params(%{"_bp_left" => query}) == %{"doc" => %{"title" => "Outer"}}
  end

  test "a post no page of ours sends is refused: more than a million params, or 10 MB" do
    assert_raise Plug.Conn.InvalidQueryError, ~r/1000000,/, fn ->
      LeftPost.params(%{"_bp_left" => String.duplicate("a=&", 1_000_001)})
    end

    assert_raise Plug.Conn.InvalidQueryError, ~r/10000000 bytes/, fn ->
      LeftPost.params(%{"_bp_left" => "a=" <> String.duplicate("b", 10_000_000)})
    end
  end

  # Ten million bytes of the shortest names the editor gives a field.
  test "the largest form the socket takes is under the limit of params" do
    query =
      1..700_000
      |> Enum.map_join("&", &"doc%5Ba#{&1}%5D=")
      |> binary_part(0, 10_000_000)

    assert %{"doc" => %{"a1" => ""}} = LeftPost.params(%{"_bp_left" => query})
  end
end
