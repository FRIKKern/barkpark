defmodule BarkparkWeb.Studio.ArrayOfOnePlainMemberTest do
  @moduledoc """
  An array declared with a LIST of one plain member,
  `"of" => [%{"type" => "string"}]` (Sanity's shape), edits like the single
  member `"of" => %{"type" => "string"}` (task-7655868c8b346c43).

  Before, the editor read the list as named object members: a stored string
  row was drawn read-only, "Add item" made `{"_key": …, "_type": "string"}`
  with no input, and that object was saved where a string belongs.

  An object already stored in such a list still opens, and is saved back as
  it was.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"
  @junk %{"_key" => "k1", "_type" => "string"}

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "aop_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "AOP #{type}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "tags",
              "title" => "Tags",
              "type" => "arrayOf",
              "of" => [%{"type" => "string"}]
            },
            %{
              "name" => "box",
              "title" => "Box",
              "type" => "composite",
              "fields" => [
                %{"name" => "notes", "type" => "arrayOf", "of" => [%{"type" => "text"}]}
              ]
            },
            %{
              "name" => "items",
              "title" => "Items",
              "type" => "arrayOf",
              "of" => [
                %{
                  "type" => "composite",
                  "name" => "item",
                  "fields" => [
                    %{"name" => "notes", "type" => "arrayOf", "of" => [%{"type" => "string"}]}
                  ]
                }
              ]
            }
          ]
        },
        @dataset
      )

    for {id, tags} <- [{"aop-plain-#{n}", ["a"]}, {"aop-junk-#{n}", [@junk, "b"]}] do
      {:ok, _} =
        Content.create_document(
          type,
          %{"doc_id" => id, "title" => "Here", "content" => %{"tags" => tags}},
          @dataset
        )
    end

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "aop-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "aop", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok, conn: conn, root: root, type: type, plain: "aop-plain-#{n}", junk: "aop-junk-#{n}"}
  end

  defp studio(c, id) do
    {:ok, view, _html} = live(c.conn, "#{c.root}/#{c.type}/#{id}")
    view
  end

  defp desk(c, id) do
    {:ok, view, _html} = live(c.conn, "#{c.root}/_desk/#{c.type};#{id}")
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)
    view
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp stored(c, id) do
    {doc, _draft?, _published?} = Content.fetch_doc_with_draft(c.type, id, @dataset)
    {doc.title, (doc.content || %{})["tags"]}
  end

  defp change(view, target, doc) do
    view |> element("#editor-form") |> render_change(%{"_target" => target, "doc" => doc})
  end

  for {name, open} <- [{"the old Studio", :studio}, {"the desk", :desk}] do
    test "#{name}: a stored string is a text input, and Add makes another", c do
      view = unquote(open)(c, c.plain)

      assert has_element?(
               view,
               ~s(#editor-form input[type="text"][name="doc[tags][0]"][value="a"])
             )

      refute has_element?(view, ~s(#editor-form [data-field-name="tags"] [data-structured-value]))

      BarkparkWeb.EditorPost.press_on(
        view,
        element(view, ~s(#editor-form button.bp-array-btn-add[phx-value-field="tags"]))
      )

      assert has_element?(view, ~s(#editor-form input[type="text"][name="doc[tags][1]"]))
      refute has_element?(view, ~s(#editor-form [data-field-name="tags"] [data-structured-value]))
    end
  end

  test "typing alpha in the new row stores a string, not an object", c do
    view = studio(c, c.plain)

    BarkparkWeb.EditorPost.press_on(
      view,
      element(view, ~s(#editor-form button.bp-array-btn-add[phx-value-field="tags"]))
    )

    change(view, ["doc", "tags", "1"], %{
      "title" => "Here",
      "tags" => %{"0" => "a", "1" => "alpha"}
    })

    assert stored(c, c.plain) == {"Here", ["a", "alpha"]}
  end

  test "a list of one plain member inside an object is a text input too", c do
    view = studio(c, c.plain)

    BarkparkWeb.EditorPost.press_on(
      view,
      element(view, ~s(#editor-form button.bp-array-btn-add[phx-value-path="doc[box].notes"]))
    )

    assert has_element?(view, ~s(#editor-form [name="doc[box].notes[0]"]))
    refute has_element?(view, ~s(#editor-form [data-field-name="notes"] [data-structured-value]))
  end

  test "an object already stored in the list opens, and is saved back as it was", c do
    view = studio(c, c.junk)

    json = Jason.encode!(@junk)
    assert has_element?(view, ~s(#editor-form input[type="hidden"][name="doc[tags][0][_json]"]))
    assert has_element?(view, ~s(#editor-form input[type="text"][name="doc[tags][1]"][value="b"]))
    refute has_element?(view, ~s(#editor-form input[name="doc[tags][0]"]))

    # The whole form, as the browser posts it on a title change.
    change(view, ["doc", "title"], %{
      "title" => "Typed",
      "tags" => %{"0" => %{"_json" => json}, "1" => "b"}
    })

    assert stored(c, c.junk) == {"Typed", [@junk, "b"]}

    # The string row beside it is edited; the object stays.
    change(view, ["doc", "tags", "1"], %{
      "title" => "Typed",
      "tags" => %{"0" => %{"_json" => json}, "1" => "bee"}
    })

    assert stored(c, c.junk) == {"Typed", [@junk, "bee"]}
  end

  test "the stored object can be removed", c do
    view = studio(c, c.junk)

    BarkparkWeb.EditorPost.press_on(
      view,
      element(
        view,
        ~s(#editor-form [data-field-name="tags"] li[data-row-index="0"] button[phx-value-action="remove_row"])
      )
    )

    assert stored(c, c.junk) == {"Here", ["b"]}
  end

  # #26168 review: the post is the rendered form's own, as the browser sends
  # it. A kept row inside an object has a dotted name, which the dot-path fold
  # writes into the stored row; a stored list row is kept like an object.
  for {name, open} <- [{"the old Studio", :studio}, {"the desk", :desk}] do
    test "#{name}: a title edit leaves a kept row in an object, and a list row, as they were",
         c do
      odd = %{
        "tags" => [["a", "b"], @junk, "s"],
        "box" => %{"notes" => [%{"_key" => "in1", "_type" => "text"}, "n"]}
      }

      id = "aop-odd-#{System.unique_integer([:positive])}"

      {:ok, _} =
        Content.create_document(
          c.type,
          %{"doc_id" => id, "title" => "Here", "content" => odd},
          @dataset
        )

      view = unquote(open)(c, id)

      view
      |> form("#editor-form", %{"doc" => %{"title" => "Typed"}})
      |> render_change(%{"_target" => ["doc", "title"]})

      {doc, _draft?, _published?} = Content.fetch_doc_with_draft(c.type, id, @dataset)
      assert doc.title == "Typed"
      assert Map.take(doc.content, ["tags", "box"]) == odd
    end
  end

  # #26168 review: the hidden `_json` input exists only on a row that holds an
  # object or a list. Posted anywhere else it is not a kept row.
  test "a _json posted on a string row, or on no row, writes nothing there", c do
    view = studio(c, c.plain)
    forged = Jason.encode!(%{"_ref" => "x", "_type" => "reference"})

    change(view, ["doc", "title"], %{
      "title" => "Typed",
      "tags" => %{"0" => %{"_json" => forged}, "1" => %{"_json" => forged}}
    })

    assert {"Typed", ["a" | rest]} = stored(c, c.plain)
    refute Enum.any?(rest, &is_map/1)
  end

  # #26168 re-read: another editor's save moved or removed the kept row after
  # this page drew it. The page then posts the form it drew.
  describe "the page posts its old form after another save" do
    defp remote(c, tags) do
      {:ok, _} =
        Content.upsert_document(
          c.type,
          %{"doc_id" => c.junk, "title" => "Here", "content" => %{"tags" => tags}},
          @dataset
        )
    end

    defp old_form(view, c) do
      render(view)

      change(view, ["doc", "title"], %{
        "title" => "Typed",
        "tags" => %{"0" => %{"_json" => Jason.encode!(@junk)}, "1" => "b"}
      })

      stored(c, c.junk)
    end

    # The old form as the page posts it, with no row of the form drawn
    # since (`render_change/2` on the form adds those).
    defp stale(view, c, id, params) do
      render(view)
      mark = BarkparkWeb.Studio.StudioLive.PostIdentity.value(@dataset, c.type, id)

      params = Map.merge(params, %{"_target" => ["doc", "title"], "_bp_doc" => mark})
      render_change(view, "autosave", params)
    end

    test "the kept row moved: it is still in the list", c do
      view = studio(c, c.junk)
      remote(c, ["b", @junk])

      assert {"Typed", tags} = old_form(view, c)
      assert Enum.sort_by(tags, &is_map/1) == ["b", @junk]
    end

    test "the kept row was removed: no row comes back, and no empty row", c do
      view = studio(c, c.junk)
      remote(c, ["b"])

      assert {"Typed", tags} = old_form(view, c)
      refute @junk in tags
      refute nil in tags
      assert "b" in tags
    end

    test "the kept row's content changed: the newer content is kept", c do
      view = studio(c, c.junk)
      newer = Map.put(@junk, "note", "remote")
      remote(c, [newer, "b"])

      assert old_form(view, c) == {"Typed", [newer, "b"]}
    end

    # #26260: B put a row in front of the kept row, or between it and "b".
    # The page's old form held one row fewer, and the save wrote the kept
    # row, or "b", twice, and lost B's row. B's rows now stand, and A's
    # title is saved.
    for {label, theirs} <- [
          {"a kept row in front", [%{"_key" => "kx", "_type" => "string"}, @junk, "b"]},
          {"a string in front", ["z", @junk, "b"]},
          {"rows moved and inserted", [%{"_key" => "kx", "_type" => "string"}, "b", @junk]}
        ] do
      @theirs theirs

      test "B inserted #{label}: no row twice, B's rows kept", c do
        view = studio(c, c.junk)
        remote(c, @theirs)

        assert {"Typed", tags} = old_form(view, c)
        assert tags == @theirs
        assert Enum.uniq(tags) == tags
      end
    end

    # #26260 R2: B put "z" after the kept row, so it stayed at index 0 and
    # only the page's shorter list told the post was old. Read by index it
    # lost "z", or (folded into an object's list) wrote "b" twice.
    test "B inserted a string after the kept row: B's rows kept", c do
      view = studio(c, c.junk)
      remote(c, [@junk, "z", "b"])

      stale(view, c, c.junk, %{
        "doc" => %{
          "title" => "Typed",
          "tags" => %{"0" => %{"_json" => Jason.encode!(@junk)}, "1" => "b"}
        }
      })

      assert stored(c, c.junk) == {"Typed", [@junk, "z", "b"]}
    end

    test "in an object's list, B inserted a string after the kept row: B's rows kept", c do
      kept = %{"_key" => "in1", "_type" => "text"}
      id = "aop-box-#{System.unique_integer([:positive])}"

      notes = fn rows ->
        %{"doc_id" => id, "title" => "Here", "content" => %{"box" => %{"notes" => rows}}}
      end

      {:ok, _} = Content.create_document(c.type, notes.([kept, "b"]), @dataset)
      view = studio(c, id)
      {:ok, _} = Content.upsert_document(c.type, notes.([kept, "z", "b"]), @dataset)

      stale(view, c, id, %{
        "doc" => %{"title" => "Typed"},
        "doc[box].notes[0][_json]" => Jason.encode!(kept),
        "doc[box].notes[1]" => "b"
      })

      {doc, _draft?, _published?} = Content.fetch_doc_with_draft(c.type, id, @dataset)
      assert doc.title == "Typed"
      assert doc.content["box"]["notes"] == [kept, "z", "b"]
    end

    # #26260 R2: B moved the kept row and changed it. Matched by its `_key`,
    # the post is still an old one: no row twice.
    test "B moved the kept row and changed it: B's rows kept", c do
      view = studio(c, c.junk)
      theirs = [%{"_key" => "kx", "_type" => "string"}, "b", Map.put(@junk, "note", "remote")]
      remote(c, theirs)

      assert old_form(view, c) == {"Typed", theirs}
    end

    # #26260 R3: B put an item in front of A's item and "z" into its notes.
    # The fold writes A's item at its index now, 1; the page's rows are
    # counted there too, so the post is an old one: no "b" twice.
    test "B moved the kept row's keyed parent and inserted a note: B's rows kept", c do
      id = "aop-items-#{System.unique_integer([:positive])}"
      item = fn key, notes -> %{"_key" => key, "_type" => "item", "notes" => notes} end

      items = fn rows ->
        %{"doc_id" => id, "title" => "Here", "content" => %{"items" => rows}}
      end

      {:ok, _} = Content.create_document(c.type, items.([item.("pa", [@junk, "b"])]), @dataset)
      view = studio(c, id)
      theirs = [item.("pb", []), item.("pa", [@junk, "z", "b"])]
      {:ok, _} = Content.upsert_document(c.type, items.(theirs), @dataset)

      stale(view, c, id, %{
        "doc" => %{"title" => "Typed"},
        "doc[items][0]._key" => "pa",
        "doc[items][0]._type" => "item",
        "doc[items][0].notes[0][_json]" => Jason.encode!(@junk),
        "doc[items][0].notes[1]" => "b"
      })

      {doc, _draft?, _published?} = Content.fetch_doc_with_draft(c.type, id, @dataset)
      assert doc.title == "Typed"
      assert doc.content["items"] == theirs
    end

    # #26260 R3: two kept rows share a `_key`, neither moved. The second is
    # at its own index, so A's edit of the plain row after them is saved.
    test "two unchanged kept rows share a _key: the plain row's edit is saved", c do
      remote(c, [@junk, @junk, "b"])
      view = studio(c, c.junk)
      json = Jason.encode!(@junk)

      change(view, ["doc", "tags", "2"], %{
        "title" => "Here",
        "tags" => %{"0" => %{"_json" => json}, "1" => %{"_json" => json}, "2" => "bee"}
      })

      assert stored(c, c.junk) == {"Here", [@junk, @junk, "bee"]}
    end

    # #26260 R4: two kept rows share a `_key`, and B changed the second.
    # Neither moved, so each is read at its own index: A's edit of the
    # plain row is saved, and B's second row stands, not A's old copy.
    test "two kept rows share a _key and B changed the second: B's row kept", c do
      remote(c, [@junk, @junk, "b"])
      view = studio(c, c.junk)
      json = Jason.encode!(@junk)
      theirs = Map.put(@junk, "note", "remote")
      remote(c, [@junk, theirs, "b"])

      change(view, ["doc", "tags", "2"], %{
        "title" => "Here",
        "tags" => %{"0" => %{"_json" => json}, "1" => %{"_json" => json}, "2" => "bee"}
      })

      assert stored(c, c.junk) == {"Here", [@junk, theirs, "bee"]}
    end
  end
end
