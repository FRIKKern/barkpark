defmodule BarkparkWeb.Studio.DeskNewDocTemplatesTest do
  @moduledoc """
  The desk's templates (`desk.templates`, `Desk.NewDoc`) and the navbar's
  Create new (`Desk.NewDocMenu`), from the review of #26970: a template's
  value stores only declared fields, a template id is offered once, the
  navbar lists only the types its user may create (its write tier and its
  grants for each type), a second tab's write of a draft the first tab
  stored is no new document for the quota, and a write that inserts a draft
  row (the first tab published, so no draft is left) needs room, asked
  again in the write's transaction. Each stored-row check reads the row back
  from the database.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Barkpark.AccessFixtures
  import Barkpark.TenancyFixtures

  alias Barkpark.Accounts
  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Repo
  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.Quota
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.Desk.NewDocMenu
  alias BarkparkWeb.Studio.StudioLive.Shared

  @dataset "production"
  @uuid "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    post = "ndt_post_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => post,
          "title" => "Templated post",
          "visibility" => "public",
          "desk" => %{
            "templates" => [
              %{
                "id" => "ndt-loaded",
                "title" => "Loaded template",
                "value" => %{
                  "_id" => "ndt-forced-#{n}",
                  "_type" => "ndt_other",
                  "_rev" => "ndt-rev",
                  "_createdAt" => "2020-01-01T00:00:00Z",
                  "_updatedAt" => "2020-01-02T00:00:00Z",
                  "bogus" => "not a field",
                  "summary" => "From the template"
                }
              },
              %{"id" => "ndt-dup", "title" => "First of two", "value" => %{}},
              %{"id" => "ndt-dup", "title" => "Second of two", "value" => %{}}
            ]
          },
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "summary", "title" => "Summary", "type" => "string"}
          ]
        },
        @dataset
      )

    raw = "ndt-token-" <> Ecto.UUID.generate()
    ws = Tenancy.get_default_workspace()
    {:ok, token} = Auth.create_token(raw, "ndt", @dataset, ["read", "write", "admin"], ws.id)
    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     token: token,
     ws: ws,
     proj: proj,
     base: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk",
     post: post,
     n: n}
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

  defp create(view, type, template) do
    render_click(view, "new-document", %{
      "type" => type,
      "template" => template,
      "desk-pane" => "1"
    })

    landed = assert_patch(view, 2_000)
    assert poll(view, fn -> editing?(view) end), "the new document never opened in the editor"
    landed
  end

  defp id_of(landed), do: Regex.run(~r/;(#{@uuid}),/, landed, capture: :all_but_first) |> hd()

  test "a template's _id, _rev and undeclared keys are not stored", c do
    view = open(c.conn, "#{c.base}/#{c.post}")
    id = view |> create(c.post, "ndt-loaded") |> id_of()

    EditorPost.change(view, %{"doc" => %{"title" => "Loaded post"}})

    # The row is the minted uuid's, not the template's `_id`.
    assert rows(c.post) == ["drafts." <> id]
    assert rows("ndt_other") == []

    row = Repo.one!(from d in Content.Document, where: d.doc_id == ^"drafts.#{id}")
    assert row.content["summary"] == "From the template"

    for key <- ~w(_id _type _rev _createdAt _updatedAt bogus) do
      refute Map.has_key?(row.content, key), "#{key} was stored: #{inspect(row.content)}"
    end

    refute row.rev == "ndt-rev"
  end

  test "a template id named twice is offered once, the first", c do
    view = open(c.conn, "#{c.base}/#{c.post}")

    item = ~s([data-pane-index="1"] [role="menu"] [role="menuitem"][phx-value-template="ndt-dup"])
    assert poll(view, fn -> has_element?(view, item) end)

    html = render(view)
    menu = html |> LazyHTML.from_document() |> LazyHTML.query(item)
    assert Enum.count(menu) == 1
    assert LazyHTML.text(menu) =~ "First of two"

    option = ~s(#dk-new-doc [role="option"][phx-value-template="ndt-dup"])
    picker = html |> LazyHTML.from_document() |> LazyHTML.query(option)
    assert Enum.count(picker) == 1
    assert LazyHTML.text(picker) =~ "First of two"
    refute html =~ "Second of two"
  end

  test "the navbar's Create new lists no type its user may not create", c do
    writer = open(c.conn, "#{c.base}/#{c.post}")
    option = ~s(#dk-new-doc [role="option"][phx-value-type="#{c.post}"])
    assert has_element?(writer, option)

    {1, _} =
      Repo.update_all(from(t in Auth.ApiToken, where: t.id == ^c.token.id),
        set: [permissions: ["read"]]
      )

    reader = open(c.conn, "#{c.base}/#{c.post}")
    assert %{read: true, write: false} = :sys.get_state(reader.pid).socket.assigns.caps
    assert has_element?(reader, "#dk-new-doc")
    refute has_element?(reader, ~s(#dk-new-doc [role="option"]))
  end

  test "the navbar's Create new lists a type its grant may create, not one it may not", c do
    # A grantee's socket, as `LiveScope` leaves it: the write tier lets it
    # write, and its write grant names one type. The desk offers both types.
    ws = create_workspace!("ndt-grant-#{c.n}")
    proj = create_project!(ws, "ndt-grant-proj")
    allowed = "ndt_allowed_#{c.n}"
    denied = "ndt_denied_#{c.n}"

    email = "ndt-grant-#{c.n}@example.com"
    {:ok, user} = Accounts.register_user(%{email: email, password: "correct-horse-battery"})

    grant =
      bind_grant!(ws, user, %{
        capabilities: ["read", "write"],
        project_id: proj.id,
        dataset: @dataset,
        type: allowed
      })

    ctx = %CallerContext{grants: [grant]}

    assigns = %{
      current_workspace: ws,
      current_project: proj,
      dataset: @dataset,
      caps: %{read: true, write: true},
      write_gate?: true,
      write_gate_ctx: ctx,
      caller_context: ctx
    }

    all = %{
      allowed => [%{id: allowed, title: "Granted kind", type: allowed, value: %{}}],
      denied => [%{id: denied, title: "Withheld kind", type: denied, value: %{}}]
    }

    assert [%{type: ^allowed}] = NewDocMenu.picks(all, assigns)

    # A member's socket (no grant gate) is offered both.
    member = Map.drop(assigns, [:write_gate?, :write_gate_ctx, :caller_context])

    assert all |> NewDocMenu.picks(member) |> Enum.map(& &1.type) |> Enum.sort() ==
             Enum.sort([allowed, denied])
  end

  test "a second tab's write of a draft the first stored needs no quota room, and lands", c do
    first = open(c.conn, "#{c.base}/#{c.post}")
    landed = create(first, c.post, c.post)
    id = id_of(landed)

    second = open(c.conn, landed)
    assert poll(second, fn -> editing?(second) end)

    EditorPost.change(first, %{"doc" => %{"title" => "From the first tab"}})
    assert rows(c.post) == ["drafts." <> id]

    # The workspace is now full: the second tab's write adds no document.
    {:ok, _} = Quota.set_quota(c.ws, Quota.usage(c.ws.id))
    html = EditorPost.change(second, %{"doc" => %{"summary" => "From the second tab"}})

    refute html =~ "reached its document quota"
    assert rows(c.post) == ["drafts." <> id]

    row = Repo.one!(from d in Content.Document, where: d.doc_id == ^"drafts.#{id}")
    assert row.content["summary"] == "From the second tab"
    assert row.title == "From the first tab"
  end

  test "a second tab's write after the first published inserts a draft, so a full quota refuses it",
       c do
    first = open(c.conn, "#{c.base}/#{c.post}")
    landed = create(first, c.post, c.post)
    id = id_of(landed)

    second = open(c.conn, landed)
    assert poll(second, fn -> editing?(second) end)

    EditorPost.change(first, %{"doc" => %{"title" => "From the first tab"}})
    {:ok, _} = Content.publish_document(id, c.post, @dataset, scope(c))
    assert rows(c.post) == [id]

    {:ok, _} = Quota.set_quota(c.ws, Quota.usage(c.ws.id))
    html = EditorPost.change(second, %{"doc" => %{"summary" => "From the second tab"}})

    assert html =~ "reached its document quota"
    assert rows(c.post) == [id]
  end

  test "the save asks the quota again when it inserts the draft row", c do
    first = open(c.conn, "#{c.base}/#{c.post}")
    landed = create(first, c.post, c.post)
    id = id_of(landed)

    second = open(c.conn, landed)
    assert poll(second, fn -> editing?(second) end)

    # The preflight saw room; then the first tab published and the
    # workspace filled. The save itself, past `room/1`, must still refuse.
    socket = :sys.get_state(second.pid).socket
    EditorPost.change(first, %{"doc" => %{"title" => "From the first tab"}})
    {:ok, _} = Content.publish_document(id, c.post, @dataset, scope(c))
    {:ok, _} = Quota.set_quota(c.ws, Quota.usage(c.ws.id))

    refused = Shared.do_autosave(socket, %{"summary" => "Past the preflight"})

    assert refused.assigns.save_status == "Save cancelled"
    assert refused.assigns.editor_save_error =~ "reached its document quota"
    assert rows(c.post) == [id]

    # A suspended workspace is refused with its own words.
    {:ok, _} = Quota.set_quota(c.ws, nil)
    {:ok, _} = Quota.suspend(Repo.reload!(c.ws), "ndt test")

    suspended = Shared.do_autosave(socket, %{"summary" => "Past the preflight"})

    assert suspended.assigns.editor_save_error =~ "suspended"
    assert rows(c.post) == [id]
  end

  test "a publish between the save's read and its write leaves no draft row past a full quota",
       c do
    first = open(c.conn, "#{c.base}/#{c.post}")
    landed = create(first, c.post, c.post)
    id = id_of(landed)

    second = open(c.conn, landed)
    assert poll(second, fn -> editing?(second) end)

    # The first tab stores the draft: the save below reads it, an update.
    EditorPost.change(first, %{"doc" => %{"title" => "From the first tab"}})
    assert rows(c.post) == ["drafts." <> id]
    {:ok, _} = Quota.set_quota(c.ws, Quota.usage(c.ws.id))
    socket = :sys.get_state(second.pid).socket

    # The first tab publishes after `Forms` read the draft and before the
    # writer reads the row, so the writer inserts a new draft row.
    on_exit(fn -> Application.delete_env(:barkpark, :writer_fault) end)

    Application.put_env(
      :barkpark,
      :writer_fault,
      {:upsert_prev_doc_lookup,
       fn ->
         Application.delete_env(:barkpark, :writer_fault)
         {:ok, _} = Content.publish_document(id, c.post, @dataset, scope(c))
       end}
    )

    refused = Shared.do_autosave(socket, %{"summary" => "Past the read"})

    refute Application.get_env(:barkpark, :writer_fault), "the publish never ran"
    assert refused.assigns.editor_save_error =~ "reached its document quota"

    # No second row: the inserted draft is rolled back. The test's sandbox
    # runs the publish on the save's own connection, so it is rolled back
    # with it; another tab's publish commits on its own.
    assert rows(c.post) == ["drafts." <> id]
    row = Repo.one!(from d in Content.Document, where: d.doc_id == ^"drafts.#{id}")
    refute row.content["summary"] == "Past the read"
  end

  defp scope(c), do: [workspace_id: c.ws.id, project_id: c.proj.id]
end
