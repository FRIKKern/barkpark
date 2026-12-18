defmodule BarkparkWeb.Studio.DeskTagsFieldTest do
  @moduledoc """
  WP8 (task-40c3d1205c9870c2): in the desk an array of strings with
  `options.layout: "tags"` is the TanStack Studio's tags input
  (`ArrayInputs.tsx` `TagsInput`): chips with "Remove <tag>", one input
  carrying the field's path as its id, Enter adds, the last tag removed
  unsets the field. The rig drives the keys in Chrome
  (string-arrays.spec.ts, tags-fast.spec.ts); here the presses are sent as
  the page's script sends them, with the document's mark.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy
  alias BarkparkWeb.EditorPost

  @dataset "production"
  @form "[data-pane-editing] #editor-form"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "tagpost_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Tag posts #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            # The rig's `post.tags` (barkpark-studio fixtures/barkpark-schema/post.json).
            %{
              "name" => "tags",
              "title" => "Tags",
              "type" => "arrayOf",
              "ordered" => true,
              "options" => %{"layout" => "tags"},
              "validation" => %{"max" => 3, "level" => "warning"},
              "of" => %{"type" => "string"}
            },
            %{
              "name" => "highlights",
              "title" => "Highlights",
              "type" => "arrayOf",
              "ordered" => true,
              "of" => %{"type" => "string"}
            },
            # Not arrays, though they carry the tags layout: not tags fields.
            %{
              "name" => "kicker",
              "title" => "Kicker",
              "type" => "string",
              "options" => %{"layout" => "tags"}
            },
            %{
              "name" => "lede",
              "title" => "Lede",
              "type" => "text",
              "options" => %{"layout" => "tags"}
            },
            # A legacy Sanity `array` is shown read-only: not a tags field.
            %{
              "name" => "legacy",
              "title" => "Legacy",
              "type" => "array",
              "of" => [%{"type" => "string"}],
              "options" => %{"layout" => "tags"}
            },
            # Texts with the tags layout are tags too, as TanStack's `Fields.tsx`
            # draws them; so is a member list of one text.
            %{
              "name" => "notes",
              "title" => "Notes",
              "type" => "arrayOf",
              "options" => %{"layout" => "tags"},
              "of" => %{"type" => "text"}
            },
            %{
              "name" => "labels",
              "title" => "Labels",
              "type" => "arrayOf",
              "options" => %{"layout" => "tags"},
              "of" => [%{"type" => "text"}]
            },
            # An array of objects, even with the tags layout, is not a tags field.
            %{
              "name" => "links",
              "title" => "Links",
              "type" => "arrayOf",
              "options" => %{"layout" => "tags"},
              "of" => %{
                "type" => "object",
                "fields" => [%{"name" => "label", "type" => "string"}]
              }
            },
            %{
              "name" => "seo",
              "title" => "SEO",
              "type" => "composite",
              "fields" => [
                %{"name" => "metaTitle", "type" => "string"},
                %{
                  "name" => "keywords",
                  "type" => "arrayOf",
                  "options" => %{"layout" => "tags"},
                  "of" => %{"type" => "string"}
                }
              ]
            },
            # The same object one level down, beside a sibling that stays.
            %{
              "name" => "outer",
              "title" => "Outer",
              "type" => "composite",
              "fields" => [
                %{"name" => "keep", "type" => "string"},
                %{
                  "name" => "seo",
                  "type" => "composite",
                  "fields" => [
                    %{"name" => "metaTitle", "type" => "string"},
                    %{
                      "name" => "keywords",
                      "type" => "arrayOf",
                      "options" => %{"layout" => "tags"},
                      "of" => %{"type" => "string"}
                    }
                  ]
                }
              ]
            }
          ]
        },
        @dataset
      )

    id = "tagpost-#{n}"

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => id,
          "title" => "Tagged",
          "tags" => ["fixture", "t0"],
          "highlights" => ["One", "Two"],
          "kicker" => "K",
          "lede" => "L",
          "legacy" => ["old"],
          "notes" => ["n1"],
          "labels" => ["l1"],
          "links" => [%{"_key" => "l1", "label" => "One"}],
          "seo" => %{"metaTitle" => "Meta", "keywords" => ["k1"]}
        },
        @dataset
      )

    {:ok, _} = Content.publish_document(id, type, @dataset)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "desk-tags-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "desk-tags", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok,
     conn: conn,
     type: type,
     id: id,
     desk: "#{root}/_desk/#{type};#{id}",
     studio: "#{root}/#{type}/#{id}"}
  end

  defp desk(c) do
    {:ok, view, _html} = live(c.conn, c.desk)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, @form) end)
    view
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  # What the store holds for the open document: its draft, else the published row.
  defp stored(c), do: stored_doc(c).content

  defp stored_doc(c) do
    {doc, _draft?, _published?} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    doc
  end

  defp chips(view) do
    html = view |> element(~s(#{@form} .field [data-field-name="tags"] .tags-box)) |> render()
    for [_, t] <- Regex.scan(~r/<span id="[^"]*" class="tag">([^<]*)<button/, html), do: t
  end

  # Enter in the input: the page's script puts the typed text on the field's
  # add button and presses it (bp-desk-tags.js).
  defp enter(view, text) do
    add = element(view, ~s(#{@form} [data-tags-add][phx-value-field="tags"]))
    render_click(add, Map.merge(EditorPost.mark(view), %{"value" => text}))
  end

  defp remove(view, tag) do
    EditorPost.press_on(view, element(view, ~s(#{@form} button[aria-label="Remove #{tag}"])))
  end

  test "the tags field is one input with the field's id, after a chip per tag", c do
    view = desk(c)
    assert has_element?(view, ~s(#{@form} .field .tags-box input.tags-input[id="tags"]))
    refute has_element?(view, ~s(#{@form} ol[id="tags"]))
    assert chips(view) == ["fixture", "t0"]
    assert has_element?(view, ~s(#{@form} .tags-box button[aria-label="Remove fixture"]))
    assert has_element?(view, ~s(#{@form} label[for="tags"]), "Tags")
    # The input posts nothing with the editor form: it belongs to no form.
    html = view |> element(~s(#{@form} input[id="tags"])) |> render()
    assert [_, form] = Regex.run(~r/\sform="([^"]+)"/, html)
    refute has_element?(view, ~s([id="#{form}"]))
    refute html =~ ~s(name=)
  end

  test "an empty tags field asks for a tag", c do
    id = c.id <> "-empty"
    {:ok, _} = Content.create_document(c.type, %{"doc_id" => id, "title" => "Bare"}, @dataset)
    view = desk(%{c | desk: String.replace(c.desk, ";" <> c.id, ";" <> id)})
    assert chips(view) == []

    assert has_element?(
             view,
             ~s(#{@form} input[id="tags"][placeholder="Enter tag and press ENTER…"])
           )
  end

  test "Enter adds the typed tag, trimmed, at the end, and stores a list of strings", c do
    view = desk(c)
    enter(view, "  alpha ")
    assert chips(view) == ["fixture", "t0", "alpha"]
    assert stored(c)["tags"] == ["fixture", "t0", "alpha"]
    # A blank Enter adds nothing and saves nothing.
    enter(view, "   ")
    assert stored(c)["tags"] == ["fixture", "t0", "alpha"]
  end

  test "tags entered one after another, before any answer, all land in order", c do
    view = desk(c)
    for tag <- ~w(one two three four), do: enter(view, tag)
    all = ~w(fixture t0 one two three four)
    assert chips(view) == all
    assert stored(c)["tags"] == all
  end

  test "× removes its tag; a × pressed on a list that has moved removes the tag it names", c do
    view = desk(c)
    remove(view, "fixture")
    assert stored(c)["tags"] == ["t0"]

    # A press built before the list was drawn again: index 1 named "t0",
    # which is now at 0. The tag it names goes, nothing else.
    enter(view, "x")

    EditorPost.press(view, "array_op", %{
      "action" => "remove_tag",
      "field" => "tags",
      "path" => "doc[tags]",
      "index" => "1",
      "value" => "t0"
    })

    assert stored(c)["tags"] == ["x"]
  end

  test "the last tag removed unsets the field: the stored document has no tags", c do
    view = desk(c)
    for tag <- ["fixture", "t0"], do: remove(view, tag)
    content = stored(c)
    refute Map.has_key?(content, "tags")
    assert content["highlights"] == ["One", "Two"]
    assert chips(view) == []
    # Then a tag is a list again.
    enter(view, "back")
    assert stored(c)["tags"] == ["back"]
  end

  test "inside an object, a tags field adds, and its last tag removed drops the key", c do
    view = desk(c)
    assert has_element?(view, ~s(#{@form} .tags-box input.tags-input[id="seo.keywords"]))
    add = element(view, ~s(#{@form} [data-tags-add][phx-value-path="doc[seo].keywords"]))
    render_click(add, Map.merge(EditorPost.mark(view), %{"value" => "k2"}))
    assert stored(c)["seo"] == %{"metaTitle" => "Meta", "keywords" => ["k1", "k2"]}

    EditorPost.press_on(view, element(view, ~s(#{@form} button[aria-label="Remove k1"])))
    assert stored(c)["seo"] == %{"metaTitle" => "Meta", "keywords" => ["k2"]}

    # The last one goes as TanStack's does: the key is unset, not `[]`, and
    # the object's other subfields stay.
    EditorPost.press_on(view, element(view, ~s(#{@form} button[aria-label="Remove k2"])))
    assert stored(c)["seo"] == %{"metaTitle" => "Meta"}
    refute has_element?(view, ~s(#{@form} button[aria-label^="Remove k"]))

    # Then a tag is a list again.
    render_click(add, Map.merge(EditorPost.mark(view), %{"value" => "k3"}))
    assert stored(c)["seo"] == %{"metaTitle" => "Meta", "keywords" => ["k3"]}
  end

  test "an object whose only subfield was its tags is unset with the last tag", c do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => c.id,
          "title" => "Tagged",
          "kicker" => "K",
          "seo" => %{"keywords" => ["k1"]}
        },
        @dataset
      )

    view = desk(c)
    EditorPost.press_on(view, element(view, ~s(#{@form} button[aria-label="Remove k1"])))
    content = stored(c)
    refute Map.has_key?(content, "seo")
    assert content["kicker"] == "K"
  end

  # R1 review: the held values go in before the unset. A's held
  # seo.metaTitle is blank and B has stored "Theirs": unset first, seo was
  # blank and went out as "", the stored title could not be put back into
  # it, and the save erased B's title.
  test "the last tag removed beside a held blank subfield keeps the other editor's value", c do
    view = desk(c)

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => "drafts." <> c.id,
          "title" => "Tagged",
          "seo" => %{"metaTitle" => "Theirs", "keywords" => ["k1"]}
        },
        @dataset
      )

    _ = render(view)
    hold(view, "")

    EditorPost.press_on(view, element(view, ~s(#{@form} button[aria-label="Remove k1"])))

    assert stored(c)["seo"] == %{"metaTitle" => "Theirs"}
    # A's held words are back in the form after the write.
    assert :sys.get_state(view.pid).socket.assigns.editor_form["seo"]["metaTitle"] == ""
  end

  # R2 review, the other way round: B has cleared seo.metaTitle and A holds
  # "Mine". The store's blank goes in, seo is left blank and is unset with
  # the last tag; A's held words must still come back into the form, in an
  # object the write had taken away.
  test "the last tag removed beside a held subfield the other editor cleared keeps A's words",
       c do
    view = desk(c)

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => "drafts." <> c.id,
          "title" => "Tagged",
          "seo" => %{"keywords" => ["k1"]}
        },
        @dataset
      )

    _ = render(view)
    hold(view, "Mine")

    EditorPost.press_on(view, element(view, ~s(#{@form} button[aria-label="Remove k1"])))

    refute Map.has_key?(stored(c), "seo")
    assert :sys.get_state(view.pid).socket.assigns.editor_form["seo"]["metaTitle"] == "Mine"
  end

  # A holds `value` in seo.metaTitle under the banner, as a text hold leaves it.
  defp hold(view, value) do
    :sys.replace_state(view.pid, fn state ->
      socket = state.socket
      form = put_in(socket.assigns.editor_form, ["seo", "metaTitle"], value)

      assigns =
        Map.merge(socket.assigns, %{
          editor_form: form,
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["seo"]),
          doc_conflict: true,
          editor_clash_fields: ["seo"],
          editor_held_paths: %{{:text, "seo.metaTitle"} => ["seo", "metaTitle"]}
        })

      %{state | socket: %{socket | assigns: assigns}}
    end)
  end

  # #26958: A has an unsaved edit, so a write by B does not redraw A's
  # form, and A's tags are the ones A last saw. A tag press saved A's list
  # with the one change over the store's: B's newer tags were lost.
  describe "a tag press while another editor has changed the tags" do
    test "B adds a tag, A removes another: both changes are stored", c do
      view = desk(c)
      unsaved(view, "Mine")
      theirs(c, %{"tags" => ["fixture", "t0", "theirs"]})
      _ = render(view)

      remove(view, "fixture")

      assert stored(c)["tags"] == ["t0", "theirs"]
      assert form(view)["tags"] == ["t0", "theirs"]
      assert form(view)["title"] == "Mine"
    end

    test "B removes a tag, A adds one: both changes are stored", c do
      view = desk(c)
      unsaved(view, "Mine")
      theirs(c, %{"tags" => ["t0"]})
      _ = render(view)

      enter(view, "mine")

      assert stored(c)["tags"] == ["t0", "mine"]
      assert form(view)["tags"] == ["t0", "mine"]
      assert form(view)["title"] == "Mine"
    end

    test "inside an object: B adds a keyword, A removes another", c do
      view = desk(c)
      unsaved(view, "Mine")
      theirs(c, %{"seo" => %{"metaTitle" => "Meta", "keywords" => ["k1", "k2"]}})
      _ = render(view)

      EditorPost.press_on(view, element(view, ~s(#{@form} button[aria-label="Remove k1"])))

      assert stored(c)["seo"] == %{"metaTitle" => "Meta", "keywords" => ["k2"]}
      assert form(view)["seo"]["keywords"] == ["k2"]
      assert form(view)["title"] == "Mine"
    end

    test "the merge keeps each side's adds and removes, once each" do
      alias BarkparkWeb.Studio.StudioLive.Handlers.Tags

      # Nobody else wrote: A's list as it is.
      assert Tags.merge(~w(a b), ~w(b c), ~w(a b)) == ~w(b c)
      # Only B wrote: B's list.
      assert Tags.merge(~w(a b), ~w(a b), ~w(a b x)) == ~w(a b x)
      # Both: B's list, less A's removes, then A's adds not already there.
      assert Tags.merge(~w(a b), ~w(b c), ~w(a b x)) == ~w(b x c)
      assert Tags.merge(~w(a b), ~w(a b c), ~w(a c)) == ~w(a c)
      assert Tags.merge([], ~w(m), ~w(t)) == ~w(t m)
    end

    # The press read the store, then B wrote before the save took its lock:
    # the save changes the row it reads under the lock, B's tag in it.
    test "B's write after the press read the store: both tags are stored", c do
      view = desk(c)
      unsaved(view, "Mine")

      between_read_and_lock(
        view,
        fn -> theirs(c, %{"tags" => ["fixture", "t0", "theirs"]}) end,
        fn ->
          enter(view, "mine")
        end
      )

      assert stored(c)["tags"] == ["fixture", "t0", "theirs", "mine"]
      assert form(view)["tags"] == ["fixture", "t0", "theirs", "mine"]
      assert form(view)["title"] == "Mine"
    end

    test "B's write after the press read the store, A's Remove: both changes stored", c do
      view = desk(c)
      unsaved(view, "Mine")

      between_read_and_lock(
        view,
        fn -> theirs(c, %{"tags" => ["fixture", "t0", "theirs"]}) end,
        fn ->
          remove(view, "fixture")
        end
      )

      assert stored(c)["tags"] == ["t0", "theirs"]
      assert form(view)["tags"] == ["t0", "theirs"]
    end

    test "B removed the tag A presses Remove on: the chip goes, A's title stays", c do
      view = desk(c)
      unsaved(view, "Mine")
      theirs(c, %{"tags" => ["t0"]})
      _ = render(view)
      assert chips(view) == ["fixture", "t0"]

      remove(view, "fixture")

      assert stored(c)["tags"] == ["t0"]
      assert form(view)["tags"] == ["t0"]
      assert chips(view) == ["t0"]
      assert form(view)["title"] == "Mine"
    end

    test "A removes an object's last tag while B adds one: B's tag and the object stay", c do
      theirs(c, %{"seo" => %{"keywords" => ["k1"]}})
      view = desk(c)
      unsaved(view, "Mine")

      between_read_and_lock(
        view,
        fn -> theirs(c, %{"seo" => %{"keywords" => ["k1", "k2"]}}) end,
        fn ->
          remove(view, "k1")
        end
      )

      assert stored(c)["seo"]["keywords"] == ["k2"]
      assert form(view)["seo"]["keywords"] == ["k2"]
    end

    # R3 review: A's last tag unset seo, blank in A's form, before the lock;
    # B's title stored beside the tags since. The list under the lock is
    # the same `[]`, and seo went out as "" over B's title.
    test "A removes an object's last tag while B sets its title: B's title stays", c do
      theirs(c, %{"seo" => %{"keywords" => ["k1"]}})
      view = desk(c)
      unsaved(view, "Mine")

      between_read_and_lock(
        view,
        fn -> theirs(c, %{"seo" => %{"keywords" => ["k1"], "metaTitle" => "Theirs"}}) end,
        fn ->
          remove(view, "k1")
        end
      )

      assert stored(c)["seo"] == %{"metaTitle" => "Theirs"}
    end

    # R3 review, the other way round: A removes k1 and B k2. The list under
    # the lock is empty, and only the key was unset: seo was stored `{}`.
    test "A and B remove an object's two tags: the object is unset, not left empty", c do
      theirs(c, %{"seo" => %{"keywords" => ["k1", "k2"]}})
      view = desk(c)
      unsaved(view, "Mine")

      between_read_and_lock(
        view,
        fn -> theirs(c, %{"seo" => %{"keywords" => ["k1"]}}) end,
        fn ->
          remove(view, "k1")
        end
      )

      refute Map.has_key?(stored(c), "seo")
      assert stored(c)["kicker"] == "K"
    end

    # R4 review: both races at once. A's form holds seo.metaTitle blank, as
    # drawn; A removes k1, B removes k2 and sets the title. A's untouched
    # blank was read over B's title, seo read blank, and stored "".
    test "A and B remove an object's two tags, B sets its title: B's title stays", c do
      theirs(c, %{"seo" => %{"keywords" => ["k1", "k2"], "metaTitle" => ""}})
      view = desk(c)
      unsaved(view, "Mine")
      assert form(view)["seo"]["metaTitle"] == ""

      between_read_and_lock(
        view,
        fn -> theirs(c, %{"seo" => %{"keywords" => ["k1"], "metaTitle" => "Theirs"}}) end,
        fn ->
          remove(view, "k1")
        end
      )

      assert stored(c)["seo"] == %{"metaTitle" => "Theirs"}
    end

    # The same race, A having cleared the title B left as it was: A's clear
    # stands, and seo, blank, is unset.
    test "A clears an object's title and removes a tag, B removes the other: seo unset", c do
      theirs(c, %{"seo" => %{"keywords" => ["k1", "k2"], "metaTitle" => "Old"}})
      view = desk(c)
      unsaved(view, "Mine")
      clear_title(view)

      between_read_and_lock(
        view,
        fn -> theirs(c, %{"seo" => %{"keywords" => ["k1"], "metaTitle" => "Old"}}) end,
        fn ->
          remove(view, "k1")
        end
      )

      refute Map.has_key?(stored(c), "seo")
    end

    # R5 review: the same race one level down. outer.seo, blank, was unset
    # in the params, but the rebase kept B's changed outer.seo and only its
    # keywords were taken off: outer.seo was stored with A's cleared title
    # back ("Old").
    test "the same race in a nested object: outer.seo unset, outer.keep stays", c do
      theirs(c, %{
        "seo" => %{"metaTitle" => "Meta"},
        "outer" => %{"keep" => "K", "seo" => %{"keywords" => ["k1", "k2"], "metaTitle" => "Old"}}
      })

      view = desk(c)
      unsaved(view, "Mine")
      clear_title(view, ["outer", "seo", "metaTitle"])

      between_read_and_lock(
        view,
        fn ->
          theirs(c, %{
            "outer" => %{"keep" => "K", "seo" => %{"keywords" => ["k1"], "metaTitle" => "Old"}}
          })
        end,
        fn ->
          remove(view, "k1")
        end
      )

      assert stored(c)["outer"] == %{"keep" => "K"}
    end

    # With no sibling beside it, outer is left blank too and is unset at the top.
    test "the same race in a nested object with nothing beside it: outer unset", c do
      theirs(c, %{
        "seo" => %{"metaTitle" => "Meta"},
        "outer" => %{"seo" => %{"keywords" => ["k1", "k2"], "metaTitle" => "Old"}}
      })

      view = desk(c)
      unsaved(view, "Mine")
      clear_title(view, ["outer", "seo", "metaTitle"])

      between_read_and_lock(
        view,
        fn ->
          theirs(c, %{"outer" => %{"seo" => %{"keywords" => ["k1"], "metaTitle" => "Old"}}})
        end,
        fn ->
          remove(view, "k1")
        end
      )

      refute Map.has_key?(stored(c), "outer")
    end

    test "A's Remove of a tag B removed, B puts it back, A adds: both tags stored", c do
      view = desk(c)
      unsaved(view, "Mine")
      theirs(c, %{"tags" => ["t0"]})
      _ = render(view)

      remove(view, "fixture")
      assert form(view)["tags"] == ["t0"]

      theirs(c, %{"tags" => ["t0", "fixture"]})
      _ = render(view)
      enter(view, "mine")

      assert stored(c)["tags"] == ["t0", "fixture", "mine"]
      assert form(view)["tags"] == ["t0", "fixture", "mine"]
      assert chips(view) == ["t0", "fixture", "mine"]
      assert form(view)["title"] == "Mine"
    end

    test "B's write in the form already: the press still lands once", c do
      view = desk(c)
      theirs(c, %{"tags" => ["fixture", "t0", "theirs"]})
      _ = render(view)
      remove(view, "t0")
      assert stored(c)["tags"] == ["fixture", "theirs"]
    end
  end

  # A has typed `title` and not saved it, and the tab does not name the
  # field: B's save then keeps A's whole buffer under the banner
  # (`Lifecycle.doc_updated/2`), its tags as A last saw them.
  defp unsaved(view, title) do
    :sys.replace_state(view.pid, fn state ->
      socket = state.socket
      form = Map.put(socket.assigns.editor_form, "title", title)

      assigns =
        Map.merge(socket.assigns, %{
          editor_form: form,
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new()
        })

      %{state | socket: %{socket | assigns: assigns}}
    end)
  end

  # A has cleared seo.metaTitle in the form and not saved it.
  defp clear_title(view, path \\ ["seo", "metaTitle"]) do
    :sys.replace_state(view.pid, fn state ->
      socket = state.socket
      form = put_in(socket.assigns.editor_form, path, "")
      %{state | socket: %{socket | assigns: Map.put(socket.assigns, :editor_form, form)}}
    end)
  end

  # B's save: the draft with `changes` over the fixture.
  defp theirs(c, changes) do
    base = Map.drop(stored(c), ["title"])

    {:ok, _} =
      Content.upsert_document(
        c.type,
        Map.merge(
          base,
          Map.merge(%{"doc_id" => "drafts." <> c.id, "title" => "Tagged"}, changes)
        ),
        @dataset
      )
  end

  defp form(view), do: :sys.get_state(view.pid).socket.assigns.editor_form

  # Runs `write` once in the view's process at the save's log line: after
  # the press has read the store, before the save takes its lock. Only the
  # view's own line counts: another test's save does not use it up.
  defp between_read_and_lock(view, write, press) do
    id = :"tags_between_#{System.unique_integer([:positive])}"
    once = :atomics.new(1, [])
    level = Logger.level()
    Logger.configure(level: :info)

    try do
      :ok =
        :logger.add_handler(id, __MODULE__.Between, %{
          config: %{write: write, once: once, pid: view.pid}
        })

      ExUnit.CaptureLog.capture_log(press)
    after
      :logger.remove_handler(id)
      Logger.configure(level: level)
    end

    assert :atomics.get(once, 1) == 1, "B's write never ran between the read and the lock"
  end

  defmodule Between do
    @moduledoc false
    def log(%{msg: msg, meta: meta}, %{config: %{write: write, once: once, pid: pid}}) do
      if meta[:pid] == pid and line(msg) =~ "studio.autosave" and
           line(msg) =~ "trigger=array_op" and
           :atomics.compare_exchange(once, 1, 0, 1) == :ok,
         do: write.()

      :ok
    end

    defp line({:string, chardata}), do: IO.chardata_to_string(chardata)
    defp line(_msg), do: ""
  end

  test "an array of texts with the tags layout draws and saves as tags, a member list of one too",
       c do
    view = desk(c)

    for {field, had, typed} <- [{"notes", "n1", "n2"}, {"labels", "l1", "l2"}] do
      assert has_element?(view, ~s(#{@form} .field .tags-box input.tags-input[id="#{field}"]))
      refute has_element?(view, ~s(#{@form} ol[id="#{field}"]))
      add = element(view, ~s(#{@form} [data-tags-add][phx-value-field="#{field}"]))
      render_click(add, Map.merge(EditorPost.mark(view), %{"value" => " #{typed} "}))
      assert stored(c)[field] == [had, typed]

      EditorPost.press_on(view, element(view, ~s(#{@form} button[aria-label="Remove #{had}"])))
      assert stored(c)[field] == [typed]
    end
  end

  test "a press for another document writes nothing", c do
    view = desk(c)
    other = Jason.encode!([@dataset, c.type, "someone-else"])
    add = element(view, ~s(#{@form} [data-tags-add][phx-value-field="tags"]))
    render_click(add, %{"_bp_doc" => other, "value" => "stray"})
    assert stored(c)["tags"] == ["fixture", "t0"]
  end

  test "an edit of another field leaves the stored tags as they are", c do
    view = desk(c)
    enter(view, "alpha")
    before = stored(c)["tags"]
    EditorPost.change(view, %{"_target" => ["doc", "title"], "doc" => %{"title" => "Renamed"}})
    doc = stored_doc(c)
    assert doc.title == "Renamed"
    assert doc.content["tags"] == before
  end

  test "the desk's sheet draws the box in the desk's tokens, no literal colour", c do
    view = desk(c)
    assert render(view) =~ ".dk .dk-edit .tags-box {"
    css = BarkparkWeb.Studio.Desk.TagsStyle.css()
    refute css =~ ~r/#[0-9a-fA-F]{3,8}\b|rgba?\(|hsla?\(/
    assert css =~ "var(--bark-base-muted-foreground)"
  end

  test "the old Studio keeps its rows for the same field", c do
    {:ok, studio, _html} = live(c.conn, c.studio)
    refute has_element?(studio, ".tags-box")
    assert has_element?(studio, ~s(button.bp-array-btn-remove[phx-value-field="tags"]))
  end

  # task-2730627f7a19999a: a tags press is a tags field's only. A hand-made
  # one naming another array would store a bare string in it.
  # task-d2365142f1795b6c: nor one naming a string, a text or a legacy
  # `array` that carries the tags layout, on the desk or the old Studio.
  test "add_tag or remove_tag naming a field that is not a tags field stores nothing", c do
    {:ok, studio, _html} = live(c.conn, c.studio)
    view = desk(c)
    before = stored(c)

    for view <- [view, studio],
        {field, action, value} <- [
          {"links", "add_tag", "bare"},
          {"highlights", "add_tag", "bare"},
          {"highlights", "remove_tag", "One"},
          {"title", "add_tag", "bare"},
          {"kicker", "add_tag", "bare"},
          {"lede", "add_tag", "bare"},
          {"legacy", "add_tag", "bare"}
        ] do
      EditorPost.press(view, "array_op", %{
        "action" => action,
        "field" => field,
        "path" => "doc[#{field}]",
        "index" => "0",
        "value" => value
      })
    end

    render(view)
    render(studio)
    after_ = stored(c)
    assert after_["links"] == [%{"_key" => "l1", "label" => "One"}]
    assert after_["highlights"] == ["One", "Two"]
    assert {after_["kicker"], after_["lede"], after_["legacy"]} == {"K", "L", ["old"]}
    assert stored_doc(c).title == "Tagged"
    assert after_ == before

    # Control: the same press on the tags field lands.
    enter(view, "x")
    assert eventually(fn -> stored(c)["tags"] == ["fixture", "t0", "x"] end)
  end

  test "× on a chip holding a number or true removes it, by index or by what it shows" do
    alias BarkparkWeb.Components.Fields.TagsField

    assert TagsField.apply_op("remove_tag", ["a", 3, true], %{"value" => "3", "index" => "1"}) ==
             ["a", true]

    assert TagsField.apply_op("remove_tag", ["a", 3, true], %{"value" => "true"}) == ["a", 3]
    assert TagsField.apply_op("remove_tag", [3, "x", 3], %{"value" => "3"}) == ["x", 3]

    assert TagsField.apply_op("remove_tag", ["a", 3], %{"value" => "4", "index" => "1"}) == [
             "a",
             3
           ]
  end
end
