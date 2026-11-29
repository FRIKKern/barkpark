defmodule BarkparkWeb.Studio.RowAtDrawTest do
  @moduledoc """
  task-a9d2941b9310bf0b (#29349 review, T5), part one: each keyless row's
  place count (`RowAt`), drawn as `_bp_row_at[]` outside the editor
  wrappers. The count goes up where A's side put another row (A's removal,
  an undo), not on A's own post, and it stays on the socket at a join.
  Reading it against a removal is part two.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  alias Barkpark.Content
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.Handlers.RowMounts
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  @moduletag :studio_live

  setup %{conn: conn} do
    c = setup_doc(conn)

    row = %{
      "type" => "composite",
      "name" => "row",
      "title" => "Row",
      "fields" => [
        %{"name" => "rt", "title" => "rt", "type" => "richText"},
        %{"name" => "note", "title" => "Note", "type" => "string"}
      ]
    }

    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      %{"name" => "rows", "title" => "Rows", "type" => "arrayOf", "of" => [row]}
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "RowAt", "visibility" => "public", "fields" => fields},
        "production"
      )

    c
  end

  defp row(key, text, note) do
    r = %{"_type" => "row", "rt" => [block("b#{note}", text)], "note" => note}
    if key, do: Map.put(r, "_key", key), else: r
  end

  defp store(c, rows) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"rows" => rows}},
        "production"
      )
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

  # The counts the page posts, as drawn now.
  defp row_at(view) do
    ~r/name="_bp_row_at\[\]" value="([^"]*)"/
    |> Regex.scan(render(view))
    |> Enum.map(fn [_, v] -> v end)
  end

  defp marks(a),
    do:
      for(
        {:keyless, prefix, n, _path, _digest} <-
          :sys.get_state(a.pid).socket.assigns[:editor_rt_removed] || MapSet.new(),
        do: {prefix, n}
      )

  defp removes(a, index) do
    EditorPost.press(a, "array_op", %{
      "action" => "remove_row",
      "field" => "rows",
      "path" => "doc[rows]",
      "index" => to_string(index)
    })
  end

  defp undo(c, a) do
    mark = %{PostIdentity.key() => PostIdentity.value("production", c.type, c.id)}
    render_hook(a, "desk-undo", Map.put(mark, "redo", false))
  end

  # The count drawn for `prefix`; none drawn fails (nil > 0 holds in Erlang).
  defp count(view, prefix) do
    Enum.find_value(row_at(view), fn v ->
      case String.split(v, "|") do
        [^prefix, n] -> String.to_integer(n)
        _ -> nil
      end
    end) || flunk("no place count drawn for #{prefix}: #{inspect(row_at(view))}")
  end

  for surface <- [:desk, :studio] do
    test "#{surface}: each keyless row draws its place count; a keyed row none", c do
      store(c, [row(nil, "pee", "p"), row(nil, "queue", "q"), row("r2", "three", "n3")])
      a = tab(c, unquote(surface))

      assert row_at(a) == ["doc[rows][0]|0", "doc[rows][1]|0"]
    end

    test "#{surface}: A's removal marks the row and the page draws the place's new count", c do
      # Q draws P's very values but the note: no remount comes for the rich text.
      store(c, [row(nil, "same", "p"), row(nil, "same", "q"), row("r2", "three", "n3")])
      a = tab(c, unquote(surface))
      removes(a, 0)
      assert eventually(fn -> length(stored(c)["rows"]) == 2 end)

      assert marks(a) == [{"doc[rows][0]", 0}]
      assert count(a, "doc[rows][0]") > 0
      refute "doc[rows][1]|0" in row_at(a)
    end

    test "#{surface}: two rows of the very same values; A removes the first: the count still moves",
         c do
      store(c, [row(nil, "same", "p"), row(nil, "same", "p"), row("r2", "three", "n3")])
      a = tab(c, unquote(surface))
      removes(a, 0)
      assert eventually(fn -> length(stored(c)["rows"]) == 2 end)

      # The row now at 0 holds the very values P held: only the removal counts.
      assert count(a, "doc[rows][0]") == 1
    end

    test "#{surface}: A's own post moves no count", c do
      store(c, [row(nil, "pee", "p"), row(nil, "queue", "q")])
      a = tab(c, unquote(surface))

      a
      |> element("#editor-form")
      |> render_change(%{
        "_target" => ["doc", "rows", "0", "note"],
        "doc" => %{
          "title" => "T0",
          "rows" => %{
            "0" => %{"_type" => "row", "rt" => "<p>pee</p>", "note" => "p A"},
            "1" => %{"_type" => "row", "rt" => "<p>queue</p>", "note" => "q"}
          }
        }
      })

      assert eventually(fn -> hd(stored(c)["rows"])["note"] == "p A" end)
      assert row_at(a) == ["doc[rows][0]|0", "doc[rows][1]|0"]
    end

    test "#{surface}: the join carries the remount counts only", c do
      store(c, [row(nil, "pee", "p"), row(nil, "queue", "q"), row("r2", "three", "n3")])
      a = tab(c, unquote(surface))
      removes(a, 0)
      assert eventually(fn -> length(stored(c)["rows"]) == 2 end)

      [_, json] = Regex.run(~r/data-bp-row-mounts="([^"]*)"/, render(a))
      sent = json |> String.replace("&quot;", ~s(")) |> Jason.decode!()

      assert sent != %{} and Enum.all?(Map.keys(sent), &String.starts_with?(&1, "doc["))
      assert RowMounts.parse(Jason.encode!(sent)) == sent
    end
  end

  test "desk: an undo that brings the row back ends its mark and moves the count again", c do
    store(c, [row(nil, "pee", "p"), row(nil, "queue", "q"), row("r2", "three", "n3")])
    a = tab(c, :desk)
    removes(a, 0)
    assert eventually(fn -> length(stored(c)["rows"]) == 2 end)
    after_removal = count(a, "doc[rows][0]")
    assert marks(a) == [{"doc[rows][0]", 0}]

    undo(c, a)
    assert eventually(fn -> length(stored(c)["rows"]) == 3 end)

    assert marks(a) == []
    assert count(a, "doc[rows][0]") > after_removal
  end
end
