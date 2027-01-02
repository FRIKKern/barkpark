defmodule BarkparkWeb.Studio.RowRichTextMovedMountTest do
  @moduledoc """
  task-3b4ece996f6d66fe. A types in a row's rich text; B moves the rows
  inside A's 500 ms debounce. A's words were saved, but A's page drew the
  moved row's editor again with the form's text from before them, so A saw
  them vanish and A's next keystroke saved over them, with no banner
  (headless Chrome: Studio map-of 3 of 3, Studio list-of and desk list-of).

  The editor sits in a `phx-update="ignore"` wrapper. The page keeps an
  element whose id it still has and draws a new one for a new id. The
  wrapper's id carried the row's index, so B's move gave the moved row's
  editor a new id. Each keyed row's rich text now keeps its ids wherever the
  row goes, as the desk's map-of dialog already did: the page moves the
  editor with what A typed in it. Another row under that place still gets a
  new editor (another key), and two rows that share a key are told apart
  by which copy each is (`SharedKeyRichTextMountTest`).

  A page drawn before this has its editors under the index ids. Its rejoin
  after the deploy sends no `ids`, so that socket draws them by index as
  the page has them, and the editors keep what was typed while the socket
  was down.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  alias Barkpark.Content
  alias BarkparkWeb.Studio.StudioLive.RejoinForm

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

  defp row(key, text),
    do: %{"_type" => "row", "_key" => key, "rt" => [block("b#{key}#{text}", text)], "note" => "n"}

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

  # Each row rich text wrapper the page draws, in order: {its row's key, the
  # wrapper's id, the id of the hidden input the editor writes}.
  defp mounts(view) do
    doc = view |> render() |> LazyHTML.from_fragment()
    attr = fn node, a -> List.first(LazyHTML.attribute(node, a)) end

    for w <- LazyHTML.query(doc, "#editor-form [data-pt-subfield]") do
      [owner] = Enum.to_list(LazyHTML.query(w, ~s(input[name="_bp_rt_owner[]"])))
      [hidden] = Enum.to_list(LazyHTML.query(w, ~s(input[id^="bp-rt-hidden-"])))
      [_name, key | _] = Jason.decode!(attr.(owner, "value"))
      {key, attr.(w, "id"), attr.(hidden, "id")}
    end
  end

  defp by_key(mounts), do: Map.new(mounts, fn {k, w, h} -> {k, {w, h}} end)

  for shape <- [:map, :list], surface <- [:desk, :studio] do
    @shape shape
    @surface surface

    test "#{shape}-of #{surface}: B's move keeps each row's editor (its ids go with the row)",
         c do
      schema(c, if(@shape == :map, do: @row, else: [@row]))
      store(c, [row("r1", "one"), row("r2", "three")])
      a = tab(c, @surface)
      before = mounts(a)
      assert Enum.map(before, &elem(&1, 0)) == ["r1", "r2"]

      store(c, [row("r2", "three"), row("r1", "one")])
      assert eventually(fn -> a |> mounts() |> Enum.map(&elem(&1, 0)) == ["r2", "r1"] end)

      assert by_key(mounts(a)) == by_key(before),
             "before #{inspect(before)}, after #{inspect(mounts(a))}"

      # Every id on the page stays one element's.
      ids = Enum.flat_map(mounts(a), fn {_k, w, h} -> [w, h] end)
      assert ids == Enum.uniq(ids)
    end
  end

  test "Studio: another row under a place gets a new editor", c do
    schema(c, @row)
    store(c, [row("r1", "one"), row("r2", "three")])
    a = tab(c, :studio)
    [{"r1", w1, _}, _] = mounts(a)

    store(c, [row("r3", "new"), row("r2", "three")])
    assert eventually(fn -> a |> mounts() |> Enum.map(&elem(&1, 0)) == ["r3", "r2"] end)
    [{"r3", w3, _}, _] = mounts(a)
    assert w3 != w1
  end

  test "Studio: two rows that share a key keep apart by their copy", c do
    schema(c, @row)
    store(c, [row("r1", "one"), row("r1", "copy")])
    a = tab(c, :studio)
    ids = Enum.flat_map(mounts(a), fn {_k, w, h} -> [w, h] end)
    assert length(ids) == 4
    assert ids == Enum.uniq(ids)
  end

  defp list_path(c, :desk), do: "#{c.root}/_desk/#{c.type}"
  defp list_path(c, :studio), do: "#{c.root}/#{c.type}"

  defp doc_path(c, :desk), do: "#{c.root}/_desk/#{c.type};#{c.id}"
  defp doc_path(c, :studio), do: "#{c.root}/#{c.type}/#{c.id}"

  # The page's join params as `BarkparkFormConnectParams` sends them; `ids`
  # false: as a page drawn before key ids sends them (no `data-bp-rt-ids`).
  defp join_params(a, ids?) do
    form = a |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("#editor-form")
    one = fn name -> List.first(LazyHTML.attribute(form, name)) end
    page = %{"doc" => one.("phx-value-_bp_doc"), "gen" => one.("data-bp-form-gen")}
    page = if r = one.("data-bp-row-mounts"), do: Map.put(page, "rows", r), else: page
    page = if ids?, do: Map.put(page, "ids", one.("data-bp-rt-ids")), else: page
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

  for {shape, surface} <- [map: :studio, list: :studio, list: :desk] do
    @shape shape
    @surface surface

    test "#{shape}-of #{surface}: a page drawn by index rejoins after the deploy: its ids are drawn by index",
         c do
      schema(c, if(@shape == :map, do: @row, else: [@row]))
      store(c, [row("r1", "one"), row("r2", "three")])
      a = tab(c, @surface)
      assert ids_attr(a) == ["languages"]

      old = rejoined(c, @surface, join_params(a, false))
      [{"r1", w1, h1}, {"r2", w2, h2}] = mounts(old)
      # The ids `CompositeField` drew before key ids: the row's index.
      assert w1 =~ ~r/rows-0-row-rt-\d+$/ and w2 =~ ~r/rows-1-row-rt-\d+$/
      assert h1 =~ ~r/rows-0-row-rt$/ and h2 =~ ~r/rows-1-row-rt$/
      # The page keeps drawing by index, so its next rejoin does too.
      assert ids_attr(old) == []
    end

    test "#{shape}-of #{surface}: a page drawn by key rejoins: its ids are kept", c do
      schema(c, if(@shape == :map, do: @row, else: [@row]))
      store(c, [row("r1", "one"), row("r2", "three")])
      a = tab(c, @surface)
      again = rejoined(c, @surface, join_params(a, true))
      assert mounts(again) == mounts(a)
      assert ids_attr(again) == ["languages"]
    end
  end
end
