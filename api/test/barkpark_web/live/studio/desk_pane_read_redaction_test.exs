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
  alias Barkpark.Repo
  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.{Membership, Role, RolePermission}
  alias BarkparkWeb.Studio.Desk.LiveRefresh
  alias BarkparkWeb.Studio.Desk.PaneComponent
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
      scope: scope,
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

    assert eventually(fn -> fields(view) =~ "Story bio two" end, 100)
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

  defp pane_id(view) do
    [_, id] = Regex.run(~r/\bid="([^"]+)"/, view |> element(@pane) |> render())
    id
  end
end
