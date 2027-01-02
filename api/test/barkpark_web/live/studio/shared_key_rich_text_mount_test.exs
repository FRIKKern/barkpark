defmodule BarkparkWeb.Studio.SharedKeyRichTextMountTest do
  @moduledoc """
  task-11d684cdb7f6fdaa (#29390 review). A types in a keyed row's rich
  text; inside A's 500 ms debounce B's save adds, drops or moves a row with
  the same `_key` (an API write, an import, legacy data). The editor's ids
  named the row by its key while the key was its alone and by its index
  once another row had it too, so B's save gave A's editor a new id: the
  page drew a new editor from the form's text, and A's last words were gone
  with no banner.

  The editor sits in a `phx-update="ignore"` wrapper; the page keeps an
  element whose id it still has. A key rows share is told apart by which
  copy of it the row is (`CompositeField.row_token/3`), the first copy
  under the id the key has alone. So a copy B adds, drops or moves after
  A's row leaves A's editor be, and one B adds in front takes A's editor
  with A's words, which A's next post stores in that copy of the row.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  alias Barkpark.Content
  alias BarkparkWeb.Studio.StudioLive.RejoinForm

  @moduletag :studio_live

  setup %{conn: conn} = ctx do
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
      %{
        "name" => "rows",
        "title" => "Rows",
        "type" => "arrayOf",
        "of" => if(ctx[:shape] == :list, do: [row], else: row)
      }
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Rows", "visibility" => "public", "fields" => fields},
        "production"
      )

    c
  end

  defp row(key, text),
    do: %{"_type" => "row", "_key" => key, "rt" => [block("b" <> text, text)], "note" => "n"}

  defp store(c, rows) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"rows" => rows}},
        "production"
      )
  end

  defp doc_path(c, :desk), do: "#{c.root}/_desk/#{c.type};#{c.id}"
  defp doc_path(c, :studio), do: "#{c.root}/#{c.type}/#{c.id}"
  defp list_path(c, :desk), do: "#{c.root}/_desk/#{c.type}"
  defp list_path(c, :studio), do: "#{c.root}/#{c.type}"

  defp tab(c, surface) do
    {:ok, view, _html} = live(c.conn, doc_path(c, surface), on_error: :warn)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  # Each rich text wrapper the page draws, in order: {its text, the
  # wrapper's id, the id of the hidden input the editor writes}.
  defp mounts(view) do
    doc = view |> render() |> LazyHTML.from_fragment()
    attr = fn node, a -> List.first(LazyHTML.attribute(node, a)) end

    for w <- LazyHTML.query(doc, "#editor-form [data-pt-subfield]") do
      [hidden] = Enum.to_list(LazyHTML.query(w, ~s(input[id^="bp-rt-hidden-"])))
      {attr.(hidden, "value"), attr.(w, "id"), attr.(hidden, "id")}
    end
  end

  defp ids_of(mounts, text), do: for({t, w, h} <- mounts, t =~ text, do: {w, h})
  defp texts(mounts), do: Enum.map(mounts, &elem(&1, 0))

  # B's save, and A's page drawing it.
  defp b_saves(c, a, rows) do
    store(c, rows)
    assert eventually(fn -> length(mounts(a)) == length(rows) end)
  end

  defp unique_ids?(mounts) do
    ids = Enum.flat_map(mounts, fn {_t, w, h} -> [w, h] end)
    ids == Enum.uniq(ids)
  end

  # The criterion's two (Studio map-of, desk list-of), Studio list-of, and
  # the desk's map-of dialog (`id_base`, task-65892f12368a60c3).
  for {shape, surface} <- [map: :studio, list: :desk, list: :studio, map: :desk] do
    @surface surface

    @tag shape: shape
    test "#{shape}-of #{surface}: B adds a copy of A's row's key after it: A's editor keeps its ids",
         c do
      store(c, [row("k", "one"), row("x", "two")])
      a = tab(c, @surface)
      [mine] = ids_of(mounts(a), "one")

      b_saves(c, a, [row("k", "one"), row("k", "copy"), row("x", "two")])

      # Before: the key's id while it was the row's alone, its index after.
      assert ids_of(mounts(a), "one") == [mine], inspect(mounts(a))
      assert unique_ids?(mounts(a))
    end

    @tag shape: shape
    test "#{shape}-of #{surface}: B drops the copy after A's row: A's editor keeps its ids", c do
      store(c, [row("k", "one"), row("k", "copy"), row("x", "two")])
      a = tab(c, @surface)
      [mine] = ids_of(mounts(a), "one")

      b_saves(c, a, [row("k", "one"), row("x", "two")])

      assert ids_of(mounts(a), "one") == [mine], inspect(mounts(a))
    end

    @tag shape: shape
    test "#{shape}-of #{surface}: B moves another row from in front of A's shared-key row: A's editor keeps its ids",
         c do
      store(c, [row("x", "two"), row("k", "one"), row("k", "copy")])
      a = tab(c, @surface)
      [mine] = ids_of(mounts(a), "one")

      b_saves(c, a, [row("k", "one"), row("k", "copy"), row("x", "two")])
      assert eventually(fn -> hd(texts(mounts(a))) =~ "one" end)

      assert ids_of(mounts(a), "one") == [mine], inspect(mounts(a))
      assert unique_ids?(mounts(a))
    end

    # A copy put in front of A's row takes the first copy's id, so the
    # page keeps A's editor, with A's words, in that copy's place; A's next
    # post stores them there.
    @tag shape: shape
    test "#{shape}-of #{surface}: B adds a copy in front of A's row: A's editor stays on the page",
         c do
      store(c, [row("k", "one"), row("x", "two")])
      a = tab(c, @surface)
      [{w, h}] = ids_of(mounts(a), "one")

      b_saves(c, a, [row("k", "copy"), row("k", "one"), row("x", "two")])

      assert {w, h} in Enum.map(mounts(a), fn {_t, w, h} -> {w, h} end), inspect(mounts(a))
      assert unique_ids?(mounts(a))
    end
  end

  # The deploy: a page drawn before (`ids: "paths"`, a shared key by its
  # index) rejoins and is drawn so again; one drawn now keeps its ids.
  for {shape, surface} <- [map: :studio, list: :desk] do
    @surface surface

    @tag shape: shape
    test "#{shape}-of #{surface}: a page drawn before rejoins after the deploy: a shared key keeps its index",
         c do
      store(c, [row("k", "one"), row("k", "copy")])
      a = tab(c, @surface)
      assert ids_attr(a) == ["languages"]

      old = rejoined(c, @surface, join_params(a, "paths"))
      [{_, w0, h0}, {_, w1, h1}] = mounts(old)
      assert w0 =~ ~r/rows-0-row-rt/ and w1 =~ ~r/rows-1-row-rt/
      assert h0 =~ ~r/rows-0-row-rt/ and h1 =~ ~r/rows-1-row-rt/
      assert ids_attr(old) == ["paths"]

      again = rejoined(c, @surface, join_params(a, "dialogs"))
      assert mounts(again) == mounts(a)
      assert ids_attr(again) == ["dialogs"]
    end
  end

  # The desk's map-of dialog names a unique key's inputs by it
  # (`rows[_key=="k"]`); a page drawn before a shared key was told apart
  # there too (`ids: "copies"`) drew it by index, and is drawn so again.
  @tag shape: :map
  test "map-of desk: a page drawn before rejoins after the deploy: a shared key keeps its index in the dialog",
       c do
    store(c, [row("k", "one"), row("k", "copy")])
    a = tab(c, :desk)
    assert ids_attr(a) == ["languages"]

    old = rejoined(c, :desk, join_params(a, "copies"))
    [{_, w0, h0}, {_, w1, h1}] = mounts(old)
    assert w0 =~ "rows[0].rt" and w1 =~ "rows[1].rt", inspect(mounts(old))
    assert h0 =~ "rows[0].rt" and h1 =~ "rows[1].rt"
    assert ids_attr(old) == ["copies"]

    again = rejoined(c, :desk, join_params(a, "dialogs"))
    assert mounts(again) == mounts(a)
    assert ids_attr(again) == ["dialogs"]
  end

  defp join_params(a, ids) do
    form = a |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("#editor-form")
    one = fn name -> List.first(LazyHTML.attribute(form, name)) end
    page = %{"doc" => one.("phx-value-_bp_doc"), "gen" => one.("data-bp-form-gen"), "ids" => ids}
    page = if r = one.("data-bp-row-mounts"), do: Map.put(page, "rows", r), else: page
    %{"_mounts" => 1, "_bp_form" => page}
  end

  # A new socket as a rejoin's first patch reads it (`RejoinFormGenTest`).
  defp rejoined(c, surface, params) do
    {:ok, view, _} = live(c.conn, list_path(c, surface), on_error: :warn)

    flags =
      %{editor_rejoined?: true, editor_rejoin_form: RejoinForm.from_params(params)}
      |> Map.merge(if surface == :desk, do: %{desk_rejoin?: true}, else: %{})

    :sys.replace_state(view.pid, fn state ->
      update_in(state.socket.assigns, &Map.merge(&1, flags))
    end)

    render_patch(view, doc_path(c, surface))
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  defp ids_attr(view),
    do:
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#editor-form")
      |> LazyHTML.attribute("data-bp-rt-ids")
end
