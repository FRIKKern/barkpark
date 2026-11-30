defmodule BarkparkWeb.Studio.RemoteValuesRowsTest do
  # task-3c61d26a746ae8ab: a keyed row's string, by its path
  # `[field, index, sub]`, as the rejoin rule reads it.
  use ExUnit.Case, async: true

  alias BarkparkWeb.Studio.StudioLive.Handlers.RemoteValues

  @row %{
    "type" => "composite",
    "name" => "row",
    "fields" => [
      %{"name" => "note", "type" => "string"},
      %{"name" => "body", "type" => "text"},
      %{"name" => "kind", "type" => "string", "options" => %{"list" => ["a", "b"]}}
    ]
  }

  defp schema(of), do: %{fields: [%{"name" => "rows", "type" => "arrayOf", "of" => of}]}

  @form %{
    "rows" => [
      %{"_key" => "r1", "_type" => "row", "note" => "n1", "body" => "b1", "kind" => "a"},
      %{"_type" => "row", "note" => "keyless"},
      %{"_key" => "r3", "_type" => "row", "note" => "n3", "title" => "t3", "count" => 3}
    ]
  }

  test "a row's index is drawn in brackets, an object's subfield after a dot" do
    assert RemoteValues.input_name(["rows", 0, "note"]) == "doc[rows][0].note"
    assert RemoteValues.input_name(["meta", "label"]) == "doc[meta].label"
    assert RemoteValues.input_name("notes") == "doc[notes]"
  end

  test "value_at and put_at step into a row by its index, and only into a row that is there" do
    assert RemoteValues.value_at(@form, ["rows", 2, "note"]) == "n3"
    assert RemoteValues.value_at(@form, ["rows", 9, "note"]) == nil
    assert RemoteValues.value_at(@form, ["rows", -1, "note"]) == nil

    put = RemoteValues.put_at(@form, ["rows", 2, "note"], "x")
    assert Enum.map(put["rows"], & &1["note"]) == ["n1", "keyless", "x"]
    assert RemoteValues.put_at(@form, ["rows", 9, "note"], "x") == @form
    assert RemoteValues.put_at(%{}, ["rows", 0, "note"], "x") == %{}
  end

  for {shape, of} <- [list: [@row], map: @row] do
    test "#{shape}-of: each declared free-text subfield of a keyed row; a keyless row is left out" do
      assert Enum.sort(RemoteValues.row_units(schema(unquote(Macro.escape(of))), @form)) ==
               [["rows", 0, "body"], ["rows", 0, "note"], ["rows", 2, "note"]]
    end
  end

  test "rows of a member that is no object, and a form with no rows, have none" do
    refute RemoteValues.free_text_at?(schema([@row]), ["rows", 0, "note"])
    assert RemoteValues.row_units(schema([%{"type" => "string"}]), @form) == []
    assert RemoteValues.row_units(schema([@row]), %{"rows" => "x"}) == []
    assert RemoteValues.row_units(nil, @form) == []
  end

  defp socket(history) do
    %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        editor_type: "t",
        editor_doc: %{doc_id: "d"},
        editor_remote_history: {{"t", "d"}, history}
      }
    }
  end

  defp seen(map), do: Jason.encode!(Map.put(map, "v", 2))

  test "a row's number counts only for the row the store holds at that index" do
    s = socket(%{["rows", 0, "note"] => [{100, "n1", :born}], "notes" => [{101, "x", :born}]})
    name = "doc[rows][0].note"

    # The same row: a number this socket never sent is untaken, one it sent is taken.
    assert RemoteValues.row_untaken?(s, ["rows", 0, "note"], seen(%{name => 0}), true)
    assert RemoteValues.row_untaken?(s, ["rows", 0, "note"], seen(%{name => 99}), true)
    refute RemoteValues.row_untaken?(s, ["rows", 0, "note"], seen(%{name => 100}), true)
    refute RemoteValues.row_untaken?(s, ["rows", 0, "note"], seen(%{name => 101}), true)

    # Another row at that index: untaken whatever the number.
    assert RemoteValues.row_untaken?(s, ["rows", 0, "note"], seen(%{name => 100}), false)

    # No number for another row at that index: nothing says what the page
    # was shown there, so untaken (task-6682fbe815b55cfc). For the same row,
    # no number is taken, as before.
    assert RemoteValues.row_untaken?(s, ["rows", 0, "note"], seen(%{}), false)
    refute RemoteValues.row_untaken?(s, ["rows", 0, "note"], seen(%{}), true)

    # An old page, or a socket that sent none: as before.
    refute RemoteValues.row_untaken?(s, ["rows", 0, "note"], Jason.encode!(%{name => 0}), false)
    refute RemoteValues.row_untaken?(socket(%{}), ["rows", 0, "note"], seen(%{name => 0}), false)
    refute RemoteValues.row_untaken?(s, ["rows", 0, "note"], nil, false)
  end
end
