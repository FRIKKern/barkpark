defmodule BarkparkWeb.Studio.ArrayOpUnheardTest do
  @moduledoc """
  task-6547318e3684303f (#29395 review). A presses add_row, remove_row or a
  move before A's page hears B's insert or removal of a keyed row. The
  press writes A's whole list: B's removed row came back, or B's inserted
  row was dropped, with no word. The save now weaves the two: A's press
  onto the store's rows (`Forms.RowOrder.theirs/3`).

  B's broadcast is held back until A's press is read (`Broadcast`'s
  deferred queue), so A's socket has not heard B's save.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  alias Barkpark.Content
  alias Barkpark.Content.Broadcast
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live

  setup %{conn: conn}, do: setup_doc(conn)

  @row %{
    "type" => "composite",
    "name" => "row",
    "title" => "Row",
    "fields" => [
      %{"name" => "rt", "title" => "rt", "type" => "richText"},
      %{"name" => "note", "title" => "Note", "type" => "string"}
    ]
  }

  defp schema(c, of) do
    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      %{"name" => "rows", "title" => "Rows", "type" => "arrayOf", "of" => of}
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Rows", "visibility" => "public", "fields" => fields},
        "production"
      )
  end

  defp row(key),
    do: %{"_type" => "row", "_key" => key, "rt" => [block("b" <> key, key)], "note" => "n" <> key}

  defp store(c, keys) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => "drafts." <> c.id,
          "title" => "T0",
          "content" => %{"rows" => Enum.map(keys, &row/1)}
        },
        "production"
      )
  end

  defp b_saves_unheard(c, keys) do
    Broadcast.claim_deferred_queue()
    {:ok, _} = Barkpark.Repo.transaction(fn -> store(c, keys) end)
  end

  defp tab(c, surface) do
    path =
      case surface do
        :desk -> "#{c.root}/_desk/#{c.type};#{c.id}"
        :studio -> "#{c.root}/#{c.type}/#{c.id}"
      end

    {:ok, view, _html} = live(c.conn, path, on_error: :warn)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  defp op(a, action, extra \\ %{}),
    do:
      EditorPost.press(
        a,
        "array_op",
        Map.merge(
          %{"action" => action, "field" => "rows", "path" => "doc[rows]", "member" => "row"},
          extra
        )
      )

  # The stored rows' keys; a row A added has a fresh key, shown as :new.
  defp keys(c, known) do
    for r <- stored(c)["rows"] || [], do: if(r["_key"] in known, do: r["_key"], else: :new)
  end

  @known ~w(r1 r2 r3 r4)

  defp run(c, surface, of, b_keys, press) do
    schema(c, of)
    store(c, ~w(r1 r2 r3))
    a = tab(c, surface)
    b_saves_unheard(c, b_keys)
    press.(a)
    Broadcast.flush_deferred_broadcasts()
    _ = render(a)
    keys(c, @known)
  end

  for surface <- [:desk, :studio], {of_name, of} <- [{"of map", @row}, {"of list", [@row]}] do
    @surface surface
    @of of

    test "#{surface} #{of_name}: B removes r2 unheard, A adds a row: r2 stays removed", c do
      assert run(c, @surface, @of, ~w(r1 r3), &op(&1, "add_row")) == ["r1", "r3", :new]
    end

    test "#{surface} #{of_name}: B inserts r4 unheard, A removes r3: r4 stays", c do
      assert run(c, @surface, @of, ~w(r4 r1 r2 r3), &op(&1, "remove_row", %{"index" => "2"})) ==
               ["r4", "r1", "r2"]
    end

    test "#{surface} #{of_name}: B inserts r4 unheard, A adds a row: both stay", c do
      assert run(c, @surface, @of, ~w(r1 r4 r2 r3), &op(&1, "add_row")) == [
               "r1",
               "r4",
               "r2",
               "r3",
               :new
             ]
    end

    test "#{surface} #{of_name}: B removes r1 unheard, A removes r3: both are gone", c do
      assert run(c, @surface, @of, ~w(r2 r3), &op(&1, "remove_row", %{"index" => "2"})) == ["r2"]
    end

    test "#{surface} #{of_name}: B inserts r4 unheard, A moves r2 up: r4 stays, r2 moves", c do
      assert run(c, @surface, @of, ~w(r1 r2 r3 r4), &op(&1, "move_up", %{"index" => "1"})) ==
               ["r2", "r1", "r3", "r4"]
    end

    test "#{surface} #{of_name}: B removes r3 unheard, A moves r2 up: r3 stays removed", c do
      assert run(c, @surface, @of, ~w(r1 r2), &op(&1, "move_up", %{"index" => "1"})) == [
               "r2",
               "r1"
             ]
    end

    # Controls: A's press alone is written as before.
    test "#{surface} #{of_name}: with no unheard save, A's add and remove are written", c do
      schema(c, @of)
      store(c, ~w(r1 r2 r3))
      a = tab(c, @surface)
      op(a, "remove_row", %{"index" => "0"})
      assert eventually(fn -> keys(c, @known) == ["r2", "r3"] end)
      op(a, "add_row")
      assert eventually(fn -> keys(c, @known) == ["r2", "r3", :new] end)
    end
  end
end
