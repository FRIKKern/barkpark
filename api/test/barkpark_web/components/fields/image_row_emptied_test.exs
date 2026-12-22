defmodule BarkparkWeb.Components.Fields.ImageRowEmptiedTest do
  @moduledoc """
  task-55c5fa3274ae1182: Remove on an image in a list leaves an empty row, as
  Add makes one. A row with a `_key` keeps it (and its `_type`), else it is
  nil: never an empty text among the images. The picker's own half, what it
  posts, is in `__picker_asset_ref.test.mjs`.
  """
  use ExUnit.Case, async: false

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]

  alias Barkpark.Content.{CanonicalShapes, Forms}
  alias BarkparkWeb.Studio.Plugins.Adapter

  @list %{"name" => "pics", "type" => "arrayOf", "of" => %{"type" => "image"}}
  @one %{"_key" => "a", "_type" => "image", "url" => "/a.jpg", "assetId" => "a", "alt" => "A"}
  @two %{"_key" => "b", "_type" => "image", "asset" => %{"_ref" => "image-b"}, "note" => 1}
  @empty %{"_key" => "a", "_type" => "image"}

  setup do
    before = Application.get_env(:barkpark, :canonical_shape_writes)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, before) end)
  end

  # What the save stores of the posted rows, and what the form then holds.
  defp saved(posted, stored) do
    [field] = CanonicalShapes.for_type(%{fields: [@list]}, "t").fields
    rows = for {row, i} <- Enum.with_index(posted), into: %{}, do: {to_string(i), row}
    now = Forms.object_from_form(%{"fields" => [field]}, %{"pics" => rows}, %{"pics" => stored})
    form = Forms.coerce_params(%{"pics" => rows}, %{name: "t", fields: [@list]})
    {now["pics"], form["pics"]}
  end

  defp posts(row) when is_map(row), do: Jason.encode!(row)
  defp posts(row), do: row || ""

  for writes <- [false, true] do
    @writes writes

    test "canonical writes #{writes}: the emptied row, and the others as they were" do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)
      keyless = Map.delete(@one, "_key")

      for {stored, removed, left} <- [
            {[@one, @two], posts(@empty), @empty},
            {[keyless, @two], "{}", nil},
            {["/a.jpg", "/b.jpg"], "{}", nil},
            # A page drawn before this change posts an empty text.
            {[@one, @two], "", nil},
            {["/a.jpg", "/b.jpg"], "", nil}
          ] do
        [_, other] = stored
        {now, form} = saved([removed, posts(other)], stored)
        assert now == [left, other]
        assert hd(form) == left

        # Nobody touches it again: it stays so, also when another row is changed.
        assert {^now, _} = saved(Enum.map(now, &posts/1), now)

        assert {[^left, %{"url" => "/n.jpg"}], _} =
                 saved([posts(left), ~s({"url":"/n.jpg"})], now)
      end
    end

    test "canonical writes #{writes}: an empty text stored before is not rewritten" do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)
      stored = ["", @two]
      assert {^stored, _} = saved(["", posts(@two)], stored)
      assert {["", %{"url" => "/n.jpg"}], _} = saved(["", ~s({"url":"/n.jpg"})], stored)
    end
  end

  defp drawn(rows, more \\ %{}) do
    %{editor_form: %{"pics" => rows}, editor_schema: %{fields: [@list]}}
    |> Map.merge(more)
    |> Adapter.render(@list)
    |> rendered_to_string()
    |> LazyHTML.from_fragment()
  end

  test "a row with a finding is drawn open, as other rows are" do
    closed = drawn([@one, @two])
    assert closed |> LazyHTML.query("details[open]") |> Enum.to_list() == []

    html = drawn([@one, @two], %{validation_errors: %{"pics" => %{1 => %{"alt" => ["Required"]}}}})
    assert [row] = html |> LazyHTML.query("details[open]") |> Enum.to_list()
    assert LazyHTML.attribute(row, "data-row-finding") != []
  end

  test "an emptied row is drawn open and empty, with its key for the image chosen next" do
    html = drawn([@empty, @two])

    pickers = LazyHTML.query(html, "bp-media-picker[in-list]")
    assert [one, two] = LazyHTML.attribute(pickers, "value")
    assert {Jason.decode!(one), Jason.decode!(two)} == {@empty, @two}
    assert [_only_the_empty_one] = html |> LazyHTML.query("details[open]") |> Enum.to_list()
  end
end
