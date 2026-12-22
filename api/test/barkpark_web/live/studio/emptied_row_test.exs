defmodule BarkparkWeb.Studio.EmptiedRowTest do
  @moduledoc """
  O2-CORE-EMPTIED-IN-LISTS-01, no page and no store: a row emptied in a list
  inside an object. LiveView names such an input as Plug reads it, in pieces no
  reader knew, so the empty value was taken for one nobody had touched and the
  old one stayed. The page itself: `EmptiedRowPageTest`.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.Forms
  alias BarkparkWeb.Studio.StudioLive.Handlers.Fields
  alias BarkparkWeb.Studio.StudioLive.{LeftPost, Path}

  # `Phoenix.LiveView.Channel.decode_merge_target/1`.
  defp target(name), do: name |> Plug.Conn.Query.decode() |> steps()
  defp steps(%{} = map), do: with([{key, rest}] <- Map.to_list(map), do: [key | steps(rest)])
  defp steps(_value), do: []

  test "a row of a list in an object or a row is named whole, any other input as it was" do
    for name <- ["doc[box].tags[0]", "doc[rows][1].tags[0]", "doc[rows][1].in[2].tags[0]"] do
      assert Path.whole_target(%{"_target" => target(name)}) == %{"_target" => [name]}
      # The door every change of the form comes in by, also a reading of the page.
      assert LeftPost.params(%{"_target" => target(name)}) == %{"_target" => [name]}

      left = URI.encode_query([{name, ""}, {"_target", name}])
      assert %{"_target" => [^name]} = LeftPost.params(%{"_bp_left" => left})
    end

    for name <- ["doc[title]", "doc[tags][0]", "doc[box].name", "doc[rows][1].name"],
        params = %{"_target" => target(name), "doc" => %{}},
        do: assert(Path.whole_target(params) == params)

    # A checkbox list in an object names its path in one bracket.
    for params <- [%{"_target" => ["doc", "box.tags"]}, %{"_target" => ["undefined"]}, %{}],
        do: assert(Path.whole_target(params) == params)
  end

  test "an emptied reference leaves its row, with what tells it from the others" do
    list = %{"name" => "refs", "type" => "arrayOf", "of" => %{"type" => "reference"}}
    [one, two] = for k <- ["a", "b"], do: %{"_key" => k, "_type" => "reference", "_ref" => k}
    saved = &Forms.object_from_form(%{"fields" => [list]}, %{"refs" => &1}, %{"refs" => &2})

    assert saved.(%{"0" => "", "1" => "b"}, [one, two]) ==
             %{"refs" => [Map.delete(one, "_ref"), two]}

    assert saved.(%{"0" => "", "1" => "b"}, ["a", "b"])["refs"] |> hd() == ""
  end

  test "a new row in a keyed list of images has a key, as a reference's has" do
    field = %{"name" => "pics", "type" => "arrayOf", "of" => %{"type" => "image"}}
    one = %{"_key" => "a", "_type" => "image", "url" => "/a.jpg"}

    assert [^one, %{"_key" => key, "_type" => "image"} = new] = Fields.add_row([one], field, nil)
    assert is_binary(key) and key not in ["", "a"] and map_size(new) == 2
    assert Fields.add_row([], field, nil, true) |> hd() |> Map.keys() == ["_key", "_type"]
    # As before where the rows have none.
    assert Fields.add_row(["/a.jpg"], field, nil) == ["/a.jpg", nil]
    assert Fields.add_row([], field, nil) == [nil]
  end
end
