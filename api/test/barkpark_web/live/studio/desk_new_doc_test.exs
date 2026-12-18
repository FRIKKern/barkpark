defmodule BarkparkWeb.Studio.DeskNewDocTest do
  @moduledoc """
  J18 on the desk (`Desk.NewDoc`, `Desk.NewDocMenu`): Create new offers the
  ways to start a type, its own and its desk block's templates; the new
  document opens at `;<uuid>,template=<id>` and is not stored until its
  first edit, which stores exactly one document with the initial values,
  the template's values and the edit. Each stored-row check reads the row
  back from the database.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Repo
  alias Barkpark.Tenancy
  alias BarkparkWeb.EditorPost

  @dataset "production"
  @uuid "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    author = "nd_author_#{n}"
    post = "nd_post_#{n}"
    form = "nd_form_#{n}"
    alan = "nd-alan-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => author,
          "title" => "New doc authors",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => post,
          "title" => "New doc post",
          "visibility" => "public",
          "initial_values" => %{"featured" => false},
          "desk" => %{
            "templates" => [
              %{
                "id" => "nd-by-alan",
                "title" => "Post by Alan Turing",
                "value" => %{"author" => alan}
              }
            ]
          },
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "slug",
              "title" => "Slug",
              "type" => "slug",
              "options" => %{"source" => "title"}
            },
            %{"name" => "featured", "title" => "Featured", "type" => "boolean"},
            %{"name" => "author", "title" => "Author", "type" => "reference", "to" => [author]}
          ]
        },
        @dataset
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => form,
          "title" => "New doc form",
          "visibility" => "public",
          "initial_values" => %{"note" => "Read the terms"},
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "agree", "title" => "Agree", "type" => "boolean"},
            %{
              "name" => "note",
              "title" => "Shown when agreed",
              "type" => "string",
              "visibleWhen" => %{"field" => "agree", "operator" => "eq", "value" => true}
            }
          ]
        },
        @dataset
      )

    {:ok, _} =
      Content.create_document(author, %{"doc_id" => alan, "title" => "Alan Turing"}, @dataset)

    {:ok, _} = Content.publish_document(alan, author, @dataset)

    {:ok, _} =
      Content.create_document(
        post,
        %{"doc_id" => "nd-post-#{n}", "title" => "Old post"},
        @dataset
      )

    raw = "nd-token-" <> Ecto.UUID.generate()
    ws = Tenancy.get_default_workspace()
    {:ok, token} = Auth.create_token(raw, "nd", @dataset, ["read", "write", "admin"], ws.id)
    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     token: token,
     base: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk",
     post: post,
     form: form,
     alan: alan}
  end

  defp settle(view), do: render_async(view, 5_000)

  defp poll(view, fun, tries \\ 50) do
    settle(view)

    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(50) && poll(view, fun, tries - 1)
    end
  end

  defp open(conn, path) do
    {:ok, view, _html} = live(conn, path)
    settle(view)
    view
  end

  defp editing?(view), do: has_element?(view, "[data-pane-editing] #editor-form")

  defp rows(type),
    do: Repo.all(from d in Content.Document, where: d.type == ^type, select: d.doc_id)

  # The list "+" (or its menu item `template`), then the patch it answers with.
  defp create(view, type, template, pane \\ "1") do
    params = %{"type" => type, "template" => template, "desk-pane" => pane}
    render_click(view, "new-document", params)
    landed = assert_patch(view, 2_000)
    assert poll(view, fn -> editing?(view) end), "the new document never opened in the editor"
    landed
  end

  defp id_of(landed), do: Regex.run(~r/;(#{@uuid}),/, landed, capture: :all_but_first) |> hd()

  describe "the list's Create new" do
    test "a type with a template is a menu of its ways to start", c do
      view = open(c.conn, "#{c.base}/#{c.post}")
      plus = ~s([data-pane-index="1"] button[aria-label="Create new New doc post"])
      assert poll(view, fn -> has_element?(view, plus <> ~s([aria-haspopup="menu"])) end)

      items = ~s([data-pane-index="1"] [role="menu"] [role="menuitem"][phx-click="new-document"])
      assert has_element?(view, items <> ~s([phx-value-template="#{c.post}"]), "New doc post")

      assert has_element?(
               view,
               items <> ~s([phx-value-template="nd-by-alan"]),
               "Post by Alan Turing"
             )
    end

    test "a type with one way to start is one button", c do
      view = open(c.conn, "#{c.base}/#{c.form}")
      plus = ~s([data-pane-index="1"] button[aria-label="Create new New doc form"])

      assert poll(view, fn ->
               has_element?(
                 view,
                 plus <> ~s([phx-click="new-document"][phx-value-template="#{c.form}"])
               )
             end)

      refute has_element?(view, ~s([data-pane-index="1"] .dk-new-menu))
    end
  end

  describe "a new document waits for its first edit" do
    test "a reader who may patch the title cannot create a document by editing it", c do
      type = "nd_reader_#{System.unique_integer([:positive])}"

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => type,
            "title" => "Reader post",
            "visibility" => "public",
            "readerWrites" => %{"create" => false, "patchFields" => ["title"]},
            "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
          },
          @dataset
        )

      view = open(c.conn, "#{c.base}/#{type};#{Ecto.UUID.generate()},template=#{type}")

      # The original Desk only mounted for admins. Cut the seat before the first edit.
      {1, _} =
        Repo.update_all(from(t in Auth.ApiToken, where: t.id == ^c.token.id),
          set: [permissions: ["read"]]
        )

      assert %{read: true, write: false} =
               BarkparkWeb.Studio.Caps.derive(:sys.get_state(view.pid).socket)

      assert editing?(view)
      assert rows(type) == []

      EditorPost.change(view, %{"doc" => %{"title" => "First edit"}})
      settle(view)
      assert rows(type) == []
    end

    test "it opens at a uuid with its template, and stores nothing", c do
      view = open(c.conn, "#{c.base}/#{c.post}")
      before = rows(c.post)

      landed = create(view, c.post, c.post)
      assert landed =~ ~r"^#{Regex.escape(c.base)}/#{c.post};#{@uuid},template=#{c.post}$"
      id = id_of(landed)

      # The type's initial value is in the form, and nothing is stored.
      assert has_element?(view, ~s(#editor-form input[name="doc[title]"]))
      assert rows(c.post) == before
      assert {nil, _, _} = Content.fetch_doc_with_draft(c.post, id, @dataset)

      # A post of the form as it was drawn changes nothing: still no row.
      EditorPost.change(view, %{"doc" => %{"title" => "", "featured" => "false"}})
      assert rows(c.post) == before

      # Its actions have nothing to act on: Publish, Duplicate and Delete store nothing.
      for event <- ~w(publish duplicate-doc delete-doc) do
        EditorPost.press(view, event)
        settle(view)
        assert rows(c.post) == before, "#{event} stored #{inspect(rows(c.post) -- before)}"
      end

      # Leaving it costs nothing.
      render_patch(view, "#{c.base}/#{c.post}")
      settle(view)
      assert rows(c.post) == before
    end

    test "the first edit stores one document: the initial values and the edit", c do
      view = open(c.conn, "#{c.base}/#{c.post}")
      before = rows(c.post)
      id = c.post |> then(&create(view, &1, &1)) |> id_of()

      EditorPost.change(view, %{"doc" => %{"title" => "My brand new post"}})
      assert rows(c.post) -- before == ["drafts." <> id]

      {:ok, stored} = Content.get_document("drafts." <> id, c.post, @dataset)
      assert stored.title == "My brand new post"
      assert stored.content["featured"] == false

      # The next edit writes the same row, and Generate fills the slug from the title.
      EditorPost.press(view, "slug-generate", %{"field" => "slug"})
      assert rows(c.post) -- before == ["drafts." <> id]
      {:ok, stored} = Content.get_document("drafts." <> id, c.post, @dataset)
      assert stored.title == "My brand new post"

      assert stored.content["slug"] == %{"_type" => "slug", "current" => "my-brand-new-post"}
    end

    test "a template's values are in the form and in the stored document", c do
      view = open(c.conn, "#{c.base}/#{c.post}")
      landed = create(view, c.post, "nd-by-alan")
      assert landed =~ ~r",template=nd-by-alan$"
      id = id_of(landed)
      assert render(view) =~ "Alan Turing"
      assert {nil, _, _} = Content.fetch_doc_with_draft(c.post, id, @dataset)

      EditorPost.change(view, %{"doc" => %{"title" => "Templated post"}})
      {:ok, stored} = Content.get_document("drafts." <> id, c.post, @dataset)
      assert stored.content["author"]["_ref"] == c.alan
      assert stored.content["featured"] == false
    end

    test "a field hidden at the start still gets its initial value", c do
      view = open(c.conn, "#{c.base}/#{c.form}")
      id = c.form |> then(&create(view, &1, &1)) |> id_of()
      refute has_element?(view, ~s(#editor-form [name="doc[note]"]))

      EditorPost.change(view, %{"doc" => %{"title" => "Hidden initial probe"}})
      {:ok, stored} = Content.get_document("drafts." <> id, c.form, @dataset)
      assert stored.content["note"] == "Read the terms"
    end

    # The LiveView reads the wall clock, so the editor's zone is one a day
    # away from UTC right now: +14 from 10:00 UTC, -11 before it.
    test "a shared schema's new document gets $today in the editor's workspace zone", c do
      day = "nd_day_#{System.unique_integer([:positive])}"
      zone = if DateTime.utc_now().hour >= 10, do: "Pacific/Kiritimati", else: "Pacific/Pago_Pago"

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => day,
            "title" => "New doc day",
            "visibility" => "public",
            "initial_values" => %{"day" => "$today"},
            "fields" => [
              %{"name" => "title", "title" => "Title", "type" => "string"},
              %{"name" => "day", "title" => "Day", "type" => "string"}
            ]
          },
          @dataset
        )

      # Shared: no workspace, project or dataset of its own.
      {1, _} =
        Repo.update_all(from(s in Content.SchemaDefinition, where: s.name == ^day),
          set: [workspace_id: nil, project_id: nil, dataset_id: nil]
        )

      {:ok, _} = Tenancy.set_workspace_time_zone(Tenancy.get_default_workspace(), zone)

      view = open(c.conn, "#{c.base}/#{day}")
      id = day |> then(&create(view, &1, &1)) |> id_of()
      EditorPost.change(view, %{"doc" => %{"title" => "Today probe"}})

      {:ok, stored} = Content.get_document("drafts." <> id, day, @dataset)
      now = DateTime.utc_now()
      expected = Barkpark.Content.Today.date(%{now: now, zone: zone})
      refute expected == Date.to_iso8601(DateTime.to_date(now))
      assert stored.content["day"] == expected
    end

    test "its URL opens the same new document again before the first edit", c do
      view = open(c.conn, "#{c.base}/#{c.post}")
      landed = create(view, c.post, "nd-by-alan")
      id = id_of(landed)

      again = open(c.conn, landed)
      assert poll(again, fn -> editing?(again) end)
      assert render(again) =~ "Alan Turing"
      assert {nil, _, _} = Content.fetch_doc_with_draft(c.post, id, @dataset)
    end

    test "its first edit is held to the document quota, as Create new is", c do
      view = open(c.conn, "#{c.base}/#{c.post}")
      before = rows(c.post)
      id = c.post |> then(&create(view, &1, &1)) |> id_of()

      ws = Tenancy.get_default_workspace()
      {:ok, _} = Barkpark.Tenancy.Quota.set_quota(ws, Barkpark.Tenancy.Quota.usage(ws.id))

      html = EditorPost.change(view, %{"doc" => %{"title" => "Over quota"}})
      assert html =~ "reached its document quota"
      assert rows(c.post) == before
      assert {nil, _, _} = Content.fetch_doc_with_draft(c.post, id, @dataset)
    end

    test "a uuid with no template is no new document: no form opens to write", c do
      id = Ecto.UUID.generate()
      view = open(c.conn, "#{c.base}/#{c.post};#{id}")
      settle(view)
      refute editing?(view)
      assert {nil, _, _} = Content.fetch_doc_with_draft(c.post, id, @dataset)
    end
  end

  test "the navbar's Create new lists every way to start, and opens its type's list and the doc",
       c do
    view = open(c.conn, "#{c.base}/#{c.form}")

    assert has_element?(
             view,
             ~s(button[aria-label="Create new document"][popovertarget="dk-new-doc"])
           )

    option = ~s(#dk-new-doc [role="option"][phx-value-at="root"])

    assert has_element?(
             view,
             option <> ~s([phx-value-template="nd-by-alan"]),
             "Post by Alan Turing"
           )

    assert has_element?(view, option <> ~s([phx-value-template="#{c.post}"]), "New doc post")

    view |> element(option <> ~s([phx-value-template="nd-by-alan"])) |> render_click()
    landed = assert_patch(view, 2_000)
    assert landed =~ ~r"^#{Regex.escape(c.base)}/#{c.post};#{@uuid},template=nd-by-alan$"
    assert poll(view, fn -> editing?(view) end)
  end

  test "the navbar's Create new has TanStack's Search document types box over its list", c do
    view = open(c.conn, "#{c.base}/#{c.form}")

    # The box: a combobox over the list, focused when the list opens (the
    # popover's autofocus), nothing lit (no active descendant) until a key moves.
    find =
      ~s(#dk-new-doc .dk-new-doc-find input#dk-new-doc-find[role="combobox"][aria-label="Search document types"][placeholder="Search document types"][autofocus][aria-controls="dk-new-doc-list"][aria-autocomplete="list"][data-desk-new-doc-find])

    assert has_element?(view, find)
    refute has_element?(view, "#dk-new-doc-find[aria-activedescendant]")

    # The options are the list's, by id for the box's active descendant, and
    # not Tab stops; what the script sets on them survives a patch.
    assert has_element?(view, ~s(#dk-new-doc-list[role="listbox"][aria-label="New document"]))
    option = ~s(#dk-new-doc-list > button[role="option"][tabindex="-1"][aria-selected="false"])

    assert has_element?(
             view,
             option <> ~s([id^="dk-new-doc-option-"][phx-value-template="nd-by-alan"]),
             "Post by Alan Turing"
           )

    refute has_element?(view, ~s|#dk-new-doc-list > [role="option"]:not([tabindex="-1"])|)
    assert has_element?(view, ~s(#dk-new-doc-list > [role="option"][phx-mounted*="ignore_attrs"]))

    # With nothing left, "No results for" the text, which the script fills in.
    assert has_element?(
             view,
             ~s(#dk-new-doc p#dk-new-doc-empty[hidden][phx-update="ignore"] strong[data-desk-new-doc-query]),
             ""
           )

    assert view |> element("#dk-new-doc-empty") |> render() =~ "No results for"

    # The script that filters it is the desk's to load.
    assert has_element?(view, ~s(#desk-panes[data-desk-new-doc*="bp-desk-new-doc.js"]))
  end
end
