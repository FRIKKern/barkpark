defmodule BarkparkWeb.Studio.DeskReadRedactionP2RegressionsTest do
  @moduledoc """
  Regression tests for the four P2 read-redaction and DB-outage findings on
  the desk slice:

    1. Bracketed input names, list paths, and tagged hold keys in editor
       unsaved/clash/hold filtering during viewer transitions (owner-aware).
    2. Recomputing `desk_changes` on viewer transitions even when Review
       changes is closed and only a restricted subfield differs.
    3. `desk-field-copy` classified as `:read` in `Caps` and surviving DB
       outages cleanly alongside `desk-doc-copy`, `desk-item-copy`,
       `toggle-diff`, and `toggle-content-preview`.
    4. Bulk Unpublish DB errors in both storage lookup and admin/viewer gate
       keeping selection intact, leaving confirmation closed, and showing a
       retry message.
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
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.Desk.Bulk
  alias BarkparkWeb.Studio.Desk.EditorHost
  alias BarkparkWeb.Studio.Desk.ReviewChanges

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "dhr-p2-#{n}", name: "Desk P2 #{n}"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, role} = Repo.insert(Role.changeset(%Role{}, %{name: "reader", workspace_id: ws.id}))

    {:ok, _} =
      Repo.insert(
        RolePermission.changeset(%RolePermission{}, %{role_id: role.id, action: "read"})
      )

    {:ok, user} =
      Accounts.register_user(%{
        email: "dhr-p2-#{n}@example.com",
        password: "correct-horse-battery"
      })

    {:ok, seat} = TenancyAuth.create_membership(ws.id, user.id, "admin", "user")
    {:ok, raw} = Accounts.create_user_session_token(user)

    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"user_session" => raw}),
     user: user,
     seat: seat,
     ws: ws,
     scope: scope,
     base: base}
  end

  defp demote!(c) do
    {:ok, _} = c.seat |> Ecto.Changeset.change(role: "reader") |> Repo.update()
    assert %Membership{role: "reader"} = Repo.get!(Membership, c.seat.id)
  end

  defp eventually(fun, tries \\ 100) do
    Enum.any?(1..tries, fn _ -> fun.() or (Process.sleep(15) && false) end)
  end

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

  defp page_repo(view, repo) do
    :sys.replace_state(view.pid, fn state ->
      Repo.put_dynamic_repo(repo)
      state
    end)
  end

  defp on_repo(repo, fun) do
    previous = Repo.put_dynamic_repo(repo)

    try do
      fun.()
    after
      Repo.put_dynamic_repo(previous)
    end
  end

  test "P2 #1: viewer transition strips bracketed/list/tagged restricted clashes and preserves readable nested bases",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_clash_#{n}"
    doc_id = "dhr-p2-clash-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Clash #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "bio", "title" => "Bio", "type" => "string"},
            %{"name" => "note", "title" => "Note", "type" => "string", "private" => true},
            %{
              "name" => "meta",
              "title" => "Meta",
              "type" => "composite",
              "fields" => [
                %{"name" => "public", "title" => "Public", "type" => "string"},
                %{"name" => "secret", "title" => "Secret", "type" => "string", "private" => true},
                %{
                  "name" => "owner_note",
                  "title" => "Owner Note",
                  "type" => "string",
                  "visibility" => "owner_only"
                }
              ]
            },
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
            }
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Clash Doc",
          "bio" => "Initial bio",
          "note" => "Private note",
          "meta" => %{
            "public" => "Initial public",
            "secret" => "Private nested",
            "owner_note" => "Owner nested"
          },
          "items" => [
            %{
              "_key" => "k1",
              "_type" => "row",
              "label" => "Public row",
              "secret_item" => "Private row"
            }
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-desk-form-box]") end)

    secret_bracket = "SECRET_BRACKET_CONFLICT_#{n}"
    secret_doc_bracket = "SECRET_DOC_BRACKET_CONFLICT_#{n}"
    secret_lost = "SECRET_LOST_CONFLICT_#{n}"
    secret_array = "SECRET_ARRAY_CONFLICT_#{n}"
    public_bracket = "PUBLIC_BRACKET_CONFLICT_#{n}"

    :sys.replace_state(view.pid, fn state ->
      owned_doc = Map.put(state.socket.assigns.editor_doc, :owner_id, c.user.id)

      socket =
        Phoenix.Component.assign(state.socket,
          editor_doc: owned_doc,
          doc_conflict: true,
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["bio", "note", "meta"]),
          editor_unsaved_bases: %{
            "bio" => {"Initial bio", "Edited bio"},
            "note" => {"Private note", "Edited private"},
            ["meta", "public"] => {"Initial public", "Edited public"},
            ["meta", "secret"] => {"Private nested", "Edited secret"},
            ["meta", "owner_note"] => {"Owner nested", "Edited owner"}
          },
          editor_rt_clash: %{
            "meta[secret]" => [secret_bracket],
            "doc[meta][secret]" => [secret_doc_bracket],
            {:lost, "meta[secret]"} => [secret_lost],
            "items[0].secret_item" => [secret_array],
            "meta[public]" => [public_bracket]
          },
          editor_rt_held: %{
            "meta[secret]" => %{seq: 1, base: [], theirs: [], view: []},
            "meta[public]" => %{seq: 2, base: [], theirs: [], view: []}
          },
          editor_held_paths: %{
            {:rt, "meta[secret]"} => ["meta", "secret"],
            {:rt, "meta[public]"} => ["meta", "public"],
            {:text, ["meta", "secret"]} => ["meta", "secret"],
            {:text, ["meta", "public"]} => ["meta", "public"],
            {:rt, "doc[items][0].secret_item"} => ["items", {:key, "k1"}, "secret_item"],
            {:rt, "doc[items][0].label"} => ["items", {:key, "k1"}, "label"]
          },
          editor_rt_plain_wrote: %{
            {"doc[items]", "k1", ".secret_item"} => "secret wrote",
            {"doc[items]", "k1", ".label"} => "public wrote"
          },
          editor_text_paused: ["note", "bio"]
        )

      %{state | socket: socket}
    end)

    # CONTROL: before demotion, conflict banner renders restricted clash text.
    send(view.pid, :desk_refresh)
    before_html = render(view)
    assert before_html =~ secret_bracket
    assert before_html =~ secret_lost
    assert before_html =~ public_bracket

    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    after_html = render(view)

    # Zero restricted conflict text rendered; public clash text survives.
    refute after_html =~ secret_bracket
    refute after_html =~ secret_doc_bracket
    refute after_html =~ secret_lost
    refute after_html =~ secret_array
    assert after_html =~ public_bracket

    assigns = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = assigns.desk_viewer
    assert assigns.editor_rt_clash == %{"meta[public]" => [public_bracket]}
    assert Map.keys(assigns.editor_rt_held) == ["meta[public]"]

    assert Map.has_key?(assigns.editor_unsaved_bases, "bio")
    assert Map.has_key?(assigns.editor_unsaved_bases, ["meta", "public"])
    assert Map.has_key?(assigns.editor_unsaved_bases, ["meta", "owner_note"])
    refute Map.has_key?(assigns.editor_unsaved_bases, "note")
    refute Map.has_key?(assigns.editor_unsaved_bases, ["meta", "secret"])

    assert Map.has_key?(assigns.editor_held_paths, {:rt, "meta[public]"})
    assert Map.has_key?(assigns.editor_held_paths, {:text, ["meta", "public"]})
    assert Map.has_key?(assigns.editor_held_paths, {:rt, "doc[items][0].label"})
    refute Map.has_key?(assigns.editor_held_paths, {:rt, "meta[secret]"})
    refute Map.has_key?(assigns.editor_held_paths, {:text, ["meta", "secret"]})
    refute Map.has_key?(assigns.editor_held_paths, {:rt, "doc[items][0].secret_item"})

    assert assigns.editor_rt_plain_wrote == %{{"doc[items]", "k1", ".label"} => "public wrote"}
    assert assigns.editor_text_paused == ["bio"]

    # Owner-aware check: a different (non-owner) viewer drops `owner_only` nested base.
    other_viewer = %CallerContext{is_admin: false, user_id: Ecto.UUID.generate()}
    other_socket = EditorHost.clamp_for_viewer(:sys.get_state(view.pid).socket, other_viewer)
    refute Map.has_key?(other_socket.assigns.editor_unsaved_bases, ["meta", "owner_note"])
    assert Map.has_key?(other_socket.assigns.editor_unsaved_bases, ["meta", "public"])
  end

  test "P2 #2: desk_changes recomputes on viewer transition when Review changes is closed", c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_chg_#{n}"
    doc_id = "dhr-p2-chg-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Changes #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "meta",
              "title" => "Meta",
              "type" => "composite",
              "fields" => [
                %{"name" => "public", "title" => "Public", "type" => "string"},
                %{"name" => "secret", "title" => "Secret", "type" => "string", "private" => true}
              ]
            }
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Same Title",
          "meta" => %{"public" => "Same public", "secret" => "Published secret"}
        },
        @dataset,
        c.scope
      )

    {:ok, _} = Content.publish_document(doc_id, type, @dataset, c.scope)

    # Change ONLY the restricted nested subfield in the draft.
    {:ok, _} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Same Title",
          "content" => %{"meta" => %{"public" => "Same public", "secret" => "Draft secret"}}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-desk-form-box]") end)

    # CONTROL: Review changes is closed, yet admin sees the change bar for `meta`.
    before_assigns = :sys.get_state(view.pid).socket.assigns
    assert before_assigns.desk_review == nil
    assert before_assigns.desk_changes.fields == MapSet.new(["meta"])
    assert has_element?(view, "[data-desk-form-box] button.change-bar[data-desk-change-bar]")

    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    after_assigns = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = after_assigns.desk_viewer
    assert after_assigns.desk_review == nil
    assert after_assigns.desk_changes.fields == MapSet.new()
    assert ReviewChanges.bar(after_assigns, "meta") == nil
    refute has_element?(view, "[data-desk-form-box] button.change-bar[data-desk-change-bar]")

    # Positive control: when a readable subfield in `meta` actually differs from
    # published, recomputing `desk_changes` on viewer transition preserves `meta`.
    public_diff_doc = %{
      before_assigns.editor_doc
      | content: put_in(before_assigns.editor_doc.content, ["meta", "public"], "Changed public")
    }

    public_diff_socket =
      %{before_assigns | editor_doc: public_diff_doc}
      |> then(&%Phoenix.LiveView.Socket{assigns: &1})
      |> EditorHost.clamp_for_viewer(after_assigns.desk_viewer)

    assert public_diff_socket.assigns.desk_changes.fields == MapSet.new(["meta"])
  end

  test "P2 #3: desk-field-copy is :read and copy/toggle events stay mounted during DB outage",
       c do
    assert Caps.classify("desk-field-copy") == :read
    assert Caps.classify("desk-doc-copy") == :read
    assert Caps.classify("desk-item-copy") == :read
    assert Caps.classify("toggle-diff") == :none
    assert Caps.classify("toggle-content-preview") == :none

    n = System.unique_integer([:positive])
    type = "dhr_p2_cp_#{n}"
    doc_id = "dhr-p2-cp-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Copy Outage #{n}",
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
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Public Title #{n}",
          "note" => "Secret Note #{n}",
          "items" => [%{"_key" => "r1", "_type" => "row", "label" => "Row 1"}]
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-desk-form-box]") end)

    # Demoted reader can still copy a public field via LiveView `desk-field-copy`,
    # while copying a private field refuses to leak.
    demote!(c)

    render_hook(view, "desk-field-copy", %{"field" => "title"})
    assert_push_event(view, "desk:field-copied", %{field: "title", text: copied_title})
    assert copied_title =~ "Public Title #{n}"

    render_hook(view, "desk-field-copy", %{"field" => "note"})
    assert_push_event(view, "desk:field-copied", %{field: "note", empty: _})

    # During a DB outage, none of the copy/display events crash in Caps.gate/3.
    {:ok, dead} = dead_pool()
    on_exit(fn -> Repo.stop_export_pool(dead) end)
    page_repo(view, dead)

    render_hook(view, "desk-field-copy", %{"field" => "title"})
    assert Process.alive?(view.pid)
    refute_push_event(view, "desk:field-copied", %{field: "title"})

    render_hook(view, "desk-doc-copy", %{})
    assert Process.alive?(view.pid)
    refute_push_event(view, "desk:doc-copied", %{})

    render_hook(view, "desk-item-copy", %{"field" => "items", "path" => "items", "index" => "0"})
    assert Process.alive?(view.pid)
    refute_push_event(view, "desk:field-copied", %{field: "items"})

    render_hook(view, "toggle-diff", %{})
    assert Process.alive?(view.pid)

    render_hook(view, "toggle-content-preview", %{})
    assert Process.alive?(view.pid)
  end

  test "P2 #4: Bulk Unpublish during DB outage keeps selection, closes confirm, and shows retry message",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_blk_#{n}"
    ids = ["dhr-blk-#{n}-1", "dhr-blk-#{n}-2"]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Bulk Outage #{n}",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset,
        c.scope
      )

    for {id, idx} <- Enum.with_index(ids, 1) do
      {:ok, _} =
        Content.create_document(
          type,
          %{"doc_id" => id, "title" => "Doc #{idx}"},
          @dataset,
          c.scope
        )

      {:ok, _} = Content.publish_document(id, type, @dataset, c.scope)
    end

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type}")
    render_async(view, 5_000)

    [_, pane] = Regex.run(~r/<section[^>]* id="(desk-pane-1-[^"]+)"/, render(view))
    render_click(view, "bulk-select", %{"pane" => pane, "on" => "true"})

    for id <- ids do
      view
      |> element(~s([data-pane-index="1"] .bulk-check input[phx-value-id="#{id}"]))
      |> render_click(%{"id" => id})
    end

    assert has_element?(view, ~s([data-pane-index="1"] [role="status"]), "2 selected")
    socket = :sys.get_state(view.pid).socket

    # 1. Initial storage lookup raises Postgrex.Error (:undefined_table) in Bulk.ask/3.
    _ =
      Repo.transaction(fn ->
        Repo.query!("SET LOCAL search_path TO pg_temp")
        res = Bulk.handle_event("bulk-unpublish", %{"pane" => pane}, socket)
        send(self(), {:undef_res, res})
        Repo.rollback(:done)
      end)

    assert_received {:undef_res, {:noreply, undef_socket}}

    assert undef_socket.assigns.desk_bulk_confirm == nil
    assert undef_socket.assigns.desk_bulk[pane].ids == ids

    assert Enum.any?(
             undef_socket.private.live_temp.push_events,
             fn [name, payload] ->
               name == "desk:bulk-toast" and payload.tone == "critical" and
                 payload.title =~ "Retry"
             end
           )

    # 2. Admin/viewer gate in Bulk.ask/3 raises DBConnection.ConnectionError when stored succeeds.
    {:ok, dead} = dead_pool()
    on_exit(fn -> Repo.stop_export_pool(dead) end)

    nil_dataset_socket =
      Phoenix.Component.assign(socket,
        dataset: nil,
        desk_bulk_scope: {nil, Keyword.take(c.scope, [:workspace_id, :project_id])},
        desk_bulk:
          Map.update!(socket.assigns.desk_bulk, pane, fn st ->
            %{st | scope: {nil, Keyword.take(c.scope, [:workspace_id, :project_id])}}
          end)
      )

    {:noreply, gate_socket} =
      on_repo(dead, fn ->
        Bulk.handle_event("bulk-unpublish", %{"pane" => pane}, nil_dataset_socket)
      end)

    assert gate_socket.assigns.desk_bulk_confirm == nil
    assert gate_socket.assigns.desk_bulk[pane].ids == ids

    assert Enum.any?(
             gate_socket.private.live_temp.push_events,
             fn [name, payload] ->
               name == "desk:bulk-toast" and payload.tone == "critical" and
                 payload.title =~ "Retry"
             end
           )

    # 3. Full LiveView DB outage on `bulk-unpublish` click stays mounted, keeps
    #    selection intact, leaves confirmation closed, and shows a retry flash.
    page_repo(view, dead)
    html = render_click(view, "bulk-unpublish", %{"pane" => pane})
    assert Process.alive?(view.pid)
    assert html =~ "Retry"

    live_assigns = :sys.get_state(view.pid).socket.assigns
    assert live_assigns.desk_bulk_confirm == nil
    assert live_assigns.desk_bulk[pane].ids == ids
  end
end
