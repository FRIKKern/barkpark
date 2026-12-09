defmodule BarkparkWeb.Studio.DeskRefArrayRowsRedactionTest do
  @moduledoc """
  A reference array's rows (`ArrayRefRow`, #26340) never name a target by a
  title the viewer may not read. The titles are the desk's reads for the
  viewer (`Desk.ItemRefs`, `Refs.targets/3`): a target whose title is
  private is shown by its id and says its title is hidden; a target outside
  the viewer's reach, or gone, is shown by its id as unavailable, not as a
  link. The writer, before the demotion, sees the title.

  The viewer is an admin whose seat is cut to a read-only role while the
  desk is open (`/_desk` admits only admins at mount), as in
  `DeskPaneReadRedactionTest`.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Accounts
  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Repo
  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.{Membership, Role, RolePermission}
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.Desk.Refs

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "rrr-#{n}", name: "Ref rows #{n}"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, role} = Repo.insert(Role.changeset(%Role{}, %{name: "reader", workspace_id: ws.id}))

    {:ok, _} =
      Repo.insert(
        RolePermission.changeset(%RolePermission{}, %{role_id: role.id, action: "read"})
      )

    {:ok, user} =
      Accounts.register_user(%{email: "rrr-#{n}@example.com", password: "correct-horse-battery"})

    {:ok, seat} = TenancyAuth.create_membership(ws.id, user.id, "admin", "user")
    {:ok, raw} = Accounts.create_user_session_token(user)

    secret = "Rowsecretcodename#{n}"
    agent_type = "rrr_agent_#{n}"
    agent = "rrr-agent-#{n}"
    gone = "rrr-gone-#{n}"
    type = "rrr_doc_#{n}"
    id = "rrr-doc-#{n}"
    # A target whose type's schema is force-deleted, the document left behind.
    orphan_type = "rrr_orphan_#{n}"
    orphan = "rrr-orphan-#{n}"
    orphan_secret = "Orphansecretcodename#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => agent_type,
          "title" => "Agent #{n}",
          "visibility" => "public",
          "list_preview" => %{"title" => "codename"},
          "fields" => [
            %{"name" => "codename", "title" => "Codename", "type" => "string", "private" => true},
            %{"name" => "bio", "title" => "Bio", "type" => "string"}
          ]
        },
        @dataset,
        scope
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => orphan_type,
          "title" => "Orphan #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string", "private" => true}
          ]
        },
        @dataset,
        scope
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Doc #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "agents",
              "title" => "Agents",
              "type" => "arrayOf",
              "of" => %{
                "type" => "reference",
                "to" => [%{"type" => agent_type}, %{"type" => orphan_type}]
              }
            },
            # The single reference the editor's strip follows.
            %{
              "name" => "lead",
              "title" => "Lead",
              "type" => "reference",
              "to" => [%{"type" => orphan_type}]
            }
          ]
        },
        @dataset,
        scope
      )

    {:ok, _} =
      Content.create_document(
        agent_type,
        %{"doc_id" => agent, "codename" => secret, "bio" => "Agent bio"},
        @dataset,
        scope
      )

    {:ok, _} =
      Content.create_document(
        orphan_type,
        %{"doc_id" => orphan, "title" => orphan_secret},
        @dataset,
        scope
      )

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => id,
          "title" => "Doc",
          "agents" => [
            %{"_type" => "reference", "_ref" => agent, "_key" => "a1"},
            %{"_type" => "reference", "_ref" => gone, "_key" => "a2"},
            %{"_type" => "reference", "_ref" => orphan, "_key" => "a3"}
          ],
          "lead" => %{"_type" => "reference", "_ref" => orphan}
        },
        @dataset,
        scope
      )

    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"user_session" => raw}),
     seat: seat,
     secret: secret,
     agent: agent,
     gone: gone,
     orphan_type: orphan_type,
     orphan: orphan,
     orphan_secret: orphan_secret,
     scope: scope,
     type: type,
     id: id,
     base: base}
  end

  @rows ~s([data-pane-editing] #editor-form ol[id="agents"])

  defp row(i), do: ~s(#{@rows} > li[data-row-index="#{i}"])

  defp eventually(fun), do: Enum.any?(1..250, fn _ -> fun.() or (Process.sleep(20) && false) end)

  defp demote!(c) do
    {:ok, _} = c.seat |> Ecto.Changeset.change(role: "reader") |> Repo.update()
    assert %Membership{role: "reader"} = Repo.get!(Membership, c.seat.id)
  end

  test "the writer's row is a link named by the target's title", c do
    {:ok, view, _} = live(c.conn, "#{c.base}/#{c.type};#{c.id}")
    assert eventually(fn -> has_element?(view, ~s(#{row(0)}[data-ref-state="found"])) end)
    assert view |> element(~s(#{row(0)} a[data-desk-ref])) |> render() =~ c.secret
  end

  test "a viewer's row names a target with a private title by its id only", c do
    {:ok, view, _} = live(c.conn, "#{c.base}/#{c.type}")
    demote!(c)
    render_patch(view, "#{c.base}/#{c.type};#{c.id}")

    assert eventually(fn -> has_element?(view, ~s(#{row(0)}[data-ref-state="hidden"])) end)

    shown = view |> element(row(0)) |> render()
    assert shown =~ c.agent
    assert shown =~ "Title hidden"

    # Nowhere in the editor, nor in what the page holds for it.
    refute view |> element("[data-pane-editing]") |> render() =~ c.secret
    assigns = :sys.get_state(view.pid).socket.assigns
    refute inspect(assigns.desk_item_ref_targets) =~ c.secret
    assert assigns.desk_item_ref_targets[c.agent].hidden == true

    # A target no document holds: its id, unavailable, not a link.
    assert has_element?(view, ~s(#{row(1)}[data-ref-state="missing"]))
    refute has_element?(view, ~s(#{row(1)} a[data-desk-ref]))
    assert view |> element(row(1)) |> render() =~ c.gone
  end

  # FAIL CLOSED: a target whose type has no schema here has no privacy rules
  # to clamp it by, and no pane can open it. Its row says "Document
  # unavailable" with its id, is not a link, and its title (the stored
  # `title` column, private under the schema that is gone) is never read:
  # not in the row, not in the page's caches, not in the strip.
  defp orphaned!(c) do
    {:ok, _} = Content.delete_schema(c.orphan_type, @dataset, c.scope ++ [force: true])
  end

  defp assert_orphan_unavailable(view, c) do
    assert eventually(fn -> has_element?(view, ~s(#{row(2)}[data-ref-state="missing"])) end)
    refute has_element?(view, ~s(#{row(2)} a[data-desk-ref]))
    shown = view |> element(row(2)) |> render()
    assert shown =~ "Document unavailable"
    assert shown =~ c.orphan

    refute render(view) =~ c.orphan_secret
    assigns = :sys.get_state(view.pid).socket.assigns
    refute inspect(assigns.desk_item_ref_targets) =~ c.orphan_secret
    refute inspect(assigns.desk_item_refs) =~ c.orphan_secret
    assert assigns.desk_item_ref_targets[c.orphan].type == nil

    # The strip: the single reference is a missing card, never a link with a title.
    refute inspect(assigns.active_refs) =~ c.orphan_secret
    refute Enum.any?(assigns.active_refs, &(&1.id == c.orphan))
  end

  test "an orphaned target (its schema force-deleted) is unavailable to the writer", c do
    orphaned!(c)
    {:ok, view, _} = live(c.conn, "#{c.base}/#{c.type};#{c.id}")
    assert_orphan_unavailable(view, c)

    assert_push_event(view, "desk:ref-targets", %{refs: refs})
    assert %{path: "lead", id: c.orphan, missing: true} in refs
    refute inspect(refs) =~ c.orphan_secret

    assert has_element?(view, ~s(#{row(2)} [data-desk-item-action="duplicate"][disabled]))

    EditorPost.press(view, "array_op", %{
      "action" => "duplicate_row",
      "field" => "agents",
      "path" => "doc[agents]",
      "index" => "2",
      "key" => "a3"
    })

    assert has_element?(
             view,
             ~s(#dk-flash [data-kind="error"]),
             "Not duplicated: this field may not point at that document."
           )

    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset, c.scope)
    assert Enum.map(doc.content["agents"], & &1["_ref"]) == [c.agent, c.gone, c.orphan]
  end

  test "a public-read viewer cannot resolve a target of a private type", c do
    assert {:ok, schema} = Content.resolve_schema(c.orphan_type, @dataset, c.scope)

    assert {:ok, _} =
             Content.upsert_schema(
               %{
                 "name" => c.orphan_type,
                 "title" => schema.title,
                 "visibility" => "private",
                 "fields" => schema.fields
               },
               @dataset,
               c.scope
             )

    scope = Keyword.put(c.scope, :caller_context, %CallerContext{principal_type: :user})
    assert %{type: type} = Refs.targets([c.orphan], @dataset, scope)[c.orphan]
    assert type == c.orphan_type

    viewer = %CallerContext{principal_type: :api_token, roles: ["public-read", "read"]}
    scoped = Keyword.put(scope, :viewer, viewer)

    assert Refs.targets([c.orphan], @dataset, scoped)[c.orphan] ==
             %{id: c.orphan, type: nil, title: c.orphan}

    assert Refs.type_of(c.orphan, @dataset, scoped) == nil
  end

  test "an orphaned target is unavailable to a restricted reader", c do
    orphaned!(c)
    {:ok, view, _} = live(c.conn, "#{c.base}/#{c.type}")
    demote!(c)
    render_patch(view, "#{c.base}/#{c.type};#{c.id}")
    assert_orphan_unavailable(view, c)
  end
end
