defmodule BarkparkWeb.Studio.NestedRowRichTextMovedMountTest do
  @moduledoc """
  task-7955122ee0f2522c (#29390 review). A types in the rich text of an
  item inside an outer row; B moves the outer rows inside A's 500 ms
  debounce. The inner editor's ids took the item's `_key` for its own place
  but kept the outer row's index (`CompositeField.rt_input_id/3`), so B's
  outer move gave it a new id: the page drew a new editor from the form's
  text, A's last words were gone from the page, and A's next keystroke
  saved over them with no banner.

  The editor sits in a `phx-update="ignore"` wrapper; the page keeps an
  element whose id it still has. Each row on the path is named by its own
  `_key` now, where the key is its row's alone, so the wrapper keeps its id
  wherever the outer row goes (`RowRichTextMovedMountTest` for one level).
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  alias Barkpark.Content
  alias BarkparkWeb.Studio.StudioLive.RejoinForm

  @moduletag :studio_live

  setup %{conn: conn} = ctx do
    c = setup_doc(conn)

    item = %{
      "type" => "composite",
      "name" => "item",
      "title" => "Item",
      "fields" => [%{"name" => "rt", "title" => "rt", "type" => "richText"}]
    }

    section = %{
      "type" => "composite",
      "name" => "section",
      "title" => "Section",
      "fields" => [
        %{"name" => "heading", "title" => "Heading", "type" => "string"},
        %{"name" => "items", "title" => "Items", "type" => "arrayOf", "of" => item}
      ]
    }

    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      %{
        "name" => "sections",
        "title" => "Sections",
        "type" => "arrayOf",
        "of" => if(ctx[:shape] == :list, do: [section], else: section)
      }
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Nested", "visibility" => "public", "fields" => fields},
        "production"
      )

    c
  end

  defp item(key, text), do: %{"_type" => "item", "_key" => key, "rt" => [block("b" <> key, text)]}

  defp section(key, items, section_key \\ :keyed) do
    s = %{"_type" => "section", "heading" => "h" <> key, "items" => items}
    if section_key == :keyed, do: Map.put(s, "_key", key), else: s
  end

  defp store(c, sections) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"sections" => sections}},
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

  defp list_path(c, :desk), do: "#{c.root}/_desk/#{c.type}"
  defp list_path(c, :studio), do: "#{c.root}/#{c.type}"
  defp doc_path(c, :desk), do: "#{c.root}/_desk/#{c.type};#{c.id}"
  defp doc_path(c, :studio), do: "#{c.root}/#{c.type}/#{c.id}"

  # The page's join params as `BarkparkFormConnectParams` sends them, with
  # `ids` as given.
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

  defp by_text(mounts), do: Map.new(mounts, fn {t, w, h} -> {t, {w, h}} end)
  defp texts(mounts), do: Enum.map(mounts, &elem(&1, 0))

  for shape <- [:map, :list], surface <- [:desk, :studio] do
    @surface surface
    @shape shape

    @tag shape: shape
    test "#{shape}-of #{surface}: B moves the outer rows; each inner editor keeps its ids", c do
      store(c, [section("s1", [item("i1", "one")]), section("s2", [item("i2", "two")])])
      a = tab(c, @surface)
      before = mounts(a)
      assert length(before) == 2, "the page draws an editor per item: #{inspect(before)}"

      store(c, [section("s2", [item("i2", "two")]), section("s1", [item("i1", "one")])])
      assert eventually(fn -> texts(mounts(a)) == Enum.reverse(texts(before)) end)

      # Before: each inner wrapper's id carried its section's index.
      assert by_text(mounts(a)) == by_text(before),
             "before #{inspect(before)}, after #{inspect(mounts(a))}"

      ids = Enum.flat_map(mounts(a), fn {_t, w, h} -> [w, h] end)
      assert ids == Enum.uniq(ids)
    end

    # The deploy: a page drawn before (`ids: "rows"`, its inner ids under
    # the outer index) rejoins and is drawn so again, so its editors keep
    # what was typed while the socket was down; one drawn now keeps its ids.
    @tag shape: shape
    test "#{shape}-of #{surface}: a page drawn before rejoins after the deploy: its inner ids keep the outer index",
         c do
      store(c, [section("s1", [item("i1", "one")]), section("s2", [item("i2", "two")])])
      a = tab(c, @surface)
      assert ids_attr(a) == ["languages"]

      old = rejoined(c, @surface, join_params(a, "rows"))
      [{_, w1, h1}, {_, w2, h2}] = mounts(old)

      if @surface == :studio or @shape == :list do
        assert w1 =~ ~r/-sections-0-items-k\d+-/ and w2 =~ ~r/-sections-1-items-k\d+-/
        assert h1 =~ ~r/-sections-0-items-k\d+-/ and h2 =~ ~r/-sections-1-items-k\d+-/
      end

      assert ids_attr(old) == ["rows"]

      again = rejoined(c, @surface, join_params(a, "dialogs"))
      assert mounts(again) == mounts(a)
      assert ids_attr(again) == ["dialogs"]
    end

    # Control: an outer row with no `_key` names no one row: its index, as
    # before; every id stays one element's.
    @tag shape: shape
    test "#{shape}-of #{surface} control: keyless outer rows keep their index in the ids, one element each",
         c do
      store(c, [
        section("s1", [item("i1", "one")], :keyless),
        section("s2", [item("i2", "two")], :keyless)
      ])

      a = tab(c, @surface)
      before = mounts(a)

      store(c, [
        section("s2", [item("i2", "two")], :keyless),
        section("s1", [item("i1", "one")], :keyless)
      ])

      assert eventually(fn -> texts(mounts(a)) == Enum.reverse(texts(before)) end)
      ids = Enum.flat_map(mounts(a), fn {_t, w, h} -> [w, h] end)
      assert ids == Enum.uniq(ids)
    end
  end
end
