defmodule BarkparkWeb.Studio.DeskPaneReadRedactionTest do
  @moduledoc """
  task-27aec1c173c4e45d — a desk pane's read (`PaneComponent.read/5`)
  redacts a document for a viewer the write tier denies (`ViewerClamp`), as
  the editor does.

  The read runs outside the socket's process, so it takes the viewer from
  whoever starts it (`ViewerClamp.viewer/1`, carried in the scope as
  `viewer:`): the pane's own load, the desk's refresh, and a hover's
  read-ahead. Before, it read the document raw, so a document pane drawn
  read-only beside another (a followed reference) showed every private
  value, and the document a hover hands to the editor held them too.

  The viewer is an admin whose seat is cut to a read-only role while the
  desk is open (`/_desk` admits only admins at mount). Such a socket's hover
  ("warm") is refused today by the Studio's event gate (`Caps`: not a safe
  event, so admin only); the read it would run is covered by the last test.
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
  alias BarkparkWeb.Studio.Desk.EditorHost
  alias BarkparkWeb.Studio.Desk.ItemRefs
  alias BarkparkWeb.Studio.Desk.LiveRefresh
  alias BarkparkWeb.Studio.Desk.PaneComponent
  alias BarkparkWeb.Studio.Desk.PublishedView
  alias BarkparkWeb.Studio.Desk.Refs
  alias BarkparkWeb.Studio.Desk.RevisionView
  alias Phoenix.LiveView.AsyncResult

  @dataset "production"
  @secret "Panesecretword"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "dhr-#{n}", name: "Hover redaction #{n}"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    # A read-only custom role: no built-in role lacks `write`.
    {:ok, role} = Repo.insert(Role.changeset(%Role{}, %{name: "reader", workspace_id: ws.id}))

    {:ok, _} =
      Repo.insert(
        RolePermission.changeset(%RolePermission{}, %{role_id: role.id, action: "read"})
      )

    {:ok, user} =
      Accounts.register_user(%{email: "dhr-#{n}@example.com", password: "correct-horse-battery"})

    {:ok, seat} = TenancyAuth.create_membership(ws.id, user.id, "admin", "user")
    {:ok, raw} = Accounts.create_user_session_token(user)

    type = "dhr_#{n}"
    target = "dhr_t_#{n}"
    id = "dhr-#{n}"
    author = "dhr-a-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => target,
          "title" => "Author #{n}",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Name", "type" => "string"}]
        },
        @dataset,
        scope
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Story #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "bio", "title" => "Bio", "type" => "string"},
            %{"name" => "email", "title" => "Email", "type" => "string", "private" => true},
            %{"name" => "author", "title" => "Author", "type" => "reference", "to" => [target]}
          ]
        },
        @dataset,
        scope
      )

    {:ok, _} =
      Content.create_document(target, %{"doc_id" => author, "title" => "Ada"}, @dataset, scope)

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => id,
          "title" => "Story",
          "bio" => "Story bio",
          "email" => @secret,
          "author" => %{"_ref" => author, "_type" => "reference"}
        },
        @dataset,
        scope
      )

    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"

    {
      :ok,
      # The story, then its author opened beside it: the story pane is read-only.
      conn: Plug.Test.init_test_session(conn, %{"user_session" => raw}),
      seat: seat,
      ws: ws,
      scope: scope,
      target: target,
      type: type,
      id: id,
      author: author,
      base: base,
      path: "#{base}/#{type};#{id};#{author},type=#{target},parentRefPath=author"
    }
  end

  @pane ~s([data-pane-index="2"])

  defp demote!(c) do
    {:ok, _} = c.seat |> Ecto.Changeset.change(role: "reader") |> Repo.update()
    assert %Membership{role: "reader"} = Repo.get!(Membership, c.seat.id)
  end

  defp fields(view) do
    assert eventually(fn -> has_element?(view, "#{@pane} dl.dk-fields") end, 100)
    view |> element("#{@pane} dl.dk-fields") |> render()
  end

  defp eventually(fun, 0), do: fun.()

  defp eventually(fun, tries) do
    if fun.(), do: true, else: Process.sleep(20) && eventually(fun, tries - 1)
  end

  test "a read-only viewer's document pane draws no private value", c do
    {:ok, view, _} = live(c.conn, "#{c.base}/#{c.type}")
    demote!(c)
    render_patch(view, c.path)

    html = fields(view)
    assert html =~ "Story bio"
    refute html =~ @secret
  end

  test "a seat cut while the pane is open: its next read draws no private value", c do
    {:ok, view, _} = live(c.conn, c.path)
    # CONTROL first: the admin's pane carries the private value.
    assert fields(view) =~ @secret

    demote!(c)

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => Content.draft_id(c.id),
          "title" => "Story",
          "content" => %{
            "bio" => "Story bio two",
            "email" => @secret,
            "author" => %{"_ref" => c.author, "_type" => "reference"}
          }
        },
        @dataset,
        c.scope
      )

    assert eventually(
             fn -> has_element?(view, "#{@pane} dl.dk-fields", "Story bio two") end,
             100
           )

    refute fields(view) =~ @secret
  end

  # A hover's read is taken for the viewer at the hover. The seat is cut
  # after it, and the document then opens as a pane before another: the pane
  # must not take the hover's raw read (rev-29492, #35937 round 1, P4).
  test "a writer's hover read is not drawn once the seat is cut", c do
    {:ok, view, _} = live(c.conn, "#{c.base}/#{c.type}")

    assert eventually(
             fn -> has_element?(view, ~s([data-pane-index="1"] a[data-desk-row])) end,
             100
           )

    view
    |> element("#desk-panes")
    |> render_hook("warm", %{"href" => "#{c.base}/#{c.type};#{c.id}"})

    render_async(view, 5_000)
    assert inspect(:sys.get_state(view.pid).socket.assigns.warm) =~ @secret

    demote!(c)
    render_patch(view, c.path)
    render_async(view, 5_000)

    html = fields(view)
    assert html =~ "Story bio"
    refute html =~ @secret
  end

  test "CONTROL: an admin's document pane draws the private value", c do
    {:ok, view, _} = live(c.conn, "#{c.base}/#{c.type}")
    render_patch(view, c.path)

    assert fields(view) =~ @secret
  end

  test "a document pane's read is redacted for the viewer it carries, raw without one", c do
    pane = %{kind: :doc, id: c.id, type: c.type}
    viewer = %Barkpark.Content.CallerContext{} = Barkpark.Content.CallerContext.anonymous()

    redacted =
      PaneComponent.read_pane(pane, nil, @dataset, [{:viewer, viewer} | c.scope], :warm)

    raw = PaneComponent.read_pane(pane, nil, @dataset, c.scope, :warm)

    assert inspect(redacted) =~ "Story bio"
    refute inspect(redacted) =~ @secret
    assert inspect(raw) =~ @secret
  end

  test "a writer's in-flight read is dropped and prior writer data clears when refresh sees a cut seat",
       c do
    test_pid = self()
    doc_id = c.id

    {:ok, view, _} = live(c.conn, c.path)
    # CONTROL: prior writer result with the private value is on screen.
    assert fields(view) =~ @secret

    on_exit(fn -> Application.delete_env(:barkpark, PaneComponent) end)

    Application.put_env(:barkpark, PaneComponent,
      reader: fn
        %{kind: :doc, id: ^doc_id} = pane, node, dataset, scope, title ->
          tag = if Keyword.get(scope, :viewer), do: :viewer_read, else: :writer_read
          send(test_pid, {tag, self()})

          receive do
            :release -> PaneComponent.read(pane, node, dataset, scope, title)
          end

        pane, node, dataset, scope, title ->
          PaneComponent.read(pane, node, dataset, scope, title)
      end
    )

    # Start a writer refresh read and hold it in flight.
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => Content.draft_id(c.id),
          "title" => "Story",
          "content" => %{
            "bio" => "Story bio writer",
            "email" => @secret,
            "author" => %{"_ref" => c.author, "_type" => "reference"}
          }
        },
        @dataset,
        c.scope
      )

    assert_receive {:writer_read, writer_pid}, 5_000

    # Cut the seat while the writer read is still in flight, then trigger another refresh.
    demote!(c)

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => Content.draft_id(c.id),
          "title" => "Story",
          "content" => %{
            "bio" => "Story bio viewer",
            "email" => @secret,
            "author" => %{"_ref" => c.author, "_type" => "reference"}
          }
        },
        @dataset,
        c.scope
      )

    assert_receive {:viewer_read, viewer_pid}, 5_000
    send(writer_pid, :release)

    # While the replacement viewer read is loading, prior writer data must be gone
    # and the writer's in-flight read must not render.
    refute render(view) =~ @secret

    send(viewer_pid, :release)
    assert eventually(fn -> fields(view) =~ "Story bio viewer" end, 100)
    refute fields(view) =~ @secret
  end

  test "handle_async and shared updates drop a mismatched writer payload without adopting or sharing it",
       c do
    pane = %{kind: :doc, id: c.id, type: c.type}
    key = PaneComponent.data_key(pane, @dataset, nil)
    viewer = %Barkpark.Content.CallerContext{} = Barkpark.Content.CallerContext.anonymous()
    raw = PaneComponent.read_pane(pane, nil, @dataset, c.scope, :pane)
    assert inspect(raw) =~ @secret

    socket = %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        id: "desk-pane-2",
        pane: pane,
        data_key: key,
        viewer: viewer,
        data: AsyncResult.loading(),
        in_flight: true,
        again: false,
        sharers: ["desk-pane-3"]
      }
    }

    {:noreply, after_async} =
      PaneComponent.handle_async(:load, {:ok, {key, nil, raw}}, socket)

    refute after_async.assigns.data.ok?
    assert after_async.assigns.data.result == nil
    refute after_async.assigns.in_flight
    assert after_async.assigns.sharers == ["desk-pane-3"]

    {:ok, after_shared} =
      PaneComponent.update(%{shared: {key, nil, AsyncResult.ok(raw)}}, socket)

    refute after_shared.assigns.data.ok?
    assert after_shared.assigns.data.result == nil
  end

  test "an automatic retry after a seat cut recomputes the viewer and redacts the document pane",
       c do
    doc_id = c.id
    down = :counters.new(1, [])
    :counters.put(down, 1, 1)

    Application.put_env(:barkpark, LiveRefresh, retry_waits_ms: [60, 60, 60, 60, 120, 120, 200])

    Application.put_env(:barkpark, PaneComponent,
      reader: fn
        %{kind: :doc, id: ^doc_id} = pane, node, dataset, scope, title ->
          if :counters.get(down, 1) == 1 do
            raise RuntimeError, "transient outage"
          else
            PaneComponent.read(pane, node, dataset, scope, title)
          end

        pane, node, dataset, scope, title ->
          PaneComponent.read(pane, node, dataset, scope, title)
      end
    )

    on_exit(fn ->
      Application.delete_env(:barkpark, LiveRefresh)
      Application.delete_env(:barkpark, PaneComponent)
    end)

    # Mount as admin: initial doc read fails and schedules automatic retries while desk_viewer is nil.
    {:ok, view, _} = live(c.conn, c.path)
    assert eventually(fn -> has_element?(view, "#{@pane} [role='alert']") end, 100)

    # Cut the seat before the backend recovers; no save or click occurs.
    demote!(c)
    :counters.put(down, 1, 0)

    assert eventually(fn -> has_element?(view, "#{@pane} dl.dk-fields") end, 150)
    html = fields(view)
    assert html =~ "Story bio"
    refute html =~ @secret
  end

  # A refresh is queued (`send_update`): one asked while the seat was a
  # writer's can run after a patch drew the pane for the viewer it is now.
  # It must neither put the writer back as the pane's viewer nor start a raw
  # read (#35937 round 2, P2).
  test "a refresh queued before a seat cut runs after the patch: the pane reads for the viewer",
       c do
    test_pid = self()
    doc_id = c.id

    {:ok, view, _} = live(c.conn, c.path)
    # CONTROL: the writer's pane carries the private value.
    assert fields(view) =~ @secret
    pane_id = pane_id(view)

    on_exit(fn -> Application.delete_env(:barkpark, PaneComponent) end)

    Application.put_env(:barkpark, PaneComponent,
      reader: fn
        %{kind: :doc, id: ^doc_id} = pane, node, dataset, scope, title ->
          tag = if Keyword.get(scope, :viewer), do: :viewer_read, else: :writer_read
          send(test_pid, {tag, self()})
          PaneComponent.read(pane, node, dataset, scope, title)

        pane, node, dataset, scope, title ->
          PaneComponent.read(pane, node, dataset, scope, title)
      end
    )

    demote!(c)
    # The patch draws the pane for the viewer: its read is redacted.
    render_patch(view, c.path)
    assert_receive {:viewer_read, _}, 5_000
    render_async(view, 5_000)

    # The refresh the page queued while the seat was a writer's (`viewer:
    # nil`, as `LiveRefresh` asked it then) lands only now.
    Phoenix.LiveView.send_update(view.pid, PaneComponent, id: pane_id, refresh: true, viewer: nil)
    render(view)
    render_async(view, 5_000)

    refute_received {:writer_read, _}
    assert eventually(fn -> fields(view) =~ "Story bio" end, 100)
    refute fields(view) =~ @secret
    refute render(view) =~ @secret
    refute_received {:writer_read, _}
  end

  # The Retry button of a failed document pane, clicked after the seat was
  # cut and the store came back: the read takes a viewer asked afresh, not
  # the writer's the pane was drawn with (#35937 round 2, P2).
  test "the Retry button after a seat cut recomputes the viewer and redacts the document pane",
       c do
    doc_id = c.id
    down = :counters.new(1, [])
    :counters.put(down, 1, 1)

    # No automatic retry: only the button reads again.
    Application.put_env(:barkpark, LiveRefresh, retry_waits_ms: [])

    Application.put_env(:barkpark, PaneComponent,
      reader: fn
        %{kind: :doc, id: ^doc_id} = pane, node, dataset, scope, title ->
          if :counters.get(down, 1) == 1 do
            raise RuntimeError, "transient outage"
          else
            PaneComponent.read(pane, node, dataset, scope, title)
          end

        pane, node, dataset, scope, title ->
          PaneComponent.read(pane, node, dataset, scope, title)
      end
    )

    on_exit(fn ->
      Application.delete_env(:barkpark, LiveRefresh)
      Application.delete_env(:barkpark, PaneComponent)
    end)

    # Mounted as a writer: the document pane's read fails and keeps its Retry.
    {:ok, view, _} = live(c.conn, c.path)
    assert eventually(fn -> has_element?(view, "#{@pane} [role='alert']") end, 100)

    demote!(c)
    :counters.put(down, 1, 0)

    view |> element("#{@pane} [role='alert'] button", "Retry") |> render_click()
    render_async(view, 5_000)

    assert eventually(fn -> has_element?(view, "#{@pane} dl.dk-fields") end, 150)
    html = fields(view)
    assert html =~ "Story bio"
    refute html =~ @secret
  end

  # A service token (one no user owns) holding `admin`, on a seat cut to a
  # read-only role. `CallerContext.from_conn/1` grades such a token by that
  # permission alone, apart from the seat, so the pane's read came back
  # `is_admin: true` and `Envelope.redact/4` skipped it (#35937 round 3, P2).
  test "a service token holding admin on a read-only seat: its document pane is redacted", c do
    raw = "dhr-svc-" <> Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
    perms = ["read", "write", "admin"]
    {:ok, token} = Barkpark.Auth.create_token(raw, "Desk service", @dataset, perms, c.ws.id)

    assert is_nil(token.owner_user_id)
    conn = Plug.Test.init_test_session(scoped_conn(), %{"api_token" => raw})

    {:ok, view, _} = live(conn, c.path)
    # CONTROL: the token's admin seat reads the private value.
    assert fields(view) =~ @secret

    seat =
      Repo.get_by!(Membership,
        workspace_id: c.ws.id,
        principal_id: token.id,
        principal_type: "api_token"
      )

    {:ok, _} = seat |> Ecto.Changeset.change(role: "reader") |> Repo.update()

    render_patch(view, c.path)
    render_async(view, 5_000)

    assert eventually(fn -> fields(view) =~ "Story bio" end, 100)
    refute fields(view) =~ @secret
    refute view |> element(@pane) |> render() =~ @secret

    # The token still says `admin`; the seat it is on does not.
    assert %CallerContext{token_id: token_id, roles: roles, is_admin: false} =
             :sys.get_state(view.pid).socket.assigns.desk_viewer

    assert token_id == token.id
    assert "admin" in roles
  end

  # The Retry of a failed document pane asks the seat afresh, in the page's
  # process (`ViewerClamp.viewer/1`: the membership read). With the store
  # down that read raised `DBConnection.ConnectionError` there and took the
  # whole desk down, every pane with it (#35937 round 3, P2).
  test "Retry while the store is down keeps the desk mounted and the Retry card", c do
    doc_id = c.id
    down = :counters.new(1, [])
    :counters.put(down, 1, 1)

    # No automatic retry: only the button reads again.
    Application.put_env(:barkpark, LiveRefresh, retry_waits_ms: [])

    Application.put_env(:barkpark, PaneComponent,
      reader: fn
        %{kind: :doc, id: ^doc_id} = pane, node, dataset, scope, title ->
          if :counters.get(down, 1) == 1 do
            raise DBConnection.ConnectionError,
                  "connection not available and request was dropped from queue after 2000ms"
          else
            PaneComponent.read(pane, node, dataset, scope, title)
          end

        pane, node, dataset, scope, title ->
          PaneComponent.read(pane, node, dataset, scope, title)
      end
    )

    on_exit(fn ->
      Application.delete_env(:barkpark, LiveRefresh)
      Application.delete_env(:barkpark, PaneComponent)
    end)

    {:ok, view, _} = live(c.conn, c.path)
    assert eventually(fn -> has_element?(view, "#{@pane} [role='alert']") end, 100)

    # A pool whose store is down: every checkout from it is dropped.
    {:ok, dead} = dead_pool()
    on_exit(fn -> Repo.stop_export_pool(dead) end)

    # PRECONDITION: on it, the membership read raises the outage's error.
    assert_raise DBConnection.ConnectionError, fn ->
      on_repo(dead, fn -> TenancyAuth.membership(c.seat.principal_id, c.ws.id, :user) end)
    end

    # The page's own reads now go to the store that is down.
    page_repo(view, dead)

    ExUnit.CaptureLog.capture_log(fn ->
      view |> element("#{@pane} [role='alert'] button", "Retry") |> render_click()
      # The click is answered before the page takes the pane's message.
      render(view)
    end)

    assert Process.alive?(view.pid)
    assert has_element?(view, "#{@pane} [role='alert'] button", "Retry")
    refute has_element?(view, "#{@pane} dl.dk-fields")

    # The store is back: the same card reads the pane.
    page_repo(view, Repo)
    :counters.put(down, 1, 0)

    view |> element("#{@pane} [role='alert'] button", "Retry") |> render_click()
    render_async(view, 5_000)
    assert eventually(fn -> fields(view) =~ "Story bio" end, 100)
  end

  # For a type with no `title` field, the writer copies its preview-title
  # field into the stored `title` (`TitleDerivation`). A private such field
  # left the copy in the pane's header and in the document a hover hands the
  # editor, beside content redacted of it (#35937 round 3, P2).
  test "a private preview-title source names neither the pane header nor the hover's editor doc",
       c do
    n = System.unique_integer([:positive])
    codename = "Privatecodename#{n}"
    type = "dhr_n_#{n}"
    id = "dhr-n-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Agent #{n}",
          "visibility" => "public",
          "list_preview" => %{"title" => "codename"},
          "fields" => [
            %{"name" => "codename", "title" => "Codename", "type" => "string", "private" => true},
            %{"name" => "bio", "title" => "Bio", "type" => "string"},
            %{"name" => "author", "title" => "Author", "type" => "reference", "to" => [c.target]}
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, doc} =
      Content.create_document(
        type,
        %{
          "doc_id" => id,
          "codename" => codename,
          "bio" => "Agent bio",
          "author" => %{"_ref" => c.author, "_type" => "reference"}
        },
        @dataset,
        c.scope
      )

    # PRECONDITION: the stored title is the writer's copy of the private field.
    assert doc.title == codename

    path = "#{c.base}/#{type};#{id};#{c.author},type=#{c.target},parentRefPath=author"
    {:ok, view, _} = live(c.conn, path)
    # CONTROL: the writer's pane is named by it.
    assert fields(view) =~ "Agent bio"
    assert view |> element(@pane) |> render() =~ codename

    demote!(c)
    render_patch(view, path)
    render_async(view, 5_000)

    assert eventually(fn -> fields(view) =~ "Agent bio" end, 100)
    refute fields(view) =~ codename
    refute view |> element("#{@pane} .dk-big-title") |> render() =~ codename
    refute view |> element(@pane) |> render() =~ codename

    # The hover's read-ahead, for the viewer the page asked (`DeskLive`'s
    # "warm"): what it hands the editor names the document without it too.
    viewer = :sys.get_state(view.pid).socket.assigns.desk_viewer
    assert %CallerContext{} = viewer
    pane = %{kind: :doc, id: id, type: type}
    scope = PaneComponent.with_viewer(c.scope, viewer)
    data = PaneComponent.read_pane(pane, nil, @dataset, scope, :warm)

    assert inspect(data) =~ "Agent bio"
    assert {{^type, ^id}, {%{} = editor_doc, _draft?, _published?}} = data.editor_doc
    refute inspect(editor_doc) =~ codename
    refute inspect(data) =~ codename
  end

  # A schema that declares `title` private and stores it in the `title` column:
  # after demotion, `clamp_title/4` must redact the column too so it appears in
  # neither the pane header, nor the field list, nor the hover's `editor_doc`
  # (#35937 round 4, P2).
  test "a declared private title field is redacted from pane header, field list, and hover editor doc",
       c do
    n = System.unique_integer([:positive])
    secret_title = "Declaredprivatetitle#{n}"
    type = "dhr_pt_#{n}"
    id = "dhr-pt-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Dossier #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string", "private" => true},
            %{"name" => "bio", "title" => "Bio", "type" => "string"},
            %{"name" => "author", "title" => "Author", "type" => "reference", "to" => [c.target]}
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, doc} =
      Content.create_document(
        type,
        %{
          "doc_id" => id,
          "title" => secret_title,
          "bio" => "Dossier bio",
          "author" => %{"_ref" => c.author, "_type" => "reference"}
        },
        @dataset,
        c.scope
      )

    # PRECONDITION: the private title is stored in the `title` column.
    assert doc.title == secret_title

    path = "#{c.base}/#{type};#{id};#{c.author},type=#{c.target},parentRefPath=author"
    {:ok, view, _} = live(c.conn, path)
    # CONTROL: the writer's pane shows the private title.
    assert fields(view) =~ secret_title
    assert view |> element(@pane) |> render() =~ secret_title

    demote!(c)
    render_patch(view, path)
    render_async(view, 5_000)

    assert eventually(fn -> fields(view) =~ "Dossier bio" end, 100)
    refute fields(view) =~ secret_title
    refute view |> element("#{@pane} .dk-big-title") |> render() =~ secret_title
    refute view |> element(@pane) |> render() =~ secret_title

    viewer = :sys.get_state(view.pid).socket.assigns.desk_viewer
    assert %CallerContext{} = viewer
    pane = %{kind: :doc, id: id, type: type}
    scope = PaneComponent.with_viewer(c.scope, viewer)
    data = PaneComponent.read_pane(pane, nil, @dataset, scope, :warm)

    assert inspect(data) =~ "Dossier bio"
    assert {{^type, ^id}, {%{} = editor_doc, _draft?, _published?}} = data.editor_doc
    assert editor_doc.title == nil
    refute inspect(editor_doc) =~ secret_title
    refute inspect(data) =~ secret_title
  end

  # A read-only pane with a public reference to a target document named by a
  # private preview field (or a declared private `title`): reference resolution
  # must clamp each target for the viewer so its card never leaks the private
  # title (#35937 round 4, P2).
  test "a reference card redacts a target's private preview title and declared private title for a viewer",
       c do
    n = System.unique_integer([:positive])
    secret_codename = "Targetprivcodename#{n}"
    secret_titled = "Targetprivtitle#{n}"
    priv_preview_type = "dhr_tp_#{n}"
    priv_titled_type = "dhr_tt_#{n}"
    src_type = "dhr_src_#{n}"
    priv_preview_id = "dhr-tp-#{n}"
    priv_titled_id = "dhr-tt-#{n}"
    src_id = "dhr-src-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => priv_preview_type,
          "title" => "Secret Agent #{n}",
          "visibility" => "public",
          "list_preview" => %{"title" => "codename"},
          "fields" => [
            %{"name" => "codename", "title" => "Codename", "type" => "string", "private" => true},
            %{"name" => "bio", "title" => "Bio", "type" => "string"}
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => priv_titled_type,
          "title" => "Secret File #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string", "private" => true},
            %{"name" => "bio", "title" => "Bio", "type" => "string"}
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => src_type,
          "title" => "Report #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "bio", "title" => "Bio", "type" => "string"},
            %{
              "name" => "agent",
              "title" => "Agent",
              "type" => "reference",
              "to" => [priv_preview_type]
            },
            %{
              "name" => "dossier",
              "title" => "Dossier",
              "type" => "reference",
              "to" => [priv_titled_type]
            },
            %{"name" => "author", "title" => "Author", "type" => "reference", "to" => [c.target]}
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, target_preview} =
      Content.create_document(
        priv_preview_type,
        %{
          "doc_id" => priv_preview_id,
          "codename" => secret_codename,
          "bio" => "Public agent bio"
        },
        @dataset,
        c.scope
      )

    assert target_preview.title == secret_codename

    {:ok, target_titled} =
      Content.create_document(
        priv_titled_type,
        %{"doc_id" => priv_titled_id, "title" => secret_titled, "bio" => "Public file bio"},
        @dataset,
        c.scope
      )

    assert target_titled.title == secret_titled

    {:ok, _} =
      Content.create_document(
        src_type,
        %{
          "doc_id" => src_id,
          "title" => "Public Report",
          "bio" => "Report bio",
          "agent" => %{"_ref" => priv_preview_id, "_type" => "reference"},
          "dossier" => %{"_ref" => priv_titled_id, "_type" => "reference"},
          "author" => %{"_ref" => c.author, "_type" => "reference"}
        },
        @dataset,
        c.scope
      )

    path = "#{c.base}/#{src_type};#{src_id};#{c.author},type=#{c.target},parentRefPath=author"
    {:ok, view, _} = live(c.conn, path)
    # CONTROL: the writer sees both private target titles on the reference cards.
    writer_fields = fields(view)
    assert writer_fields =~ secret_codename
    assert writer_fields =~ secret_titled
    assert writer_fields =~ "Ada"

    demote!(c)
    render_patch(view, path)
    render_async(view, 5_000)

    assert eventually(fn -> fields(view) =~ "Report bio" end, 100)
    viewer_fields = fields(view)
    refute viewer_fields =~ secret_codename
    refute viewer_fields =~ secret_titled
    refute view |> element(@pane) |> render() =~ secret_codename
    refute view |> element(@pane) |> render() =~ secret_titled
    assert viewer_fields =~ priv_preview_id
    assert viewer_fields =~ priv_titled_id
    assert viewer_fields =~ "Ada"

    # Sibling path: `Refs.titles/3` (used by ItemRefs and ReviewChanges) and hover `:warm`.
    viewer = :sys.get_state(view.pid).socket.assigns.desk_viewer
    assert %CallerContext{} = viewer
    viewer_scope = PaneComponent.with_viewer(c.scope, viewer)

    titles = Refs.titles([priv_preview_id, priv_titled_id, c.author], @dataset, viewer_scope)
    assert titles[priv_preview_id] == priv_preview_id
    assert titles[priv_titled_id] == priv_titled_id
    assert titles[c.author] == "Ada"

    warm =
      PaneComponent.read_pane(
        %{kind: :doc, id: src_id, type: src_type},
        nil,
        @dataset,
        viewer_scope,
        :warm
      )

    refute inspect(warm) =~ secret_codename
    refute inspect(warm) =~ secret_titled
  end

  # While the post-demotion replacement read is still pending, the pane clears
  # its previous writer result and must not fall back to the writer's cached
  # title from `hint` for its heading or `aria-label` (#35937 round 4, P2).
  test "pending post-demotion render never falls back to a cached writer hint title", c do
    n = System.unique_integer([:positive])
    codename = "Pendingprivcodename#{n}"
    type = "dhr_p_#{n}"
    id = "dhr-p-#{n}"
    test_pid = self()

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Pending Agent #{n}",
          "visibility" => "public",
          "list_preview" => %{"title" => "codename"},
          "fields" => [
            %{"name" => "codename", "title" => "Codename", "type" => "string", "private" => true},
            %{"name" => "bio", "title" => "Bio", "type" => "string"},
            %{"name" => "author", "title" => "Author", "type" => "reference", "to" => [c.target]}
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, doc} =
      Content.create_document(
        type,
        %{
          "doc_id" => id,
          "codename" => codename,
          "bio" => "Pending agent bio",
          "author" => %{"_ref" => c.author, "_type" => "reference"}
        },
        @dataset,
        c.scope
      )

    assert doc.title == codename

    path = "#{c.base}/#{type};#{id};#{c.author},type=#{c.target},parentRefPath=author"
    {:ok, view, _} = live(c.conn, path)
    # CONTROL: writer sees the private title and caches it in `doc_titles`.
    assert fields(view) =~ "Pending agent bio"
    assert view |> element(@pane) |> render() =~ codename
    assert :sys.get_state(view.pid).socket.assigns.doc_titles[id] == codename

    on_exit(fn -> Application.delete_env(:barkpark, PaneComponent) end)

    Application.put_env(:barkpark, PaneComponent,
      reader: fn
        %{kind: :doc, id: ^id} = pane, node, dataset, scope, title ->
          send(test_pid, {:viewer_read, self()})

          receive do
            :release -> PaneComponent.read(pane, node, dataset, scope, title)
          end

        pane, node, dataset, scope, title ->
          PaneComponent.read(pane, node, dataset, scope, title)
      end
    )

    demote!(c)
    render_patch(view, path)
    assert_receive {:viewer_read, viewer_pid}, 5_000

    # Immediately after patch, while the redacted replacement read is still held:
    pending_pane = view |> element(@pane) |> render()
    refute pending_pane =~ codename

    send(viewer_pid, :release)
    render_async(view, 5_000)

    assert eventually(fn -> fields(view) =~ "Pending agent bio" end, 100)
    refute view |> element(@pane) |> render() =~ codename
  end

  # When a queued `:desk_refresh` fires for a stale document pane during a DB
  # outage, `LiveRefresh.refresh/1` asks `ViewerClamp.viewer/1` in the page's
  # process. It must catch `DBConnection.ConnectionError` / `Postgrex.Error`
  # so the desk stays mounted (like Retry), while letting unrelated exceptions
  # propagate (#35937 round 4, P2).
  test "queued :desk_refresh during a DB outage keeps the desk mounted and lets unrelated exceptions propagate",
       c do
    {:ok, view, _} = live(c.conn, c.path)
    assert fields(view) =~ @secret

    {:ok, dead} = dead_pool()
    on_exit(fn -> Repo.stop_export_pool(dead) end)

    # PRECONDITION: on the dead pool, the membership read raises DBConnection.ConnectionError.
    assert_raise DBConnection.ConnectionError, fn ->
      on_repo(dead, fn -> TenancyAuth.membership(c.seat.principal_id, c.ws.id, :user) end)
    end

    # Point the LiveView's process at the dead pool, mark the doc pane stale,
    # and fire `:desk_refresh`.
    page_repo(view, dead)

    send(view.pid, {
      :document_changed,
      %{type: c.type, doc_id: c.id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    ExUnit.CaptureLog.capture_log(fn ->
      send(view.pid, :desk_refresh)
      render(view)
    end)

    assert Process.alive?(view.pid)
    assert has_element?(view, @pane)
    assert :sys.get_state(view.pid).socket.assigns.refresh_timer == nil

    # After the store recovers, a seat cut + subsequent refresh still works.
    page_repo(view, Repo)
    demote!(c)

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => Content.draft_id(c.id),
          "title" => "Story",
          "content" => %{
            "bio" => "Story bio after outage",
            "email" => @secret,
            "author" => %{"_ref" => c.author, "_type" => "reference"}
          }
        },
        @dataset,
        c.scope
      )

    assert eventually(
             fn -> has_element?(view, "#{@pane} dl.dk-fields", "Story bio after outage") end,
             100
           )

    refute fields(view) =~ @secret

    # Unrelated exceptions must still propagate (not swallowed by DB outage guard).
    broken_socket = %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        stale: MapSet.new([{c.type, c.id}]),
        desk_panes: [%{id: "desk-pane-2", index: 2, pane: %{kind: :doc, type: c.type, id: c.id}}],
        active: 3,
        desk_viewer: nil,
        current_workspace: :not_a_workspace
      }
    }

    assert_raise BadMapError, fn ->
      LiveRefresh.refresh(broken_socket)
    end
  end

  # A chain whose only document pane is the final (edited) document must still
  # run the viewer check in `DeskLive.follow/3`, so after demotion + direct
  # patch the pending first frame never falls back to the writer's cached title
  # for its heading, `aria-label`, or `page_title` (#35937 round 5, P2).
  test "pending final-document editor frame after demotion never shows cached private title", c do
    n = System.unique_integer([:positive])
    codename = "Finalpendingsecret#{n}"
    type = "dhr_fp_#{n}"
    id = "dhr-fp-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Final Pending #{n}",
          "visibility" => "public",
          "list_preview" => %{"title" => "codename"},
          "fields" => [
            %{"name" => "codename", "title" => "Codename", "type" => "string", "private" => true},
            %{"name" => "bio", "title" => "Bio", "type" => "string"}
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, doc} =
      Content.create_document(
        type,
        %{"doc_id" => id, "codename" => codename, "bio" => "Final pending bio"},
        @dataset,
        c.scope
      )

    assert doc.title == codename

    # Mount on the list pane as admin so `doc_titles` caches the writer's title.
    {:ok, view, _} = live(c.conn, "#{c.base}/#{type}")

    assert eventually(
             fn -> :sys.get_state(view.pid).socket.assigns.doc_titles[id] == codename end,
             100
           )

    demote!(c)

    # Direct patch to a chain with ONLY the final document: the response from
    # `render_patch/2` is the pending first frame before `:desk_edit` runs.
    pending_html = render_patch(view, "#{c.base}/#{type};#{id}")

    pending_pane =
      pending_html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(~s([data-pane-index="2"]))
      |> LazyHTML.to_html()

    # PRECONDITION: we captured the pending PaneComponent frame, not the editor.
    assert pending_pane =~ ~s(data-pane-index="2")
    assert pending_pane =~ ~s(aria-busy="true")
    refute pending_pane =~ "data-pane-editing"

    # The pending frame's heading, aria-label, close label, and DocFrame must
    # not leak the cached writer title.
    refute pending_pane =~ codename
    assert pending_pane =~ id

    # Once `:desk_edit` lands, the loaded editor also keeps the private title hidden.
    assert eventually(fn -> has_element?(view, "[data-pane-editing]") end, 100)
    refute view |> element("[data-pane-editing]") |> render() =~ codename
  end

  # `EditorHost.strip/1` and `ItemRefs.follow/1` must cache-key by the current
  # viewer, so unchanged ref IDs never retain writer titles after demotion —
  # whether patching an earlier pane while keeping the same editor open or
  # opening a second document with the same nested ref IDs (#35937 round 5, P2).
  test "editor reference caches re-redact after demotion on earlier-pane patch and second doc with same ref IDs",
       c do
    n = System.unique_integer([:positive])
    secret_codename = "Editorrefsecret#{n}"
    agent_type = "dhr_era_#{n}"
    agent_id = "dhr-era-#{n}"
    doc_type = "dhr_erd_#{n}"
    doc_one = "dhr-erd-1-#{n}"
    doc_two = "dhr-erd-2-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => agent_type,
          "title" => "Ref Agent #{n}",
          "visibility" => "public",
          "list_preview" => %{"title" => "codename"},
          "fields" => [
            %{"name" => "codename", "title" => "Codename", "type" => "string", "private" => true},
            %{"name" => "bio", "title" => "Bio", "type" => "string"}
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => doc_type,
          "title" => "Ref Doc #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "agent", "title" => "Agent", "type" => "reference", "to" => [agent_type]},
            %{
              "name" => "agents",
              "title" => "Agents",
              "type" => "arrayOf",
              "of" => %{"type" => "reference", "to" => [%{"type" => agent_type}]}
            },
            %{
              "name" => "links",
              "title" => "Links",
              "type" => "arrayOf",
              "of" => [
                %{
                  "type" => "object",
                  "name" => "link",
                  "fields" => [
                    %{"name" => "label", "title" => "Label", "type" => "string"},
                    %{
                      "name" => "target",
                      "title" => "Target",
                      "type" => "reference",
                      "to" => [agent_type]
                    }
                  ],
                  "preview" => %{"title" => "label", "subtitle" => "target"}
                }
              ]
            }
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, agent} =
      Content.create_document(
        agent_type,
        %{"doc_id" => agent_id, "codename" => secret_codename, "bio" => "Agent bio"},
        @dataset,
        c.scope
      )

    assert agent.title == secret_codename

    for {doc_id, title} <- [{doc_one, "Doc One"}, {doc_two, "Doc Two"}] do
      {:ok, _} =
        Content.create_document(
          doc_type,
          %{
            "doc_id" => doc_id,
            "title" => title,
            "agent" => %{"_ref" => agent_id, "_type" => "reference"},
            "agents" => [%{"_ref" => agent_id, "_type" => "reference"}],
            "links" => [
              %{
                "_key" => "k1",
                "_type" => "link",
                "label" => "See agent",
                "target" => %{"_ref" => agent_id, "_type" => "reference"}
              }
            ]
          },
          @dataset,
          c.scope
        )
    end

    # Repro A: keep the same editor open while patching an earlier pane after demotion.
    {:ok, view_a, _} = live(c.conn, "#{c.base}/#{c.type};#{c.id};#{doc_one},type=#{doc_type}")
    assert eventually(fn -> has_element?(view_a, "[data-pane-editing]") end, 100)

    # CONTROL: writer sees the private target title in strip refs and item refs.
    assert_push_event(view_a, "desk:ref-targets", %{refs: writer_refs}, 5_000)
    assert Enum.any?(writer_refs, &(&1.title == secret_codename))

    writer_assigns = :sys.get_state(view_a.pid).socket.assigns
    assert Enum.any?(writer_assigns.active_refs, &(&1.title == secret_codename))
    assert writer_assigns.desk_item_refs[agent_id] == secret_codename
    assert view_a |> element("[data-pane-editing]") |> render() =~ secret_codename

    demote!(c)

    # Drop the earlier pane while keeping `doc_one` as the active editor.
    render_patch(view_a, "#{c.base}/#{doc_type};#{doc_one}")
    render(view_a)

    assert_push_event(view_a, "desk:ref-targets", %{refs: viewer_refs}, 5_000)
    assert viewer_refs != []
    assert Enum.all?(viewer_refs, &(&1.title == agent_id))
    refute inspect(viewer_refs) =~ secret_codename

    viewer_assigns = :sys.get_state(view_a.pid).socket.assigns
    assert viewer_assigns.editing == {@dataset, doc_type, doc_one}
    assert Enum.all?(viewer_assigns.active_refs, &(&1.title == agent_id))
    assert viewer_assigns.desk_item_refs[agent_id] == agent_id
    refute view_a |> element("[data-pane-editing]") |> render() =~ secret_codename

    # Repro B: open a second document with the same nested ref IDs after demotion.
    {:ok, _} =
      Membership
      |> Repo.get!(c.seat.id)
      |> Ecto.Changeset.change(role: "admin")
      |> Repo.update()

    {:ok, view_b, _} = live(c.conn, "#{c.base}/#{doc_type};#{doc_one}")
    assert eventually(fn -> has_element?(view_b, "[data-pane-editing]") end, 100)
    assert :sys.get_state(view_b.pid).socket.assigns.desk_item_refs[agent_id] == secret_codename

    demote!(c)
    render_patch(view_b, "#{c.base}/#{doc_type};#{doc_two}")

    assert eventually(
             fn ->
               :sys.get_state(view_b.pid).socket.assigns.editing == {@dataset, doc_type, doc_two}
             end,
             100
           )

    assert :sys.get_state(view_b.pid).socket.assigns.desk_item_refs[agent_id] == agent_id
    refute view_b |> element("[data-pane-editing]") |> render() =~ secret_codename

    # Empty ref IDs must run zero DB queries (even against a dead pool).
    {:ok, dead} = dead_pool()
    on_exit(fn -> Repo.stop_export_pool(dead) end)

    empty_socket = %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        dataset: @dataset,
        scope: c.scope,
        editor_schema: %{fields: [%{"name" => "title", "type" => "string"}]},
        editor_form: %{"title" => "No refs"},
        current_workspace: c.ws,
        current_user: :should_not_be_queried
      }
    }

    on_repo(dead, fn ->
      followed = ItemRefs.follow(empty_socket)
      assert followed.assigns.desk_item_refs == %{}

      stripped =
        empty_socket
        |> Phoenix.Component.assign(
          desk_nav: [doc_type, "empty"],
          editor_doc: %{doc_id: "empty", content: %{}},
          desk_ref_ids: nil,
          active_refs: []
        )
        |> EditorHost.refs_changed()

      assert stripped.assigns.active_refs == []
      assert stripped.assigns.desk_item_refs == %{}
    end)
  end

  # When a queued `:desk_refresh` fires during a DB outage while the desk is in
  # Published perspective (or showing a deleted document's restore), `PublishedView`
  # and `RevisionView` `on_info/2` hooks run before `LiveRefresh`'s guards. They
  # must catch `DBConnection.ConnectionError` / `Postgrex.Error` so the desk
  # stays mounted, while letting unrelated exceptions propagate (#35937 round 5, P2).
  test "queued :desk_refresh during DB outage survives in Published view and deleted-doc RevisionView while propagating unrelated exceptions",
       c do
    {:ok, _} = Content.publish_document(c.id, c.type, @dataset, c.scope)

    {:ok, view, _} = live(c.conn, "#{c.base}/#{c.type};#{c.id}?perspective=published")

    assert eventually(
             fn ->
               has_element?(view, "[data-pane-editing] fieldset[data-desk-published-form]")
             end,
             100
           )

    assert :sys.get_state(view.pid).socket.assigns.desk_published_view.published? == true

    assert view |> element("[data-pane-editing] fieldset[data-desk-published-form]") |> render() =~
             @secret

    {:ok, dead} = dead_pool()
    on_exit(fn -> Repo.stop_export_pool(dead) end)

    # PRECONDITION: on the dead pool, a store read raises DBConnection.ConnectionError.
    assert_raise DBConnection.ConnectionError, fn ->
      on_repo(dead, fn -> TenancyAuth.membership(c.seat.principal_id, c.ws.id, :user) end)
    end

    # Point the LiveView's process at the dead pool and deliver `:desk_refresh`.
    page_repo(view, dead)

    ExUnit.CaptureLog.capture_log(fn ->
      send(view.pid, :desk_refresh)
      render(view)
    end)

    assert Process.alive?(view.pid)
    assert has_element?(view, "[data-pane-editing] fieldset[data-desk-published-form]")
    assert :sys.get_state(view.pid).socket.assigns.desk_published_view.published? == true

    # Sibling hook: `RevisionView.on_info(:desk_refresh, socket)` when the open
    # document is marked deleted (`desk_gone`) must also survive a DB outage.
    :sys.replace_state(view.pid, fn state ->
      socket = state.socket
      gone = Map.put(socket.assigns.desk_gone, {c.type, c.id}, "Story")
      %{state | socket: Phoenix.Component.assign(socket, :desk_gone, gone)}
    end)

    ExUnit.CaptureLog.capture_log(fn ->
      send(view.pid, :desk_refresh)
      render(view)
    end)

    assert Process.alive?(view.pid)

    # Recover the store, clear desk_gone, demote, and verify PublishedView refreshes cleanly.
    page_repo(view, Repo)

    :sys.replace_state(view.pid, fn state ->
      %{state | socket: Phoenix.Component.assign(state.socket, :desk_gone, %{})}
    end)

    demote!(c)
    send(view.pid, :desk_refresh)
    render_async(view, 5_000)

    pub_html =
      view |> element("[data-pane-editing] fieldset[data-desk-published-form]") |> render()

    assert pub_html =~ "Story bio"
    refute pub_html =~ @secret

    # Unrelated exceptions must propagate from both hooks.
    broken_pub_socket = %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        desk_published_view: %{published?: true},
        editing: {@dataset, c.type, c.id},
        editor_doc: %{doc_id: c.id, rev: nil, updated_at: nil},
        editor_view: :form,
        desk_uri: "http://example.com?perspective=published",
        current_workspace: :not_a_workspace
      }
    }

    assert_raise BadMapError, fn ->
      PublishedView.on_info(:desk_refresh, broken_pub_socket)
    end

    broken_rev_socket = %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        editing: {@dataset, c.type, c.id},
        desk_gone: :not_a_map
      }
    }

    assert_raise BadMapError, fn ->
      RevisionView.on_info(:desk_refresh, broken_rev_socket)
    end
  end

  # `PublishedView.follow/1` must include the viewer in its cache key so
  # removing an earlier pane after demotion while keeping the editor open
  # invalidates and re-redacts the cached published form (#35937 round 6, P2).
  test "PublishedView cache invalidates and re-redacts on earlier-pane patch after demotion", c do
    {:ok, _} = Content.publish_document(c.id, c.type, @dataset, c.scope)

    {:ok, view, _} =
      live(
        c.conn,
        "#{c.base}/#{c.target};#{c.author};#{c.id},type=#{c.type}?perspective=published"
      )

    assert eventually(
             fn ->
               has_element?(view, "[data-pane-editing] fieldset[data-desk-published-form]")
             end,
             100
           )

    # CONTROL: writer sees the private field in the published form.
    writer_html =
      view |> element("[data-pane-editing] fieldset[data-desk-published-form]") |> render()

    assert writer_html =~ "Story bio"
    assert writer_html =~ @secret

    demote!(c)

    # Remove the earlier author pane while keeping the same document in the editor.
    render_patch(view, "#{c.base}/#{c.type};#{c.id}?perspective=published")
    render(view)

    viewer_assigns = :sys.get_state(view.pid).socket.assigns
    assert viewer_assigns.editing == {@dataset, c.type, c.id}
    assert %CallerContext{is_admin: false} = viewer_assigns.desk_viewer

    viewer_html =
      view |> element("[data-pane-editing] fieldset[data-desk-published-form]") |> render()

    assert viewer_html =~ "Story bio"
    refute viewer_html =~ @secret

    # Sibling: `PublishedView.title/1` never falls back to a stale private `page_title`
    # when the published version's title was redacted to nil.
    assert PublishedView.title(%{
             desk_published_view: %{published?: true, doc: %{title: nil, content: %{}}},
             editor_schema: %{
               fields: [%{"name" => "title", "type" => "string", "private" => true}]
             },
             page_title: "LeakedPrivateDraftTitle"
           }) != "LeakedPrivateDraftTitle"
  end

  # `RevisionView.load/1` must include the viewer in its cache key (and refresh
  # on `:desk_refresh`) so keeping the same revision open across demotion
  # invalidates and re-redacts the cached revision form (#35937 round 6, P2).
  test "RevisionView cache invalidates and re-redacts on earlier-pane patch and refresh after demotion",
       c do
    {:ok, _} = Content.publish_document(c.id, c.type, @dataset, c.scope)

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => Content.draft_id(c.id),
          "title" => "Story draft",
          "content" => %{"bio" => "Draft bio", "email" => "Draftsecret"}
        },
        @dataset,
        c.scope
      )

    rev =
      c.id
      |> Content.list_revisions(c.type, @dataset, [limit: 10] ++ c.scope)
      |> Enum.find(&(&1.action == "publish"))

    history_rev =
      ",changesInspectorTab=history,inspect=sanity%2Fstructure%2Fhistory,rev=#{rev.id}"

    {:ok, view, _} =
      live(
        c.conn,
        "#{c.base}/#{c.target};#{c.author};#{c.id},type=#{c.type}#{history_rev}"
      )

    assert eventually(
             fn ->
               has_element?(view, "[data-pane-editing] fieldset[data-desk-revision-form]")
             end,
             100
           )

    # CONTROL: writer sees the private field in the cached revision form.
    writer_html =
      view |> element("[data-pane-editing] fieldset[data-desk-revision-form]") |> render()

    assert writer_html =~ "Story bio"
    assert writer_html =~ @secret

    demote!(c)

    # Remove the earlier pane while keeping the same revision open.
    render_patch(view, "#{c.base}/#{c.type};#{c.id}#{history_rev}")
    render(view)

    viewer_assigns = :sys.get_state(view.pid).socket.assigns
    assert viewer_assigns.editing == {@dataset, c.type, c.id}
    assert %CallerContext{is_admin: false} = viewer_assigns.desk_viewer

    viewer_html =
      view |> element("[data-pane-editing] fieldset[data-desk-revision-form]") |> render()

    assert viewer_html =~ "Story bio"
    refute viewer_html =~ @secret

    # Refresh path: an open revision also re-redacts on `:desk_refresh` after demotion.
    {:ok, _} =
      Membership
      |> Repo.get!(c.seat.id)
      |> Ecto.Changeset.change(role: "admin")
      |> Repo.update()

    {:ok, view_refresh, _} = live(c.conn, "#{c.base}/#{c.type};#{c.id}#{history_rev}")

    assert eventually(
             fn ->
               has_element?(view_refresh, "[data-pane-editing] fieldset[data-desk-revision-form]")
             end,
             100
           )

    assert view_refresh
           |> element("[data-pane-editing] fieldset[data-desk-revision-form]")
           |> render() =~ @secret

    demote!(c)
    send(view_refresh.pid, :desk_refresh)
    render(view_refresh)

    refreshed_html =
      view_refresh
      |> element("[data-pane-editing] fieldset[data-desk-revision-form]")
      |> render()

    assert refreshed_html =~ "Story bio"
    refute refreshed_html =~ @secret
  end

  # When `LiveRefresh` detects a seat demotion while refreshing an earlier
  # document pane, it must recompute `page_title` from the redacted viewer so
  # an active editor's private title is not retained (#35937 round 6, P2).
  test "LiveRefresh recomputes private page_title on demotion and InspectDialog clamps for desk_viewer",
       c do
    n = System.unique_integer([:positive])
    secret_title = "Refreshtitlesecret#{n}"
    secret_note = "Inspectnotesecret#{n}"
    priv_type = "dhr_rpt_#{n}"
    priv_id = "dhr-rpt-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => priv_type,
          "title" => "Secret Dossier #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string", "private" => true},
            %{"name" => "bio", "title" => "Bio", "type" => "string"},
            %{"name" => "note", "title" => "Note", "type" => "string", "private" => true}
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.create_document(
        priv_type,
        %{
          "doc_id" => priv_id,
          "title" => secret_title,
          "bio" => "Public dossier bio",
          "note" => secret_note
        },
        @dataset,
        c.scope
      )

    path = "#{c.base}/#{c.type};#{c.id};#{priv_id},type=#{priv_type}"
    {:ok, view, _} = live(c.conn, path)
    assert eventually(fn -> has_element?(view, "[data-pane-editing]") end, 100)

    # CONTROL: writer sees the active editor's private title in `page_title`.
    assert :sys.get_state(view.pid).socket.assigns.page_title == secret_title

    assert view |> element("[data-pane-editing] > .pane-header .pane-header-title") |> render() =~
             secret_title

    demote!(c)

    # Change the earlier document pane to trigger `:desk_refresh`.
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => Content.draft_id(c.id),
          "title" => "Story",
          "content" => %{
            "bio" => "Story bio refreshed",
            "email" => @secret,
            "author" => %{"_ref" => c.author, "_type" => "reference"}
          }
        },
        @dataset,
        c.scope
      )

    assert eventually(
             fn -> has_element?(view, "#{@pane} dl.dk-fields", "Story bio refreshed") end,
             100
           )

    refreshed_assigns = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = refreshed_assigns.desk_viewer
    refute refreshed_assigns.page_title =~ secret_title

    refute view |> element("[data-pane-editing] > .pane-header .pane-header-title") |> render() =~
             secret_title

    refute view |> element("[data-pane-editing] .dk-title-bar") |> render() =~ secret_title

    # Sibling: opening InspectDialog after demotion on the kept editor redacts private fields.
    render_patch(view, "#{path},inspect=on")
    render(view)

    inspect_html = view |> element("[data-desk-inspect]") |> render()
    assert inspect_html =~ "Public dossier bio"
    refute inspect_html =~ secret_title
    refute inspect_html =~ secret_note
  end

  # When a referenced target of a nested object-array reference changes after
  # demotion, `LiveRefresh` and `EditorHost.refs_changed/1` must refresh
  # `ItemRefs.follow/1` alongside `strip/1` so array item previews drop the
  # private target title (#35937 round 6, P2).
  test "refresh of a nested reference target after demotion re-redacts ItemRefs preview titles",
       c do
    n = System.unique_integer([:positive])
    secret_codename = "Nestedrefsecret#{n}"
    agent_type = "dhr_nra_#{n}"
    agent_id = "dhr-nra-#{n}"
    doc_type = "dhr_nrd_#{n}"
    doc_id = "dhr-nrd-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => agent_type,
          "title" => "Nested Agent #{n}",
          "visibility" => "public",
          "list_preview" => %{"title" => "codename"},
          "fields" => [
            %{"name" => "codename", "title" => "Codename", "type" => "string", "private" => true},
            %{"name" => "bio", "title" => "Bio", "type" => "string"}
          ]
        },
        @dataset,
        c.scope
      )

    # Only a nested object-array reference (no top-level reference field):
    # tests both `LiveRefresh.editor_refers?/2` and `EditorHost.refs_changed/1`.
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => doc_type,
          "title" => "Nested Doc #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "links",
              "title" => "Links",
              "type" => "arrayOf",
              "of" => [
                %{
                  "type" => "object",
                  "name" => "link",
                  "fields" => [
                    %{"name" => "label", "title" => "Label", "type" => "string"},
                    %{
                      "name" => "target",
                      "title" => "Target",
                      "type" => "reference",
                      "to" => [agent_type]
                    }
                  ],
                  "preview" => %{"title" => "label", "subtitle" => "target"}
                }
              ]
            }
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, agent} =
      Content.create_document(
        agent_type,
        %{"doc_id" => agent_id, "codename" => secret_codename, "bio" => "Initial agent bio"},
        @dataset,
        c.scope
      )

    assert agent.title == secret_codename

    {:ok, _} =
      Content.create_document(
        doc_type,
        %{
          "doc_id" => doc_id,
          "title" => "Nested Host",
          "links" => [
            %{
              "_key" => "k1",
              "_type" => "link",
              "label" => "See agent",
              "target" => %{"_ref" => agent_id, "_type" => "reference"}
            }
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{doc_type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing]") end, 100)

    # CONTROL: writer sees the private target title in the array item preview.
    assert :sys.get_state(view.pid).socket.assigns.desk_item_refs[agent_id] == secret_codename
    assert view |> element("[data-pane-editing]") |> render() =~ secret_codename

    demote!(c)

    # Update the nested target document to trigger `:desk_refresh`.
    {:ok, _} =
      Content.upsert_document(
        agent_type,
        %{
          "doc_id" => Content.draft_id(agent_id),
          "codename" => secret_codename,
          "bio" => "Updated agent bio"
        },
        @dataset,
        c.scope
      )

    assert eventually(
             fn ->
               assigns = :sys.get_state(view.pid).socket.assigns

               match?(%CallerContext{is_admin: false}, assigns.desk_viewer) and
                 assigns.desk_item_refs[agent_id] == agent_id
             end,
             100
           )

    refute view |> element("[data-pane-editing]") |> render() =~ secret_codename
    assert view |> element("[data-pane-editing]") |> render() =~ agent_id
  end

  # When only the active document is stale on `:desk_refresh` (no stale earlier
  # document pane and no matching reference fields), `LiveRefresh.refresh/1`
  # must still recheck `ViewerClamp.viewer/1` so `desk_viewer`, `page_title`,
  # `desk_gone`, `InspectDialog`, and `DocClip` drop writer-era state, while
  # unrelated no-op refreshes still run zero store queries (#35937 round 7, P2).
  test "active-only refresh updates desk_viewer, page_title, desk_gone, InspectDialog, and DocClip while no-op refreshes stay zero-query",
       c do
    n = System.unique_integer([:positive])
    secret_title = "Activerefreshtitle#{n}"
    secret_note = "Activerefreshnote#{n}"
    cached_gone = "Cached fixture label #{n}"
    priv_type = "dhr_aor_#{n}"
    priv_id = "dhr-aor-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => priv_type,
          "title" => "Active Only #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string", "private" => true},
            %{"name" => "bio", "title" => "Bio", "type" => "string"},
            %{"name" => "note", "title" => "Note", "type" => "string", "private" => true}
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.create_document(
        priv_type,
        %{
          "doc_id" => priv_id,
          "title" => secret_title,
          "bio" => "Public active bio",
          "note" => secret_note
        },
        @dataset,
        c.scope
      )

    path = "#{c.base}/#{priv_type};#{priv_id}"
    {:ok, view, _} = live(c.conn, path)
    assert eventually(fn -> has_element?(view, "[data-pane-editing]") end, 100)

    # CONTROL: writer holds nil desk_viewer and private title; seed a cached
    # writer-era `desk_gone` label for another doc.
    :sys.replace_state(view.pid, fn state ->
      socket =
        Phoenix.Component.assign(state.socket, :desk_gone, %{{c.type, c.id} => cached_gone})

      %{state | socket: socket}
    end)

    writer_assigns = :sys.get_state(view.pid).socket.assigns
    assert writer_assigns.desk_viewer == nil
    assert writer_assigns.page_title == secret_title
    assert writer_assigns.desk_gone == %{{c.type, c.id} => cached_gone}

    demote!(c)

    # Mark ONLY the active document stale (no earlier doc pane, no matching refs)
    # and run `:desk_refresh`.
    send(view.pid, {
      :document_changed,
      %{type: priv_type, doc_id: priv_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    render(view)

    refreshed_socket = :sys.get_state(view.pid).socket
    refreshed_assigns = refreshed_socket.assigns

    assert %CallerContext{is_admin: false} = refreshed_assigns.desk_viewer
    refute refreshed_assigns.page_title =~ secret_title
    assert refreshed_assigns.desk_gone == %{{c.type, c.id} => c.id}

    refute view |> element("[data-pane-editing] > .pane-header .pane-header-title") |> render() =~
             secret_title

    # Open InspectDialog without patching so `DeskLive.follow/3` does not run:
    # it relies solely on the `desk_viewer` and `page_title` updated by refresh.
    :sys.replace_state(view.pid, fn state ->
      %{state | socket: Phoenix.Component.assign(state.socket, :desk_inspect, true)}
    end)

    # Trigger a LiveView render cycle without patching (via a harmless no-op message).
    send(view.pid, :desk_refresh)
    inspect_html = view |> element("[data-desk-inspect]") |> render()
    assert inspect_html =~ "Public active bio"
    refute inspect_html =~ secret_title
    refute inspect_html =~ secret_note

    {:noreply, copied_socket} =
      BarkparkWeb.Studio.Desk.DocClip.handle_event("desk-doc-copy", %{}, refreshed_socket)

    copied = inspect(copied_socket.private.live_temp.push_events)
    assert copied =~ "Public active bio"
    refute copied =~ secret_title
    refute copied =~ secret_note

    # Unrelated no-op refresh must run zero DB queries (even against a dead pool).
    {:ok, dead} = dead_pool()
    on_exit(fn -> Repo.stop_export_pool(dead) end)

    unrelated_socket = %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        stale: MapSet.new([{priv_type, "other-doc-#{n}"}]),
        desk_panes: [
          %{id: "desk-pane-2", index: 2, pane: %{kind: :doc, type: priv_type, id: priv_id}}
        ],
        active: 2,
        desk_viewer: nil,
        current_workspace: c.ws,
        current_user: :should_not_be_queried
      }
    }

    on_repo(dead, fn ->
      after_noop = LiveRefresh.refresh(unrelated_socket)
      assert after_noop.assigns.desk_viewer == nil
      assert after_noop.assigns.stale == MapSet.new()
    end)
  end

  # When `DeskLive.follow/3` transitions to a restricted `desk_viewer` on patch,
  # it must sanitize cached writer labels in `desk_gone` (replacing them with
  # document IDs, matching `LiveRefresh.assign_viewer/2`) and drop cached bulk
  # confirmation titles so neither renders private labels or survives future
  # refreshes (#35937 round 7, P2).
  test "viewer-changing patch sanitizes cached desk_gone labels and clears cached bulk confirm",
       c do
    n = System.unique_integer([:positive])
    secret_label = "Cached fixture label #{n}"
    priv_type = "dhr_vpg_#{n}"
    priv_id = "dhr-vpg-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => priv_type,
          "title" => "Gone Patch #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string", "private" => true},
            %{"name" => "bio", "title" => "Bio", "type" => "string"}
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.create_document(
        priv_type,
        %{"doc_id" => priv_id, "title" => secret_label, "bio" => "Gone patch bio"},
        @dataset,
        c.scope
      )

    path = "#{c.base}/#{priv_type};#{priv_id}"
    {:ok, view, _} = live(c.conn, path)
    assert eventually(fn -> has_element?(view, "[data-pane-editing]") end, 100)

    # Delete while still an admin so `desk_gone` caches the writer's private label.
    {:ok, _} = Content.delete_document(priv_id, priv_type, @dataset, c.scope)

    assert eventually(
             fn ->
               :sys.get_state(view.pid).socket.assigns.desk_gone[{priv_type, priv_id}] ==
                 secret_label
             end,
             100
           )

    # CONTROL: before demotion, the deletion notice shows the cached label.
    assert view |> element("[data-desk-gone]") |> render() =~ secret_label
    assert :sys.get_state(view.pid).socket.assigns.desk_viewer == nil

    # Also seed a cached writer-era `desk_bulk_confirm` on the list pane.
    list_pane_id =
      :sys.get_state(view.pid).socket.assigns.desk_panes
      |> Enum.find(&(&1.pane.kind == :list))
      |> Map.fetch!(:id)

    :sys.replace_state(view.pid, fn state ->
      confirm = %{
        pane: list_pane_id,
        docs: [%{id: priv_id, title: secret_label, rows: []}],
        checking: false,
        busy: false
      }

      %{state | socket: Phoenix.Component.assign(state.socket, :desk_bulk_confirm, confirm)}
    end)

    demote!(c)

    # Patch the desk: `desk_viewer` transitions from nil to a restricted viewer.
    render_patch(view, path)
    render(view)

    patched_assigns = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = patched_assigns.desk_viewer
    assert patched_assigns.desk_gone[{priv_type, priv_id}] == priv_id
    assert patched_assigns.desk_bulk_confirm == nil

    gone_html = view |> element("[data-desk-gone]") |> render()
    assert gone_html =~ priv_id
    refute gone_html =~ secret_label

    # A subsequent refresh must keep the sanitized document ID as well.
    send(view.pid, :desk_refresh)
    render(view)
    assert :sys.get_state(view.pid).socket.assigns.desk_gone[{priv_type, priv_id}] == priv_id
    refute view |> element("[data-desk-gone]") |> render() =~ secret_label
  end

  # P2 #1: When an earlier document pane of an UNRELATED type refreshes after a
  # role change, `LiveRefresh.refresh/1` observes `viewer_changed?` and MUST run
  # `EditorHost.refs_changed/1` so both `active_refs` (and pushed
  # `desk:ref-targets`) AND nested `desk_item_refs` drop restricted target
  # titles, while keeping the target-type filter when the viewer did not change.
  test "earlier-pane unrelated-type refresh after role change updates both active_refs, desk:ref-targets, and desk_item_refs",
       c do
    n = System.unique_integer([:positive])
    secret_author = "Fixture author #{n}"
    ref_author_type = "dhr_epa_#{n}"
    ref_author_id = "dhr-epa-#{n}"
    host_type = "dhr_eph_#{n}"
    host_id = "dhr-eph-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => ref_author_type,
          "title" => "Ref Author #{n}",
          "visibility" => "public",
          "list_preview" => %{"title" => "codename"},
          "fields" => [
            %{"name" => "codename", "title" => "Codename", "type" => "string", "private" => true},
            %{"name" => "bio", "title" => "Bio", "type" => "string"}
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => host_type,
          "title" => "Ref Host #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "author",
              "title" => "Author",
              "type" => "reference",
              "to" => [ref_author_type]
            },
            %{
              "name" => "links",
              "title" => "Links",
              "type" => "arrayOf",
              "of" => [
                %{
                  "type" => "object",
                  "name" => "link",
                  "fields" => [
                    %{"name" => "label", "title" => "Label", "type" => "string"},
                    %{
                      "name" => "target",
                      "title" => "Target",
                      "type" => "reference",
                      "to" => [ref_author_type]
                    }
                  ],
                  "preview" => %{"title" => "label", "subtitle" => "target"}
                }
              ]
            }
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.create_document(
        ref_author_type,
        %{"doc_id" => ref_author_id, "codename" => secret_author, "bio" => "Author bio"},
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.create_document(
        host_type,
        %{
          "doc_id" => host_id,
          "title" => "Host Story",
          "author" => %{"_ref" => ref_author_id, "_type" => "reference"},
          "links" => [
            %{
              "_key" => "k1",
              "_type" => "link",
              "label" => "See author",
              "target" => %{"_ref" => ref_author_id, "_type" => "reference"}
            }
          ]
        },
        @dataset,
        c.scope
      )

    # Pane 2 is the unrelated earlier document (`c.type`); pane 3 is the active
    # editor (`host_type`) whose references point only at `ref_author_type`.
    path = "#{c.base}/#{c.type};#{c.id};#{host_id},type=#{host_type}"
    {:ok, view, _} = live(c.conn, path)
    assert eventually(fn -> has_element?(view, "[data-pane-editing]") end, 100)

    # CONTROL: before demotion, both reference displays and the pushed
    # `desk:ref-targets` event carry the restricted title.
    assert_push_event(view, "desk:ref-targets", %{refs: writer_refs})
    assert Enum.any?(writer_refs, &(&1.id == ref_author_id and &1.title == secret_author))
    writer_assigns = :sys.get_state(view.pid).socket.assigns
    assert Enum.any?(writer_assigns.active_refs, &(&1.title == secret_author))
    assert writer_assigns.desk_item_refs[ref_author_id] == secret_author
    assert view |> element("[data-pane-editing]") |> render() =~ secret_author

    demote!(c)

    # Update ONLY the earlier unrelated document (`c.type`), NOT `ref_author_type`.
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => Content.draft_id(c.id),
          "title" => "Story",
          "content" => %{
            "bio" => "Unrelated earlier pane update",
            "email" => @secret,
            "author" => %{"_ref" => c.author, "_type" => "reference"}
          }
        },
        @dataset,
        c.scope
      )

    assert eventually(
             fn ->
               has_element?(view, "#{@pane} dl.dk-fields", "Unrelated earlier pane update")
             end,
             100
           )

    # Both pushed `desk:ref-targets` and assigns (`active_refs`, `desk_item_refs`)
    # must drop the restricted target title and show the document ID instead.
    assert_push_event(view, "desk:ref-targets", %{refs: pushed_refs})
    assert Enum.any?(pushed_refs, &(&1.id == ref_author_id and &1.title == ref_author_id))
    refute Enum.any?(pushed_refs, &(&1.title == secret_author))

    refreshed_assigns = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = refreshed_assigns.desk_viewer
    assert Enum.any?(refreshed_assigns.active_refs, &(&1.title == ref_author_id))
    refute Enum.any?(refreshed_assigns.active_refs, &(&1.title == secret_author))
    assert refreshed_assigns.desk_item_refs[ref_author_id] == ref_author_id

    editor_html = view |> element("[data-pane-editing]") |> render()
    assert editor_html =~ ref_author_id
    refute editor_html =~ secret_author

    # Unrelated earlier-pane refresh when the viewer has NOT changed keeps the
    # target-type filter and does NOT re-push `desk:ref-targets`.
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => Content.draft_id(c.id),
          "title" => "Story",
          "content" => %{
            "bio" => "Second unrelated earlier pane update",
            "email" => @secret,
            "author" => %{"_ref" => c.author, "_type" => "reference"}
          }
        },
        @dataset,
        c.scope
      )

    assert eventually(
             fn ->
               has_element?(view, "#{@pane} dl.dk-fields", "Second unrelated earlier pane update")
             end,
             100
           )

    refute_push_event(view, "desk:ref-targets", %{})
  end

  # P2 #2: Active-only refresh after role change must remove restricted values
  # from `[data-desk-form-box]` and cached editor assigns while preserving
  # in-progress user edits on fields the viewer can still read.
  test "active-only refresh after role change removes restricted values from editor form while preserving readable edits",
       c do
    n = System.unique_integer([:positive])
    secret_title = "Formsecrettitle#{n}"
    secret_note = "Formsecretnote#{n}"
    secret_nested = "Formsecretnested#{n}"
    readable_edit = "Unsaved readable bio #{n}"
    nested_readable_edit = "Unsaved nested public #{n}"
    priv_type = "dhr_frm_#{n}"
    priv_id = "dhr-frm-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => priv_type,
          "title" => "Form Redact #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string", "private" => true},
            %{"name" => "bio", "title" => "Bio", "type" => "string"},
            %{"name" => "note", "title" => "Note", "type" => "string", "private" => true},
            %{
              "name" => "meta",
              "title" => "Meta",
              "type" => "composite",
              "fields" => [
                %{"name" => "public_tag", "title" => "Public Tag", "type" => "string"},
                %{
                  "name" => "secret_tag",
                  "title" => "Secret Tag",
                  "type" => "string",
                  "private" => true
                }
              ]
            }
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.create_document(
        priv_type,
        %{
          "doc_id" => priv_id,
          "title" => secret_title,
          "bio" => "Initial public bio",
          "note" => secret_note,
          "meta" => %{"public_tag" => "Initial tag", "secret_tag" => secret_nested}
        },
        @dataset,
        c.scope
      )

    path = "#{c.base}/#{priv_type};#{priv_id}"
    {:ok, view, _} = live(c.conn, path)
    assert eventually(fn -> has_element?(view, "[data-desk-form-box]") end, 100)

    # Seed in-progress user edits on readable fields plus writer-era private
    # values in `editor_form`, `editor_store_doc`, and unsaved tracking assigns.
    :sys.replace_state(view.pid, fn state ->
      assigns = state.socket.assigns

      edited_form =
        assigns.editor_form
        |> Map.put("bio", readable_edit)
        |> Map.put("meta", %{
          "public_tag" => nested_readable_edit,
          "secret_tag" => secret_nested
        })

      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: edited_form,
          editor_store_doc: assigns.editor_doc,
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["bio", "note"]),
          editor_unsaved_bases: %{"bio" => "Initial public bio", "note" => secret_note}
        )

      %{state | socket: socket}
    end)

    # Trigger a render so CONTROL confirms writer sees all values in `[data-desk-form-box]`.
    send(view.pid, :desk_refresh)
    before_html = view |> element("[data-desk-form-box]") |> render()
    assert before_html =~ secret_title
    assert before_html =~ secret_note
    assert before_html =~ secret_nested
    assert before_html =~ readable_edit
    assert before_html =~ nested_readable_edit

    demote!(c)

    # Mark ONLY the active document stale and fire `:desk_refresh`.
    send(view.pid, {
      :document_changed,
      %{type: priv_type, doc_id: priv_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    after_html = view |> element("[data-desk-form-box]") |> render()

    # Restricted values are stripped from `[data-desk-form-box]`.
    refute after_html =~ secret_title
    refute after_html =~ secret_note
    refute after_html =~ secret_nested

    # In-progress readable edits survive intact.
    assert after_html =~ readable_edit
    assert after_html =~ nested_readable_edit

    # Cached editor assigns also hold no restricted values.
    assigns = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = assigns.desk_viewer
    assert assigns.editor_doc.title == nil
    assert assigns.editor_doc.content["note"] == nil
    assert assigns.editor_doc.content["meta"]["secret_tag"] == nil
    assert assigns.editor_form["title"] == ""
    assert assigns.editor_form["note"] == ""
    assert assigns.editor_form["bio"] == readable_edit
    assert assigns.editor_form["meta"] == %{"public_tag" => nested_readable_edit}
    assert assigns.editor_store_doc.title == nil
    assert assigns.editor_store_doc.content["note"] == nil
    assert assigns.editor_unsaved_keys == MapSet.new(["bio"])
    assert assigns.editor_unsaved_bases == %{"bio" => "Initial public bio"}
  end

  # P2 #3: `desk-doc-copy` immediately after role change — BEFORE any refresh or
  # patch — must resolve the live viewer via `ViewerClamp.viewer/1` and exclude
  # restricted values from pushed `desk:doc-copied` JSON, HTML, and plain text.
  test "desk-doc-copy immediately after role change excludes restricted values from JSON, HTML, and plain text",
       c do
    n = System.unique_integer([:positive])
    secret_title = "Copysecrettitle#{n}"
    secret_note = "Copysecretnote#{n}"
    public_bio = "Public copy bio #{n}"
    priv_type = "dhr_cp_#{n}"
    priv_id = "dhr-cp-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => priv_type,
          "title" => "Copy Redact #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string", "private" => true},
            %{"name" => "bio", "title" => "Bio", "type" => "string"},
            %{"name" => "note", "title" => "Note", "type" => "string", "private" => true}
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.create_document(
        priv_type,
        %{
          "doc_id" => priv_id,
          "title" => secret_title,
          "bio" => public_bio,
          "note" => secret_note
        },
        @dataset,
        c.scope
      )

    path = "#{c.base}/#{priv_type};#{priv_id}"
    {:ok, view, _} = live(c.conn, path)
    assert eventually(fn -> has_element?(view, "[data-pane-editing]") end, 100)

    # CONTROL: while admin, `desk-doc-copy` includes every field in JSON/HTML/text.
    render_hook(view, "desk-doc-copy", %{})
    assert_push_event(view, "desk:doc-copied", writer_clip)
    assert writer_clip.json =~ secret_title
    assert writer_clip.json =~ secret_note
    assert writer_clip.html =~ secret_note
    assert writer_clip.text =~ secret_note

    # Demote WITHOUT triggering `:desk_refresh` or any patch; cached `desk_viewer` is still nil.
    demote!(c)
    assert :sys.get_state(view.pid).socket.assigns.desk_viewer == nil

    render_hook(view, "desk-doc-copy", %{})
    assert_push_event(view, "desk:doc-copied", reader_clip)

    for payload <- [reader_clip.json, reader_clip.html, reader_clip.text] do
      assert payload =~ public_bio
      refute payload =~ secret_title
      refute payload =~ secret_note
    end

    # The live viewer recheck also syncs `desk_viewer` and clamps the form.
    assert %CallerContext{is_admin: false} = :sys.get_state(view.pid).socket.assigns.desk_viewer
    form_html = view |> element("[data-desk-form-box]") |> render()
    assert form_html =~ public_bio
    refute form_html =~ secret_title
    refute form_html =~ secret_note
  end

  # Sibling sweep: `desk-item-copy`, `desk-field-copy`, and `toggle-diff`
  # immediately after a role change (before any refresh or patch) must resolve
  # the live viewer and redact restricted values rather than reading cached
  # writer assigns.
  test "sibling handlers desk-item-copy, desk-field-copy, and toggle-diff redact immediately after role change before refresh",
       c do
    n = System.unique_integer([:positive])
    secret_note = "Siblingsecretnote#{n}"
    secret_item = "Siblingsecretitem#{n}"
    secret_priv_arr = "Siblingsecretarr#{n}"
    public_item = "Public item label #{n}"
    sib_type = "dhr_sib_#{n}"
    sib_id = "dhr-sib-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => sib_type,
          "title" => "Sibling #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "note", "title" => "Note", "type" => "string", "private" => true},
            %{
              "name" => "items",
              "title" => "Items",
              "type" => "arrayOf",
              "of" => [
                %{
                  "type" => "object",
                  "name" => "row",
                  "fields" => [
                    %{"name" => "label", "title" => "Label", "type" => "string"},
                    %{
                      "name" => "secret_item",
                      "title" => "Secret Item",
                      "type" => "string",
                      "private" => true
                    }
                  ]
                }
              ]
            },
            %{
              "name" => "private_items",
              "title" => "Private Items",
              "type" => "arrayOf",
              "private" => true,
              "of" => [
                %{
                  "type" => "object",
                  "name" => "prow",
                  "fields" => [%{"name" => "label", "title" => "Label", "type" => "string"}]
                }
              ]
            }
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.create_document(
        sib_type,
        %{
          "doc_id" => sib_id,
          "title" => "Sibling Doc",
          "note" => secret_note,
          "items" => [
            %{
              "_key" => "i1",
              "_type" => "row",
              "label" => public_item,
              "secret_item" => secret_item
            }
          ],
          "private_items" => [%{"_key" => "p1", "_type" => "prow", "label" => secret_priv_arr}]
        },
        @dataset,
        c.scope
      )

    {:ok, _} = Content.publish_document(sib_id, sib_type, @dataset, c.scope)

    {:ok, _} =
      Content.upsert_document(
        sib_type,
        %{
          "doc_id" => Content.draft_id(sib_id),
          "title" => "Sibling Doc Draft",
          "content" => %{
            "note" => "#{secret_note}-draft",
            "items" => [
              %{
                "_key" => "i1",
                "_type" => "row",
                "label" => public_item,
                "secret_item" => secret_item
              }
            ],
            "private_items" => [%{"_key" => "p1", "_type" => "prow", "label" => secret_priv_arr}]
          }
        },
        @dataset,
        c.scope
      )

    path = "#{c.base}/#{sib_type};#{sib_id}"
    {:ok, view, _} = live(c.conn, path)
    assert eventually(fn -> has_element?(view, "[data-pane-editing]") end, 100)

    # Open a second admin view to exercise `toggle-diff` right after demotion
    # before any refresh or copy has synced `desk_viewer`.
    {:ok, diff_view, _} = live(c.conn, path)
    assert eventually(fn -> has_element?(diff_view, "[data-pane-editing]") end, 100)

    # Snapshot a pre-refresh socket to exercise `FieldActions.handle_event/3` directly too.
    pre_demote_socket = :sys.get_state(view.pid).socket
    assert pre_demote_socket.assigns.desk_viewer == nil
    assert :sys.get_state(diff_view.pid).socket.assigns.desk_viewer == nil

    # Demote BEFORE any refresh or patch.
    demote!(c)

    # 1. `desk-field-copy` on a private field via pre-refresh socket refuses to leak.
    {:noreply, field_copy_socket} =
      BarkparkWeb.Studio.Desk.FieldActions.handle_event(
        "desk-field-copy",
        %{"field" => "note"},
        pre_demote_socket
      )

    field_copy_events = inspect(field_copy_socket.private.live_temp.push_events)
    refute field_copy_events =~ secret_note
    assert field_copy_events =~ "Empty value, nothing to copy"

    # 2. `desk-item-copy` (a `:read` event) on a public array redacts private subfields.
    render_hook(view, "desk-item-copy", %{"field" => "items", "path" => "items", "index" => "0"})
    assert_push_event(view, "desk:field-copied", item_clip)

    for payload <- [item_clip.json, item_clip.html, item_clip.text] do
      assert payload =~ public_item
      refute payload =~ secret_item
    end

    # 3. `desk-item-copy` on a private array pushes nothing.
    render_hook(view, "desk-item-copy", %{
      "field" => "private_items",
      "path" => "private_items",
      "index" => "0"
    })

    refute_push_event(view, "desk:field-copied", %{field: "private_items"})

    # 4. `toggle-diff` (a `:none` event) immediately after demotion on an open view
    #    renders DraftDiff with no restricted values from `editor_doc` or `published_doc`.
    diff_html = render_hook(diff_view, "toggle-diff", %{})
    assert diff_html =~ "Sibling Doc Draft"
    refute diff_html =~ secret_note
    refute diff_html =~ secret_item
    refute diff_html =~ secret_priv_arr

    assert %CallerContext{is_admin: false} =
             :sys.get_state(diff_view.pid).socket.assigns.desk_viewer
  end

  # A real pool pointed at a port nothing listens on: its one connection never
  # comes up, so every checkout is dropped from the queue with
  # `DBConnection.ConnectionError`, as when the store is down.
  defp dead_pool do
    {:ok, listener} = :gen_tcp.listen(0, [])
    {:ok, port} = :inet.port(listener)
    :ok = :gen_tcp.close(listener)

    Repo.config()
    |> Keyword.drop([:name, :pool, :pool_size, :pool_count, :url, :socket, :socket_dir])
    |> Keyword.merge(
      name: nil,
      pool: DBConnection.ConnectionPool,
      pool_size: 1,
      hostname: "127.0.0.1",
      port: port,
      queue_target: 10,
      queue_interval: 10,
      backoff_min: 5_000,
      backoff_max: 5_000
    )
    |> Repo.start_link()
  end

  defp on_repo(repo, fun) do
    previous = Repo.put_dynamic_repo(repo)

    try do
      fun.()
    after
      Repo.put_dynamic_repo(previous)
    end
  end

  # The LiveView's own process takes `repo` for its reads from now on.
  defp page_repo(view, repo) do
    :sys.replace_state(view.pid, fn state ->
      Repo.put_dynamic_repo(repo)
      state
    end)
  end

  defp pane_id(view) do
    [_, id] = Regex.run(~r/\bid="([^"]+)"/, view |> element(@pane) |> render())
    id
  end
end
