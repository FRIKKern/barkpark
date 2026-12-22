defmodule BarkparkWeb.Studio.PickedReferenceKeptTest do
  @moduledoc """
  task-084d5e8471b6e403, without a browser: what stays on references when one
  of them is picked, picked again, added, removed, moved or duplicated. In a
  field, a list, an object and a row; in the desk and the classic view; with
  `:canonical_shape_writes` on and off. The whole document is compared.

    * A reference nobody touched stays as it is stored, also when the next
      press writes the whole list. The rows here all point at the same
      document, so only their `_key` tells them apart.
    * The one picked keeps its `_key` and its own keys. It is weak only where
      the schema says so, and waits for nothing (`Forms.PickedReference`): a
      document a strong field points at cannot be deleted.

  Each post is the page's own form as drawn, with one input changed.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Content.{Forms, ReferenceIntegrity}
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live
  @dataset "production"

  @lists [
    {"doc[refs]", ["refs"], :strong},
    {"doc[weak_refs]", ["weak_refs"], :weak},
    {"doc[box].refs", ["box", "refs"], :strong},
    {"doc[rows][1].refs", ["rows", 1, "refs"], :strong},
    {"doc[rows][1].weak_refs", ["rows", 1, "weak_refs"], :weak}
  ]

  @fields [
    {"doc[ref]", ["ref"], :strong},
    {"doc[weak_ref]", ["weak_ref"], :weak},
    {"doc[box].ref", ["box", "ref"], :strong},
    {"doc[box].weak_ref", ["box", "weak_ref"], :weak},
    {"doc[rows][1].ref", ["rows", 1, "ref"], :strong}
  ]

  setup %{conn: conn} do
    before = Application.get_env(:barkpark, :canonical_shape_writes)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, before) end)

    n = System.unique_integer([:positive])
    type = "picked_#{n}"
    strong = %{"type" => "reference", "refType" => type}
    field = fn name, decl -> Map.merge(decl, %{"name" => name, "title" => name}) end
    list = &%{"type" => "arrayOf", "of" => &1}

    references = [
      field.("ref", strong),
      field.("weak_ref", Map.put(strong, "weak", true)),
      field.("refs", list.(strong)),
      field.("weak_refs", list.(Map.put(strong, "weak", true)))
    ]

    object = %{"type" => "composite", "fields" => references}

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "#{type}_card",
          "title" => "Card",
          "kind" => "object",
          "fields" => references
        },
        @dataset
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Picked",
          "visibility" => "public",
          "fields" =>
            [field.("title", %{"type" => "string"}) | references] ++
              [
                field.("box", object),
                field.("rows", list.(object)),
                field.("text", %{
                  "type" => "richText",
                  "blocks" => %{"of" => [%{"name" => "#{type}_card"}]}
                })
              ]
        },
        @dataset
      )

    for id <- ["#{type}-a", "#{type}-b"] do
      {:ok, _} = Content.create_document(type, %{"doc_id" => id, "title" => id}, @dataset)
      {:ok, _} = Content.publish_document(id, type, @dataset)
    end

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "picked-" <> Ecto.UUID.generate()

    {:ok, _} =
      Auth.create_token(
        raw,
        "picked",
        @dataset,
        ~w(read write admin),
        Tenancy.get_default_workspace().id
      )

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     root: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio",
     scope: [workspace_id: ws.id, project_id: proj.id],
     type: type,
     id: "#{type}-doc",
     a: "#{type}-a",
     b: "#{type}-b"}
  end

  for view <- [:desk, :classic], on? <- [true, false] do
    describe "#{view}, canonical writes #{on?}:" do
      @describetag view: view, canonical: on?

      setup %{canonical: on?} do
        before = Application.get_env(:barkpark, :canonical_shape_writes)
        Application.put_env(:barkpark, :canonical_shape_writes, on?)
        on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, before) end)
      end

      for {name, path, kind} <- @fields do
        test "#{name}: same pick, pick, remove", c do
          one_reference(c, unquote(name), unquote(Macro.escape(path)), unquote(kind))
        end
      end

      for {name, path, kind} <- @lists do
        test "#{name}: pick, same pick, move, duplicate, add, remove", c do
          a_list(c, unquote(name), unquote(Macro.escape(path)), unquote(kind))
        end
      end

      test "doc[rows]: a pick in one row, then duplicate, move, add, remove", c do
        rows_of_objects(c)
      end

      test "a block of a text: a pick, a new row, saved", c do
        a_block(c)
      end
    end
  end

  # A's page still shows what was there when another editor (B) points a
  # reference elsewhere and gives it a key of its own. A saves the title.
  for {{name, path, _kind}, i} <- Enum.with_index(@fields ++ @lists) do
    test "#{name}: an unrelated save keeps another editor's reference", c do
      {name, path, i} = {unquote(name), unquote(Macro.escape(path)), unquote(i)}
      at = if String.ends_with?(name, "refs]") or name =~ ~r/refs$/, do: path ++ [0], else: path

      for on? <- [false, true], view <- [:desk, :classic] do
        Application.put_env(:barkpark, :canonical_shape_writes, on?)
        c = Map.merge(c, %{id: "#{c.type}-two-#{i}-#{on?}-#{view}", view: view})
        create(c, content(c))
        page = open(c)
        {drawn, marks} = {drawn(page), EditorPost.marks(page)}

        theirs = update_in(stored(c), access(at), &Map.merge(&1, %{"_ref" => c.b, "note" => "B"}))
        attrs = %{"doc_id" => "drafts." <> c.id, "title" => "Here", "content" => theirs}
        {:ok, _} = Content.upsert_document(c.type, attrs, @dataset, source: :api)
        render(page)

        post = drawn |> put_in(["doc", "title"], "Mine") |> Map.put("_target", ["doc", "title"])
        render_change(page, "autosave", EditorPost.named(page, post, marks))
        render_async(page, 5_000)

        {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
        assert {doc.title, doc.content} == {"Mine", theirs}, "#{view}, setting #{on?}"
      end
    end
  end

  test "a document picked in a strong field is in use: it cannot be deleted", c do
    for {{name, _path, kind}, i} <- Enum.with_index(@fields ++ lists_first_row()) do
      c = Map.merge(c, %{id: "#{c.type}-used-#{i}", view: :classic})
      create(c, content(c))
      view = open(c)
      change(view, name, c.b)
      {:ok, _} = Content.publish_document(c.id, c.type, @dataset)
      ids = c.b |> ReferenceIntegrity.referrers(@dataset, c.scope) |> Enum.map(& &1.id)
      assert c.id in ids == (kind == :strong), name
    end
  end

  # An id that reaches the save as text at the top level, where main kept a
  # weak reference weak on a strong field.
  test "a save of an id at the top level follows the same rule", c do
    create(c, %{"ref" => ref(c, nil), "weak_ref" => ref(c, nil)})
    {:ok, schema} = Content.resolve_schema(c.type, @dataset)

    for on? <- [false, true], {name, kind} <- [{"ref", :strong}, {"weak_ref", :weak}] do
      before = Application.get_env(:barkpark, :canonical_shape_writes)
      Application.put_env(:barkpark, :canonical_shape_writes, on?)
      {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
      was = doc.content[name]
      to = if was["_ref"] == c.a, do: c.b, else: c.a
      {:ok, same, _} = Forms.upsert_draft(doc, c.type, schema, %{name => was["_ref"]}, @dataset)
      assert same.content[name] == was
      {:ok, saved, _} = Forms.upsert_draft(same, c.type, schema, %{name => to}, @dataset)
      Application.put_env(:barkpark, :canonical_shape_writes, before)
      assert saved.content[name] == picked(was, to, kind)
    end
  end

  # ── a reference of its own ────────────────────────────────────────────────

  defp one_reference(c, name, path, kind) do
    create(c, content(c))
    view = open(c)
    want = stored(c)

    change(view, name, c.a)
    assert stored(c) == want, "the same document again"

    want = update_in(want, access(path), &picked(&1, c.b, kind))
    change(view, name, c.b)
    assert stored(c) == want, "another document"

    change(view, name, "")
    now = stored(c)
    assert get_in(now, access(path)) in [nil, ""]
    assert drop_at(now, path) == drop_at(want, path), "removed: the rest"
  end

  # ── a list ────────────────────────────────────────────────────────────────

  # Every press is made after a pick in another row, which is when the form
  # held the untouched rows without their keys.
  defp a_list(c, name, path, kind) do
    create(c, content(c))
    view = open(c)
    want = stored(c)
    [one, two, three] = get_in(want, access(path))

    one = picked(one, c.b, kind)
    change(view, "#{name}[0]", c.b)
    want = same!(c, want, path, [one, two, three], "pick")

    change(view, "#{name}[1]", c.a)
    want = same!(c, want, path, [one, two, three], "the same document again")

    press(view, name, "move_up", 1, two)
    want = same!(c, want, path, [two, one, three], "move")

    # The classic view has no Duplicate.
    {want, rows} =
      if c.view == :desk,
        do: duplicate(c, view, want, {name, path, kind}, [two, one, three]),
        else: {want, [two, one, three]}

    three = picked(three, c.b, kind)
    rows = List.replace_at(rows, -1, three)
    change(view, "#{name}[#{length(rows) - 1}]", c.b)
    want = same!(c, want, path, rows, "another pick")

    press(view, name, "add_row", nil, nil)
    added = c |> stored() |> get_in(access(path)) |> List.last()
    assert new_key?(added, rows)
    assert Map.delete(added, "_key") == %{"_type" => "reference"}
    want = same!(c, want, path, rows ++ [added], "add")

    # A new row is as it was before this: the id alone with the setting off.
    filled = if kind == :weak, do: %{"_ref" => c.b, "_weak" => true}, else: %{"_ref" => c.b}
    rows = rows ++ [if(c.canonical, do: Map.merge(added, filled), else: c.b)]
    change(view, "#{name}[#{length(rows) - 1}]", c.b)
    want = same!(c, want, path, rows, "pick in the added row")

    press(view, name, "remove_row", 0, two)
    rows = tl(rows)
    same!(c, want, path, rows, "remove a row")
  end

  defp duplicate(c, view, want, {name, path, kind}, [two | rest] = rows) do
    press(view, name, "duplicate_row", 0, two)
    copy = c |> stored() |> get_in(access(path)) |> Enum.at(1)
    assert new_key?(copy, rows)
    # A copy is weak only where the schema says so, as a pick is.
    like = if kind == :weak, do: two, else: Map.delete(two, "_weak")
    assert Map.delete(copy, "_key") == Map.delete(like, "_key")
    rows = [two, copy | rest]
    {same!(c, want, path, rows, "duplicate"), rows}
  end

  defp same!(c, want, path, rows, what) do
    want = put_in(want, access(path), rows)
    assert stored(c) == want, what
    want
  end

  # ── rows of objects ───────────────────────────────────────────────────────

  defp rows_of_objects(c) do
    create(c, content(c))
    view = open(c)
    want = stored(c)

    change(view, "doc[rows][1].ref", c.b)
    want = update_in(want, access(["rows", 1, "ref"]), &picked(&1, c.b, :strong))
    assert stored(c) == want, "pick"

    change(view, "doc[rows][1].refs[2]", c.b)
    want = update_in(want, access(["rows", 1, "refs", 2]), &picked(&1, c.b, :strong))
    assert stored(c) == want, "pick in a list in the row"

    [x, y] = want["rows"]
    press(view, "doc[rows]", "duplicate_row", 0, x)
    [_, copy, _] = stored(c)["rows"]
    assert keyless(copy) == keyless(x)
    assert keys(copy) -- keys([x, y]) == keys(copy)
    assert stored(c) == %{want | "rows" => [x, copy, y]}, "duplicate"

    press(view, "doc[rows]", "move_up", 2, y)
    assert stored(c) == %{want | "rows" => [x, y, copy]}, "move"

    press(view, "doc[rows]", "add_row", nil, nil)
    assert [^x, ^y, ^copy, added] = stored(c)["rows"]
    assert new_key?(added, [x, y, copy])
    assert stored(c) == %{want | "rows" => [x, y, copy, added]}, "add"

    press(view, "doc[rows]", "remove_row", 0, x)
    assert stored(c) == %{want | "rows" => [y, copy, added]}, "remove"
  end

  # ── a block of a text, in its dialog ──────────────────────────────────────

  defp a_block(c) do
    object = Map.take(content(c), ~w(ref weak_ref refs weak_refs))
    card = Map.merge(object, %{"_type" => "#{c.type}_card", "_key" => "k2", "own" => "kept"})

    words = %{
      "_type" => "block",
      "_key" => "k1",
      "style" => "normal",
      "markDefs" => [],
      "children" => [%{"_type" => "span", "_key" => "s1", "text" => "Words", "marks" => []}]
    }

    create(c, %{"text" => [words, card]})
    view = open(c)
    EditorPost.push(view, "pt-block-open", %{"field" => "text", "key" => "k2"})
    form = "#bp-object-dialog-form-k2"

    change(view, "doc[__object].refs[0]", c.b, form)

    EditorPost.press(view, "object-dialog-array-op", %{
      "action" => "add_row",
      "path" => "doc[__object].refs"
    })

    change(view, "doc[__object].ref", c.b, form)
    view |> form(form) |> render_submit()

    assert [^words, saved] = stored(c)["text"]
    [one, two, three] = card["refs"]
    added = List.last(saved["refs"])
    assert new_key?(added, card["refs"])

    assert saved == %{
             card
             | "ref" => picked(card["ref"], c.b, :strong),
               "refs" => [picked(one, c.b, :strong), two, three, added]
           }
  end

  # ── the document ──────────────────────────────────────────────────────────

  defp ref(c, key) do
    stored = %{
      "_type" => "reference",
      "_ref" => c.a,
      "_weak" => true,
      "_strengthenOnPublish" => %{"type" => "not-this-type"},
      "note" => "of #{key}"
    }

    if key, do: Map.put(stored, "_key", key), else: stored
  end

  defp content(c) do
    object = fn at ->
      %{
        "ref" => ref(c, nil),
        "weak_ref" => ref(c, nil),
        "refs" => for(i <- 1..3, do: ref(c, "#{at}#{i}")),
        "weak_refs" => for(i <- 1..3, do: ref(c, "#{at}w#{i}"))
      }
    end

    rows =
      for key <- ["x", "y"],
          do: Map.merge(object.(key), %{"_key" => key, "own" => %{"deep" => [key]}})

    Map.merge(object.("t"), %{"box" => Map.put(object.("b"), "own", "kept"), "rows" => rows})
  end

  # What a pick leaves: `Forms.PickedReference`, said again here.
  defp picked(ref, id, :weak), do: %{Map.delete(ref, "_strengthenOnPublish") | "_ref" => id}
  defp picked(ref, id, :strong), do: ref |> picked(id, :weak) |> Map.delete("_weak")

  defp lists_first_row, do: for({name, path, kind} <- @lists, do: {name <> "[0]", path, kind})

  defp new_key?(%{"_key" => key}, rows), do: is_binary(key) and key not in keys(rows)
  defp new_key?(_row, _rows), do: false

  defp keys(value) when is_list(value), do: Enum.flat_map(value, &keys/1)

  defp keys(%{} = value),
    do: List.wrap(value["_key"]) ++ (value |> Map.delete("_key") |> Map.values() |> keys())

  defp keys(_value), do: []

  defp keyless(value) when is_list(value), do: Enum.map(value, &keyless/1)

  defp keyless(%{} = value),
    do: value |> Map.delete("_key") |> Map.new(fn {k, v} -> {k, keyless(v)} end)

  defp keyless(value), do: value

  defp drop_at(content, path), do: content |> pop_in(access(path)) |> elem(1)

  defp access(path) do
    Enum.map(path, fn
      index when is_integer(index) -> Access.at(index)
      key -> key
    end)
  end

  defp create(c, content) do
    attrs = %{"doc_id" => "drafts." <> c.id, "title" => "Here", "content" => content}
    {:ok, _} = Content.upsert_document(c.type, attrs, @dataset, source: :api)
    assert stored(c) == content, "the store changed the fixture"
  end

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    doc.content
  end

  # ── the page ──────────────────────────────────────────────────────────────

  defp open(c) do
    path = if c.view == :desk, do: "_desk/#{c.type};#{c.id}", else: "#{c.type}/#{c.id}"
    {:ok, view, _html} = live(c.conn, "#{c.root}/#{path}")
    render_async(view, 5_000)
    assert Enum.any?(1..300, fn _ -> has_element?(view, "#editor-form") or wait() end)
    view
  end

  defp wait, do: Process.sleep(10) && false

  # What the page's form holds, as its browser would post it.
  defp drawn(view) do
    form = view |> element("#editor-form") |> render() |> LazyHTML.from_fragment()

    for input <- LazyHTML.query(form, "input[name], textarea[name]"),
        LazyHTML.attribute(input, "disabled") == [],
        [name] = LazyHTML.attribute(input, "name") do
      {name, List.first(LazyHTML.attribute(input, "value")) || LazyHTML.text(input)}
    end
    |> URI.encode_query()
    |> Plug.Conn.Query.decode()
  end

  # The form as the page drew it, its input `name` now holding `value`: named
  # and nested as the browser's post is.
  defp change(view, name, value, form \\ "#editor-form") do
    post = Plug.Conn.Query.decode(URI.encode_query([{name, value}]))
    view |> form(form) |> render_change(Map.put(post, "_target", target(name)))
    render_async(view, 5_000)
  end

  # The changed input as LiveView hands it on (`Channel.decode_merge_target/1`):
  # the keys on the way to it, as Plug reads the name.
  defp target(name), do: name |> Plug.Conn.Query.decode() |> steps()

  defp steps(%{} = map), do: with([{key, rest}] <- Map.to_list(map), do: [key | steps(rest)])
  defp steps(_value), do: []

  defp press(view, list, action, index, row) do
    params = %{"action" => action, "path" => list, "index" => index && to_string(index)}
    EditorPost.press(view, "array_op", Map.put(params, "key", row && row["_key"]))
    render_async(view, 5_000)
  end
end
