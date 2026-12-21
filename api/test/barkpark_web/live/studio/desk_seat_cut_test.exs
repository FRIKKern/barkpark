defmodule BarkparkWeb.Studio.DeskSeatCutTest do
  @moduledoc false
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.AccessFixtures
  import Phoenix.LiveViewTest

  alias Barkpark.Accounts
  alias Barkpark.Content
  alias Barkpark.Plugins.Sheets.Session, as: SheetSession
  alias Barkpark.Repo
  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.{Members, Role, RolePermission}
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.Desk.PaneComponent

  @dataset "production"
  @secret "draft-private@example.invalid"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "dsc-#{n}", name: "Desk seat cut #{n}"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    # A read-only custom role: no built-in role lacks `write`.
    {:ok, role} = Repo.insert(Role.changeset(%Role{}, %{name: "reader", workspace_id: ws.id}))

    {:ok, _} =
      Repo.insert(
        RolePermission.changeset(%RolePermission{}, %{role_id: role.id, action: "read"})
      )

    user = user!(ws, "admin", n)
    {:ok, raw} = Accounts.create_user_session_token(user)

    type = "dsc_#{n}"
    id = "dsc-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Seat cut #{n}",
          "visibility" => "public",
          "list_preview" => %{"subtitle" => "email"},
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "bio", "title" => "Bio", "type" => "string"},
            %{"name" => "fixed", "type" => "string", "readOnly" => true},
            %{"name" => "email", "title" => "Email", "type" => "string", "private" => true}
          ]
        },
        @dataset,
        scope
      )

    {:ok, _} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(id),
          "title" => "Ada draft",
          "content" => %{
            "bio" => "Draft biography",
            "email" => @secret,
            "fixed" => "Locked value"
          }
        },
        @dataset,
        scope
      )

    studio = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"user_session" => raw}),
     ws: ws,
     user: user,
     n: n,
     scope: scope,
     type: type,
     id: id,
     at: "#{studio}/_desk/#{type};#{id}"}
  end

  defp user!(ws, role, n) do
    email = "dsc-#{role}-#{n}-#{System.unique_integer([:positive])}@example.com"
    {:ok, user} = Accounts.register_user(%{email: email, password: "correct-horse-battery"})
    {:ok, _} = TenancyAuth.create_membership(ws.id, user.id, role, "user")
    user
  end

  defp open(c) do
    {:ok, view, _} = live(c.conn, c.at)
    render_async(view, 5_000)
    # CONTROL: the admin's editor holds the draft's private field.
    assert render(view) =~ @secret
    view
  end

  defp left?(view) do
    ref = Process.monitor(view.pid)
    assert_receive {:DOWN, ^ref, :process, _pid, reason}, 2_000
    reason
  end

  test "seat changes update Share, field locks and redaction without leaving Desk", c do
    view = open(c)
    assert has_element?(view, ~s(button[phx-click="shares-open"]))
    assert has_element?(view, ~s(#editor-form [name="doc[fixed]"]))

    principal = %{type: :user, id: c.user.id}
    {:ok, _} = Members.update_role(c.ws.id, principal, "member")
    refute :sys.get_state(view.pid).socket.assigns.shares_admin?
    html = render(view)
    assert html =~ @secret
    refute html =~ ~s(phx-click="shares-open")
    assert has_element?(view, ~s(#editor-form [data-readonly-field="fixed"]))

    {:ok, _} = Members.update_role(c.ws.id, principal, "reader")
    :sys.get_state(view.pid)
    html = render(view)
    assert html =~ "Draft biography"
    refute html =~ @secret
    assert has_element?(view, "#dk-readonly-fields[disabled]")

    {:ok, _} = Members.update_role(c.ws.id, principal, "admin")
    :sys.get_state(view.pid)
    assert render(view) =~ @secret
    assert has_element?(view, ~s(button[phx-click="shares-open"]))
    assert has_element?(view, ~s(#editor-form [name="doc[fixed]"]))
  end

  test "removing the seat sends the open Desk to login", c do
    view = open(c)
    assert {:ok, _} = Members.remove_member(c.ws.id, %{type: :user, id: c.user.id})
    assert {:shutdown, {:redirect, %{to: "/login"}}} = left?(view)
  end

  test "a token seat cut from admin stays on Desk with its private field redacted", c do
    raw = "dsc-token-" <> Ecto.UUID.generate()
    {:ok, token} = Barkpark.Auth.create_token(raw, "dsc", @dataset, ~w(read write admin), c.ws.id)
    conn = Plug.Test.init_test_session(scoped_conn(), %{"api_token" => raw})
    view = open(%{c | conn: conn})
    {:ok, _} = Members.update_role(c.ws.id, %{type: :api_token, id: token.id}, "reader")

    :sys.get_state(view.pid)
    html = render(view)
    assert html =~ "Draft biography"
    refute html =~ @secret
  end

  test "a reader's list omits the private subtitle on open and refresh", c do
    path = String.replace_suffix(c.at, ";#{c.id}", "")
    list = ~s([data-pane-index="1"])
    {:ok, admin, _} = live(c.conn, path)
    render_async(admin, 5_000)
    assert has_element?(admin, list <> " .dk-row-sub", @secret)

    change_role(c, "reader")
    {:ok, view, first} = live(c.conn, path)
    refute first =~ @secret
    render_async(view, 5_000)
    assert has_element?(view, list <> " .dk-row-title", "Ada draft")
    refute render(element(view, list)) =~ @secret

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => Content.draft_id(c.id),
          "title" => "Ada updated",
          "content" => %{"email" => @secret}
        },
        @dataset,
        c.scope
      )

    assert Enum.any?(1..150, fn _ ->
             has_element?(view, list <> " .dk-row-title", "Ada updated") or
               (Process.sleep(20) && false)
           end)

    refute render(element(view, list)) =~ @secret
  end

  test "a reader's tree list hides the parent's private title, subtitle and fallback meta", c do
    for {name, fields, preview} <- [
          {c.type,
           [
             %{"name" => "email", "type" => "string", "private" => true},
             %{"name" => "bio", "type" => "string", "private" => true},
             %{"name" => "parent", "type" => "reference", "to" => [c.type]}
           ], %{"title" => "email", "subtitle" => "email", "meta" => "bio"}},
          {"deskStructure", [%{"name" => "items", "type" => "array"}], %{}}
        ] do
      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => name,
            "title" => name,
            "visibility" => "public",
            "fields" => fields,
            "list_preview" => preview
          },
          @dataset,
          c.scope
        )
    end

    {:ok, doc} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => Content.draft_id(c.id),
          "title" => nil,
          "content" => %{"email" => "Hiddenmailbox", "bio" => "Draft biography"}
        },
        @dataset,
        c.scope
      )

    assert doc.title == "Hiddenmailbox"

    tree = %{
      "kind" => "tree",
      "id" => "people",
      "title" => "People",
      "type" => c.type,
      "parent" => "content.parent"
    }

    {:ok, _} =
      Content.create_document(
        "deskStructure",
        %{"doc_id" => "deskStructure", "title" => "Desk", "content" => %{"items" => [tree]}},
        @dataset,
        c.scope
      )

    {:ok, _} = Content.publish_document("deskStructure", "deskStructure", @dataset, c.scope)
    path = Path.dirname(c.at) <> "/people;#{c.id}"
    level = ~s([data-pane-index="2"])
    {:ok, admin, _} = live(c.conn, path)
    render_async(admin, 5_000)
    assert has_element?(admin, level <> " .dk-row-sub", "Hiddenmailbox")
    assert has_element?(admin, level <> " .pane-header-title", "Hiddenmailbox")

    change_role(c, "reader")
    {:ok, view, _} = live(c.conn, path)
    render_async(view, 5_000)
    assert has_element?(view, level <> " a[data-desk-row]")
    assert has_element?(view, level <> " .pane-header-title", "Untitled")
    html = render(element(view, level))
    refute html =~ "Draft biography"
    refute html =~ "Hiddenmailbox"

    # The open admin tab has also received the seat change.
    render_async(admin, 5_000)
    refute render(element(admin, level)) =~ "Hiddenmailbox"
    refute page_title(admin) =~ "Hiddenmailbox"
  end

  test "a list search matches public text but not a reader's private title or subtitle", c do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => c.type,
          "title" => "People",
          "visibility" => "public",
          "list_preview" => %{"subtitle" => "email"},
          "fields" => [
            %{"name" => "title", "type" => "string", "private" => true},
            %{"name" => "email", "type" => "string", "private" => true},
            %{"name" => "bio", "type" => "string"}
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => Content.draft_id(c.id),
          "title" => "Hiddencodename",
          "content" => %{"email" => "Hiddenmailbox", "bio" => "Publicbiography"}
        },
        @dataset,
        c.scope
      )

    change_role(c, "reader")
    {:ok, view, _} = live(c.conn, String.replace_suffix(c.at, ";#{c.id}", ""))
    render_async(view, 5_000)
    viewer = :sys.get_state(view.pid).socket.assigns.desk_viewer
    assert viewer
    scope = PaneComponent.with_viewer(c.scope, viewer)

    search = fn q ->
      pane = %{kind: :list, type: c.type, search: q}
      PaneComponent.read(pane, nil, @dataset, scope, "People").entries
    end

    assert [row] = search.("Publicbiography")
    refute inspect(row) =~ "Hiddencodename"
    refute inspect(row) =~ "Hiddenmailbox"
    assert search.("Hiddenmailbox") == []
    assert search.("Hiddencodename") == []
    assert search.("Hiddencod") == []
    assert [^row] = search.("Publicbiography -Hiddencodename")
  end

  test "a viewer can read the list, editor, JSON and clipboard without private content", c do
    change_role(c, "reader")
    {:ok, view, first} = live(c.conn, c.at)
    refute first =~ @secret
    html = render_async(view, 5_000)
    assert html =~ "Draft biography"
    assert html =~ "Ada draft"
    refute html =~ @secret
    assert has_element?(view, "#dk-readonly-fields[disabled]")

    html = render_hook(view, "desk-inspect", %{"open" => true})
    assert html =~ "Draft biography"
    refute html =~ @secret

    render_hook(view, "desk-field-copy", %{"field" => "bio"})
    assert_push_event(view, "desk:field-copied", %{field: "bio", text: "Draft biography"})

    render_hook(view, "desk-field-copy", %{"field" => "email"})
    assert_push_event(view, "desk:field-copied", %{field: "email", empty: _})
  end

  test "the Desk caps gate admits field writes for a member and refuses them for a reader", c do
    view = open(c)

    for {role, decision} <- [{"member", :cont}, {"reader", :halt}] do
      change_role(c, role)
      socket = :sys.get_state(view.pid).socket
      refute BarkparkWeb.Studio.Caps.admin?(socket)
      gate = Enum.find(socket.private.lifecycle.handle_event, &(&1.id == :studio_caps_gate))

      for {event, params} <- [
            {"desk-field-revert", %{"field" => "bio"}},
            {"desk-field-paste", %{"field" => "bio", "clip" => "Changed"}}
          ] do
        assert {^decision, _} = gate.function.(event, params, socket)
        assert BarkparkWeb.Studio.Caps.classify(event) == :write
      end
    end
  end

  test "a viewer cannot use the document and admin write events", c do
    change_role(c, "reader")
    {:ok, view, _} = live(c.conn, c.at)
    render_async(view, 5_000)
    before = draft(c)
    assert before.content["bio"] == "Draft biography"

    for {event, params} <- [
          {"autosave", %{"doc" => %{"bio" => "Changed"}}},
          {"save", %{}},
          {"desk-field-paste", %{"field" => "bio", "clip" => "Changed"}},
          {"desk-field-revert", %{"field" => "bio"}},
          {"desk-doc-paste", %{"clip" => "Changed"}},
          {"desk-undo", %{}},
          {"desk-comment-post", %{"body" => "Changed"}},
          {"restore-revision", %{}},
          {"new-document", %{"type" => c.type}},
          {"delete-doc", %{}},
          {"confirm-delete", %{}},
          {"confirm-discard", %{}},
          {"publish", %{}},
          {"confirm-unpublish", %{}},
          {"desk-schedule-publish", %{}},
          {"desk-schedule-cancel", %{}},
          {"bulk-publish", %{}},
          {"bulk-unpublish", %{}},
          {"shares-open", %{}},
          {"schema_action", %{}}
        ] do
      assert render_hook(view, event, params) =~ "have access to do that", event
    end

    assert draft(c).rev == before.rev
    refute has_element?(view, ~s(button[phx-click="shares-open"]))
  end

  test "a document grant cannot write another Desk document", c do
    view = with_document_grant(c)
    before = draft(c)
    params = Map.merge(EditorPost.marks(view), %{"doc" => %{"bio" => "Changed"}})

    assert render_hook(view, "autosave", params) =~ "have access to do that"
    assert draft(c).rev == before.rev
  end

  test "a document grant cannot unredact another Desk document", c do
    view = with_document_grant(c)
    assert render(view) =~ "Draft biography"
    refute render(view) =~ @secret
    assert has_element?(view, "#dk-readonly-fields[disabled]")
  end

  for event <- ~w(save autosave publish) do
    test "Desk refuses #{event} on a readerWrites schema", c do
      {:ok, schema} = Content.resolve_schema(c.type, @dataset, c.scope)

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => c.type,
            "title" => schema.title,
            "visibility" => "public",
            "fields" => schema.fields,
            "readerWrites" => %{"patchFields" => ~w(title bio email fixed)}
          },
          @dataset,
          c.scope
        )

      original = draft(c)
      {:ok, published} = Content.publish_document(c.id, c.type, @dataset, c.scope)

      {:ok, before} =
        Content.upsert_document(
          c.type,
          %{
            "doc_id" => c.id,
            "title" => original.title,
            "content" => %{original.content | "bio" => "Different draft"}
          },
          @dataset,
          c.scope
        )

      change_role(c, "reader")
      {:ok, view, _} = live(c.conn, c.at)
      render_async(view, 5_000)

      event = unquote(event)
      form = %{"bio" => "Changed"}
      params = Map.merge(EditorPost.marks(view), %{"doc" => form})

      # Save checks the held form. Supply an allowed edit so the assertion
      # exercises the seat policy before any handler-specific refusal.
      socket = :sys.get_state(view.pid).socket

      socket =
        if event == "save", do: Phoenix.Component.assign(socket, :editor_form, form), else: socket

      gate = Enum.find(socket.private.lifecycle.handle_event, &(&1.id == :studio_caps_gate))
      assert {:halt, _} = gate.function.(event, params, socket)

      assert render_hook(view, event, params) =~ "have access to do that"
      assert draft(c).rev == before.rev
      assert {:ok, %{rev: rev}} = Content.get_document(c.id, c.type, @dataset, c.scope)
      assert rev == published.rev
    end
  end

  for {open_dialog, event} <- [
        {"delete-doc", "confirm-delete"},
        {"unpublish", "confirm-unpublish"}
      ] do
    test "Desk refuses #{event} when disconnecting would remove a nested protected reference",
         c do
      {:ok, schema} = Content.resolve_schema(c.type, @dataset, c.scope)

      locked_reference = %{
        "name" => "link",
        "type" => "object",
        "fields" => [
          %{"name" => "target", "type" => "reference", "refType" => c.type, "readOnly" => true}
        ]
      }

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => c.type,
            "title" => schema.title,
            "visibility" => "public",
            "fields" => schema.fields ++ [locked_reference]
          },
          @dataset,
          c.scope
        )

      {:ok, _} = Content.publish_document(c.id, c.type, @dataset, c.scope)

      {:ok, source} =
        Content.upsert_document(
          c.type,
          %{
            "doc_id" => c.id <> "-ref",
            "title" => "Reference source",
            "content" => %{"link" => %{"target" => c.id}}
          },
          @dataset,
          c.scope
        )

      change_role(c, "member")
      {:ok, view, _} = live(c.conn, c.at)
      render_async(view, 5_000)
      EditorPost.press(view, unquote(open_dialog))
      assert EditorPost.press(view, unquote(event), %{"disconnect" => "true"}) =~ "link.target"
      assert {:ok, _} = Content.get_document(c.id, c.type, @dataset, c.scope)
      assert Repo.reload!(source).content == source.content
    end
  end

  # Plugins-off: the Sheets session runtime (Sheets.register_late_workers/1).
  @tag :requires_plugins
  test "a mounted sheet cannot write through an unrelated grant after its seat is cut", c do
    change_role(c, "member")

    with_sheet(c, %{}, fn sheet ->
      bind_grant!(c.ws, c.user, %{
        project_id: c.scope[:project_id],
        dataset: @dataset,
        type: c.type,
        doc_id: c.id,
        capabilities: ~w(read write)
      })

      {:ok, view, _} = live(c.conn, sheet_path(c, sheet))
      assert has_element?(view, "#sheet-grid-#{sheet}")
      target = with_target(view, "#sheet-grid-#{sheet}")

      render_hook(target, "edit-commit", %{"value" => "Allowed", "move" => "none"})
      assert {:ok, content} = SheetSession.peek(sheet, @dataset, c.scope)
      assert get_in(content, ["tabs", Access.at(0), "cells", "A1", "v"]) == "Allowed"

      # The role row has changed, while the component still holds its previous
      # write prop. Leave the PubSub seat announcement until after the edit.
      membership = TenancyAuth.membership(c.user.id, c.ws.id, :user)
      membership |> Ecto.Changeset.change(role: "reader") |> Repo.update!()

      assert :sys.get_state(view.pid).socket.assigns.caps.write
      render_hook(target, "edit-commit", %{"value" => "Refused", "move" => "none"})
      assert {:ok, ^content} = SheetSession.peek(sheet, @dataset, c.scope)

      Members.announce_seats_changed(c.ws.id)
      refute :sys.get_state(view.pid).socket.assigns.caps.write
    end)
  end

  for event <- ["edit-commit", "bar-commit"] do
    # Plugins-off: the Sheets session runtime (Sheets.register_late_workers/1).
    @tag :requires_plugins
    test "a refused #{event} never announces a fresh private value", c do
      with_sheet(c, %{"private" => true}, fn sheet ->
        {:ok, view, _} = live(c.conn, sheet_path(c, sheet))
        assert render_async(view, 5_000) =~ "Initial"
        target = with_target(view, "#sheet-grid-#{sheet}")

        membership = TenancyAuth.membership(c.user.id, c.ws.id, :user)
        membership |> Ecto.Changeset.change(role: "reader") |> Repo.update!()
        assert {:ok, %{applied: 1}} = sheet_op(c, sheet, "Fresh private cell")

        assert :sys.get_state(view.pid).socket.assigns.caps.write
        html = render_hook(target, unquote(event), %{"value" => "Refused", "move" => "none"})
        refute html =~ "Fresh private cell"
        assert {:ok, content} = SheetSession.peek(sheet, @dataset, c.scope)
        assert get_in(content, ["tabs", Access.at(0), "cells", "A1", "v"]) == "Fresh private cell"
      end)
    end
  end

  # Plugins-off: the Sheets session runtime (Sheets.register_late_workers/1).
  @tag :requires_plugins
  test "a non-admin sheet edit cannot change locked tabs", c do
    assert_locked_tabs(c, &sheet_path(c, &1))
  end

  # Plugins-off: the Sheets session runtime (Sheets.register_late_workers/1).
  @tag :requires_plugins
  test "Classic Studio protects locked tabs for writers and allows admin edits", c do
    studio = c.at |> String.split("/_desk/") |> hd()
    assert_locked_tabs(c, fn sheet -> "#{studio}/sheet/#{sheet}" end)
  end

  defp assert_locked_tabs(c, path) do
    change_role(c, "member")

    with_sheet(c, %{"readOnly" => true}, fn sheet ->
      assert {:ok, %{applied: 1}} = sheet_op(c, sheet, "Initial")
      {:ok, view, _} = live(c.conn, path.(sheet))
      assert render_async(view, 5_000) =~ "Initial"
      target = with_target(view, "#sheet-grid-#{sheet}")

      assert {:ok, before} = SheetSession.peek(sheet, @dataset, c.scope)
      Phoenix.PubSub.subscribe(Barkpark.PubSub, SheetSession.topic(sheet, @dataset, c.scope))
      render_hook(target, "edit-commit", %{"value" => "Locked change", "move" => "none"})
      assert :ok = SheetSession.flush(sheet, @dataset, c.scope)
      assert {:ok, ^before} = SheetSession.peek(sheet, @dataset, c.scope)
      {:ok, unchanged} = Content.get_document(Content.draft_id(sheet), "sheet", @dataset, c.scope)
      assert get_in(unchanged.content, ["tabs", Access.at(0), "cells", "A1", "v"]) == "Initial"
      refute_received {:sheets_op, %{changed: %{"A1" => %{"v" => "Locked change"}}}}

      change_role(c, "admin")
      :sys.get_state(view.pid)
      render_hook(target, "edit-commit", %{"value" => "Admin change", "move" => "none"})
      assert :ok = SheetSession.flush(sheet, @dataset, c.scope)
      {:ok, stored} = Content.get_document(Content.draft_id(sheet), "sheet", @dataset, c.scope)
      assert get_in(stored.content, ["tabs", Access.at(0), "cells", "A1", "v"]) == "Admin change"
    end)
  end

  # Plugins-off: the Sheets session runtime (Sheets.register_late_workers/1).
  @tag :requires_plugins
  test "a docs share receives Classic sheet deltas and still requires a seat on Desk", c do
    studio = c.at |> String.split("/_desk/") |> hd()
    Barkpark.SharingFixtures.plant_shares!("#{c.ws.slug}/default/#{@dataset}:docs:read")

    with_sheet(c, %{}, fn sheet ->
      path = "#{studio}/sheet/#{sheet}"
      {:ok, reader, _html} = live(scoped_conn(), path)
      html = render_async(reader, 5_000)
      assert :sys.get_state(reader.pid).socket.assigns.share_access == :read
      assert has_element?(reader, "#sheet-grid-#{sheet}")
      assert html =~ "Initial"

      assert {:error, {:redirect, _}} =
               live(scoped_conn(), sheet_path(c, sheet))

      Phoenix.PubSub.subscribe(Barkpark.PubSub, SheetSession.topic(sheet, @dataset, c.scope))
      assert {:ok, %{applied: 1}} = sheet_op(c, sheet, "Shared live value")
      assert_receive {:sheets_op, %{changed: %{"A1" => %{"v" => "Shared live value"}}}}

      :sys.get_state(reader.pid)
      assert render(reader) =~ "Shared live value"
    end)
  end

  # Plugins-off: the Sheets session runtime (Sheets.register_late_workers/1).
  @tag :requires_plugins
  test "a viewer's sheet hides private tabs on mount, in live deltas and after a seat cut", c do
    with_sheet(c, %{"private" => true}, fn sheet ->
      assert {:ok, %{applied: 1}} = sheet_op(c, sheet, "Before viewer mounted")

      reader = user!(c.ws, "reader", c.n)
      {:ok, raw} = Accounts.create_user_session_token(reader)
      reader_conn = Plug.Test.init_test_session(scoped_conn(), %{"user_session" => raw})
      {:ok, viewer, _} = live(reader_conn, sheet_path(c, sheet))
      {:ok, writer, _} = live(c.conn, sheet_path(c, sheet))
      html = render_async(viewer, 5_000)
      writer_html = render_async(writer, 5_000)

      assert has_element?(viewer, "#sheet-grid-#{sheet}")
      assert writer_html =~ "Before viewer mounted"
      refute html =~ "Before viewer mounted"

      Phoenix.PubSub.subscribe(Barkpark.PubSub, SheetSession.topic(sheet, @dataset, c.scope))
      assert {:ok, %{applied: 1}} = sheet_op(c, sheet, "Private live update")
      assert_receive {:sheets_op, %{changed: %{"A1" => %{"v" => "Private live update"}}}}

      # Each host relays the PubSub frame to its grid with send_update.
      :sys.get_state(writer.pid)
      :sys.get_state(viewer.pid)
      assert render(writer) =~ "Private live update"
      viewer_html = render(viewer)
      refute viewer_html =~ "Private live update"
      refute viewer_html =~ "A1 cleared"

      change_role(c, "reader")
      :sys.get_state(writer.pid)
      refute render(writer) =~ "Private live update"

      change_role(c, "admin")
      :sys.get_state(writer.pid)
      assert render(writer) =~ "Private live update"
    end)
  end

  for seat_change <- [:demoted, :revoked] do
    # Plugins-off: the Sheets session runtime (Sheets.register_late_workers/1).
    @tag :requires_plugins
    test "a #{seat_change} seat cannot read a queued sheet delta before notification", c do
      with_sheet(c, %{"private" => true}, fn sheet ->
        {:ok, view, _} = live(c.conn, sheet_path(c, sheet))
        assert render_async(view, 5_000) =~ "Initial"

        membership = TenancyAuth.membership(c.user.id, c.ws.id, :user)

        case unquote(seat_change) do
          :demoted -> membership |> Ecto.Changeset.change(role: "reader") |> Repo.update!()
          :revoked -> Repo.delete!(membership)
        end

        assert {:ok, %{applied: 1}} = sheet_op(c, sheet, "Secret queued value")
        :sys.get_state(view.pid)
        refute render(view) =~ "Secret queued value"
      end)
    end
  end

  test "a queued delta from the previous sheet is ignored after navigation", c do
    with_sheet(c, %{}, fn sheet ->
      previous = c.id <> "-previous"

      {:ok, _} =
        Content.upsert_document(
          "sheet",
          %{
            "doc_id" => previous,
            "title" => "Previous sheet",
            "content" => %{
              "tabs" => [%{"name" => "Data", "cells" => %{"A1" => %{"v" => "Previous value"}}}]
            }
          },
          @dataset,
          c.scope
        )

      {:ok, view, _} = live(c.conn, sheet_path(c, previous))
      assert render_async(view, 5_000) =~ "Previous value"
      render_patch(view, sheet_path(c, sheet))
      assert render_async(view, 5_000) =~ "Initial"

      send(
        view.pid,
        {:sheets_op,
         %{
           sheet_id: previous,
           rev: 1,
           tab: 0,
           changed: %{"A1" => %{"v" => "Stale sheet value"}}
         }}
      )

      :sys.get_state(view.pid)
      html = render(view)
      refute html =~ "Stale sheet value"
      assert html =~ "Initial"
    end)
  end

  defp with_sheet(c, opts, fun) do
    field =
      Map.merge(%{"name" => "tabs", "type" => "arrayOf", "of" => %{"type" => "object"}}, opts)

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "sheet", "title" => "Sheets", "fields" => [field]},
        @dataset,
        c.scope
      )

    sheet = c.id <> "-sheet"

    {:ok, _} =
      Content.upsert_document(
        "sheet",
        %{
          "doc_id" => sheet,
          "title" => "Seat cut sheet",
          "content" => %{
            "tabs" => [%{"name" => "Data", "cells" => %{"A1" => %{"v" => "Initial"}}}]
          }
        },
        @dataset,
        c.scope
      )

    try do
      fun.(sheet)
    after
      SheetSession.stop(sheet, @dataset, c.scope)
    end
  end

  defp sheet_path(c, sheet),
    do: c.at |> String.split("/_desk/") |> hd() |> Kernel.<>("/_desk/sheet;#{sheet}")

  defp sheet_op(c, sheet, value) do
    op = %{"op" => "set_cell", "tab" => 0, "ref" => "A1", "raw" => value}
    SheetSession.apply_ops(sheet, @dataset, [op], nil, c.scope)
  end

  defp with_document_grant(c) do
    change_role(c, "reader")

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => c.id <> "-granted", "title" => "Granted document"},
        @dataset,
        c.scope
      )

    bind_grant!(c.ws, c.user, %{
      project_id: c.scope[:project_id],
      dataset: @dataset,
      type: c.type,
      doc_id: c.id <> "-granted",
      capabilities: ~w(read write)
    })

    {:ok, view, _} = live(c.conn, c.at)
    render_async(view, 5_000)
    view
  end

  test "an editor can save a draft while the protected field stays locked", c do
    change_role(c, "member")
    {:ok, view, _} = live(c.conn, c.at)
    render_async(view, 5_000)

    assert has_element?(view, ~s(#editor-form [data-readonly-field="fixed"]))
    refute has_element?(view, "#dk-readonly-fields[disabled]")

    view |> form("#editor-form") |> render_change(%{"doc" => %{"bio" => "Edited biography"}})
    assert draft(c).content["bio"] == "Edited biography"

    params = Map.merge(EditorPost.marks(view), %{"doc" => %{"fixed" => "Overwritten"}})
    render_hook(view, "autosave", params)
    assert draft(c).content["fixed"] == "Locked value"
    assert render_hook(view, "bulk-publish", %{}) =~ "have access to do that"
    refute has_element?(view, ~s(button[phx-click="shares-open"]))
  end

  # #26776: Copy field and Paste field are classified in `Caps` (copy :read,
  # paste :write), so a write seat that is not admin runs both on the desk.
  # Unclassified, each would fall to Caps' default deny (admin only).
  test "a member can copy a field and paste it on the desk", c do
    change_role(c, "member")
    {:ok, view, _} = live(c.conn, c.at)
    render_async(view, 5_000)

    refute render_hook(view, "desk-field-copy", %{"field" => "bio"}) =~ "have access to do that"
    assert_push_event(view, "desk:field-copied", %{field: "bio", json: json})

    clip = json |> Jason.decode!() |> put_in(["barkpark", "field", "value"], "Pasted biography")
    pressed = Map.take(EditorPost.marks(view), ["_bp_doc"])
    params = Map.merge(pressed, %{"field" => "bio", "clip" => Jason.encode!(clip)})
    refute render_hook(view, "desk-field-paste", params) =~ "have access to do that"
    assert draft(c).content["bio"] == "Pasted biography"
  end

  test "a contributor can open the editor but cannot publish or schedule publication", c do
    change_role(c, "contributor")
    {:ok, view, _} = live(c.conn, c.at)
    render_async(view, 5_000)
    view |> form("#editor-form") |> render_change(%{"doc" => %{"bio" => "Contributor edit"}})
    assert draft(c).content["bio"] == "Contributor edit"

    before = draft(c)
    params = EditorPost.mark(view)

    for event <- ~w(publish unpublish desk-schedule-open) do
      assert render_hook(view, event, params) =~ "Your role can edit drafts", event
    end

    at = NaiveDateTime.utc_now() |> NaiveDateTime.add(172_800) |> NaiveDateTime.to_iso8601()

    assert render_hook(view, "desk-schedule-publish", Map.put(params, "at", at)) =~
             "Your role can edit drafts"

    assert Content.ScheduledPublishes.list(@dataset, %{"id" => c.id, "status" => "all"}, c.scope) ==
             []

    assert draft(c) == before
    assert {:error, :not_found} = Content.get_document(c.id, c.type, @dataset, c.scope)
  end

  defp change_role(c, role) do
    assert {:ok, _} = Members.update_role(c.ws.id, %{type: :user, id: c.user.id}, role)
  end

  defp draft(c) do
    assert {:ok, doc} = Content.get_document(Content.draft_id(c.id), c.type, @dataset, c.scope)
    doc
  end

  test "CONTROL: another seat's change keeps the admin on the desk", c do
    view = open(c)
    other = user!(c.ws, "member", c.n)
    {:ok, _} = Members.update_role(c.ws.id, %{type: :user, id: other.id}, "reader")

    # The seat change was heard (the LiveView has handled it), and the
    # desk is still open with its editor.
    :sys.get_state(view.pid)
    assert Process.alive?(view.pid)
    assert render(view) =~ @secret
  end
end
