defmodule BarkparkWeb.Studio.NestedRowItemIdMovedTest do
  @moduledoc """
  task-8fcca3149813ccb9 (#30690 review). Whether an array item is open is
  the browser's: the Studio's `<details>` (`JS.ignore_attributes("open")`)
  and the desk's item `<dialog>` (opened by `showModal()`) keep it on the
  element LiveView matches by id. An inner item's container id took its own
  `_key` but kept the outer row's index (`ArrayField.item_row_id/5`), so
  when B moved the outer rows, the item A had open got a new id: the page
  drew a new, closed element, and a desk dialog A was typing in closed.

  Each outer row on the path is named by its own `_key` now, where the key
  is its row's alone (as the rich text ids, task-7955122ee0f2522c). A page
  drawn before this keeps the outer indexes it drew when it rejoins after
  the deploy.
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
      "fields" => [%{"name" => "label", "title" => "Label", "type" => "string"}]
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

  defp item(key), do: %{"_type" => "item", "_key" => key, "label" => "l" <> key}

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

  defp list_path(c, :desk), do: "#{c.root}/_desk/#{c.type}"
  defp list_path(c, :studio), do: "#{c.root}/#{c.type}"
  defp doc_path(c, :desk), do: "#{c.root}/_desk/#{c.type};#{c.id}"
  defp doc_path(c, :studio), do: "#{c.root}/#{c.type}/#{c.id}"

  defp tab(c, surface) do
    {:ok, view, _html} = live(c.conn, doc_path(c, surface), on_error: :warn)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  # The container of each inner item (the `items` array's rows), with the
  # label its row holds: {label, id}. The desk's item dialog is the row id
  # with "-dialog".
  defp items(view) do
    doc = view |> render() |> LazyHTML.from_fragment()
    attr = fn node, a -> List.first(LazyHTML.attribute(node, a)) end

    for el <- LazyHTML.query(doc, ~s(#editor-form [id^="bp-item-items"])),
        id = attr.(el, "id"),
        not String.ends_with?(id, "-dialog") do
      [label] =
        el
        |> LazyHTML.query(~s(input[name$=".label"]))
        |> LazyHTML.attribute("value")
        |> Enum.take(1)

      {label, id}
    end
  end

  defp labels(found), do: Enum.map(found, &elem(&1, 0))
  defp ids(view), do: view |> render() |> LazyHTML.from_fragment() |> all_ids()

  defp all_ids(doc),
    do: doc |> LazyHTML.query("#editor-form [id]") |> LazyHTML.attribute("id")

  defp join_params(a, ids) do
    form = a |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("#editor-form")
    one = fn name -> List.first(LazyHTML.attribute(form, name)) end
    page = %{"doc" => one.("phx-value-_bp_doc"), "gen" => one.("data-bp-form-gen"), "ids" => ids}
    page = if r = one.("data-bp-row-mounts"), do: Map.put(page, "rows", r), else: page
    %{"_mounts" => 1, "_bp_form" => page}
  end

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

  for shape <- [:map, :list], surface <- [:desk, :studio] do
    @surface surface

    @tag shape: shape
    test "#{shape}-of #{surface}: B moves the outer rows; each inner item keeps its container id",
         c do
      store(c, [section("s1", [item("i1")]), section("s2", [item("i2")])])
      a = tab(c, @surface)
      before = items(a)
      assert labels(before) == ["li1", "li2"], "one container per inner item: #{inspect(before)}"

      store(c, [section("s2", [item("i2")]), section("s1", [item("i1")])])
      assert eventually(fn -> labels(items(a)) == ["li2", "li1"] end)

      # Before: each inner container's id carried its section's index, so the
      # item A had open was drawn anew, closed.
      assert Map.new(items(a)) == Map.new(before),
             "before #{inspect(before)}, after #{inspect(items(a))}"

      assert ids(a) == Enum.uniq(ids(a)), "every id is one element's"
    end

    # The deploy: a page drawn before (`ids: "dialogs"`, its inner item ids
    # under the outer index) rejoins and is drawn so again, so the items it
    # has open stay open; a page drawn now keeps its ids.
    @tag shape: shape
    test "#{shape}-of #{surface}: a page drawn before rejoins after the deploy: its inner item ids keep the outer index",
         c do
      store(c, [section("s1", [item("i1")]), section("s2", [item("i2")])])
      a = tab(c, @surface)
      assert ids_attr(a) == ["languages"]

      for older <- ~w(dialogs copies paths rows key) do
        old = rejoined(c, @surface, join_params(a, older))
        [{"li1", id1}, {"li2", id2}] = items(old)
        assert id1 =~ ~r/sections-0-items/ and id2 =~ ~r/sections-1-items/, older
        assert ids_attr(old) == [older]
      end

      again = rejoined(c, @surface, join_params(a, "items"))
      assert items(again) == items(a)
      assert ids_attr(again) == ["languages"]
    end

    # Control: an outer row with no `_key` names no one row: its index, as
    # before; every id stays one element's.
    @tag shape: shape
    test "#{shape}-of #{surface} control: keyless outer rows keep their index, one element per id",
         c do
      store(c, [
        section("s1", [item("i1")], :keyless),
        section("s2", [item("i2")], :keyless)
      ])

      a = tab(c, @surface)
      [{"li1", id1}, {"li2", id2}] = items(a)
      assert id1 =~ ~r/sections-0-items/ and id2 =~ ~r/sections-1-items/
      assert ids(a) == Enum.uniq(ids(a))
    end

    # Two outer rows that share a `_key` (a copy) are told apart by their
    # copy, as the rich text ids are (task-11d684cdb7f6fdaa).
    @tag shape: shape
    test "#{shape}-of #{surface}: outer rows sharing a key keep one element per id", c do
      store(c, [section("s1", [item("i1")]), section("s1", [item("i2")])])
      a = tab(c, @surface)
      assert labels(items(a)) == ["li1", "li2"]
      assert ids(a) == Enum.uniq(ids(a))
    end
  end
end
