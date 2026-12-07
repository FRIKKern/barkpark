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
  alias BarkparkWeb.Studio.Desk.LiveRefresh
  alias BarkparkWeb.Studio.Desk.ReviewChanges

  defmodule QueryErrorAdapter do
    @behaviour Ecto.Adapter
    @behaviour Ecto.Adapter.Queryable

    @impl Ecto.Adapter
    defmacro __before_compile__(_env), do: :ok

    @impl Ecto.Adapter
    def ensure_all_started(_config, _type), do: {:ok, []}

    @impl Ecto.Adapter
    def init(_config) do
      child_spec = %{
        id: __MODULE__,
        start: {Agent, :start_link, [fn -> :ok end]}
      }

      {:ok, child_spec, %{}}
    end

    @impl Ecto.Adapter
    def checkout(_meta, _opts, fun), do: fun.()

    @impl Ecto.Adapter
    def checked_out?(_meta), do: false

    @impl Ecto.Adapter
    def loaders(_primitive, type), do: [type]

    @impl Ecto.Adapter
    def dumpers(_primitive, type), do: [type]

    @impl Ecto.Adapter.Queryable
    def prepare(cmd, query), do: {:nocache, {cmd, query}}

    @impl Ecto.Adapter.Queryable
    def execute(_meta, _query_meta, {:nocache, {_cmd, query}}, _params, _opts) do
      raise Ecto.QueryError, query: query, message: "simulated store query error"
    end

    @impl Ecto.Adapter.Queryable
    def stream(_meta, _query_meta, {:nocache, {_cmd, query}}, _params, _opts) do
      raise Ecto.QueryError, query: query, message: "simulated store query error"
    end
  end

  defmodule QueryErrorRepo do
    use Ecto.Repo, otp_app: :barkpark, adapter: QueryErrorAdapter
  end

  defmodule PostgrexErrorAdapter do
    @behaviour Ecto.Adapter
    @behaviour Ecto.Adapter.Queryable

    @impl Ecto.Adapter
    defmacro __before_compile__(_env), do: :ok

    @impl Ecto.Adapter
    def ensure_all_started(_config, _type), do: {:ok, []}

    @impl Ecto.Adapter
    def init(_config) do
      child_spec = %{
        id: __MODULE__,
        start: {Agent, :start_link, [fn -> :ok end]}
      }

      {:ok, child_spec, %{}}
    end

    @impl Ecto.Adapter
    def checkout(_meta, _opts, fun), do: fun.()

    @impl Ecto.Adapter
    def checked_out?(_meta), do: false

    @impl Ecto.Adapter
    def loaders(_primitive, type), do: [type]

    @impl Ecto.Adapter
    def dumpers(_primitive, type), do: [type]

    @impl Ecto.Adapter.Queryable
    def prepare(cmd, query), do: {:nocache, {cmd, query}}

    @impl Ecto.Adapter.Queryable
    def execute(_meta, _query_meta, _query_cache, _params, _opts) do
      raise Postgrex.Error, message: "simulated postgrex store error"
    end

    @impl Ecto.Adapter.Queryable
    def stream(_meta, _query_meta, _query_cache, _params, _opts) do
      raise Postgrex.Error, message: "simulated postgrex store error"
    end
  end

  defmodule PostgrexErrorRepo do
    use Ecto.Repo, otp_app: :barkpark, adapter: PostgrexErrorAdapter
  end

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

  defp promote!(c) do
    {:ok, _} =
      Membership
      |> Repo.get!(c.seat.id)
      |> Ecto.Changeset.change(role: "admin")
      |> Repo.update()

    assert %Membership{role: "admin"} = Repo.get!(Membership, c.seat.id)
  end

  defp start_query_error_repo! do
    start_supervised!(
      Supervisor.child_spec({QueryErrorRepo, name: nil}, id: {QueryErrorRepo, make_ref()})
    )
  end

  defp start_postgrex_error_repo! do
    start_supervised!(
      Supervisor.child_spec({PostgrexErrorRepo, name: nil}, id: {PostgrexErrorRepo, make_ref()})
    )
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
    #    selection intact, leaves confirmation closed, and pushes a retry toast.
    page_repo(view, dead)
    _ = render_click(view, "bulk-unpublish", %{"pane" => pane})
    assert Process.alive?(view.pid)
    assert_push_event(view, "desk:bulk-toast", %{tone: "critical", title: toast_title})
    assert toast_title =~ "Retry"

    live_assigns = :sys.get_state(view.pid).socket.assigns
    assert live_assigns.desk_bulk_confirm == nil
    assert live_assigns.desk_bulk[pane].ids == ids
  end

  test "P2 #5: re-promoting a demoted viewer with Review changes closed restores desk_changes and keeps readable pending edits",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_repro_#{n}"
    doc_id = "dhr-p2-repro-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Repromote #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "bio", "title" => "Bio", "type" => "string"},
            %{
              "name" => "tier_note",
              "title" => "Tier Note",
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
          "bio" => "Initial bio",
          "tier_note" => %{"public" => "Same public", "secret" => "Published secret"}
        },
        @dataset,
        c.scope
      )

    {:ok, _} = Content.publish_document(doc_id, type, @dataset, c.scope)

    # Draft differs ONLY in the restricted nested subfield `tier_note.secret`.
    {:ok, _} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Same Title",
          "content" => %{
            "bio" => "Initial bio",
            "tier_note" => %{"public" => "Same public", "secret" => "Draft secret"}
          }
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-desk-form-box]") end)

    # CONTROL: Review changes is closed, admin sees change bar for `tier_note`.
    initial_assigns = :sys.get_state(view.pid).socket.assigns
    assert initial_assigns.desk_review == nil
    assert initial_assigns.desk_changes.fields == MapSet.new(["tier_note"])
    assert has_element?(view, "[data-desk-form-box] button.change-bar[data-desk-change-bar]")

    # Stage readable pending edits in the open form before demotion.
    :sys.replace_state(view.pid, fn state ->
      updated_form =
        state.socket.assigns.editor_form
        |> Map.put("title", "Pending Title")
        |> Map.put("bio", "Pending bio")
        |> Map.put("tier_note", %{"public" => "Pending public", "secret" => "Draft secret"})

      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: updated_form,
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["title", "bio", "tier_note"])
        )

      %{state | socket: socket}
    end)

    # Demote to reader and trigger live refresh while Review changes stays closed.
    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    demoted_socket = :sys.get_state(view.pid).socket
    demoted = demoted_socket.assigns
    assert %CallerContext{is_admin: false} = demoted.desk_viewer
    assert demoted.desk_review == nil
    assert demoted.desk_changes.fields == MapSet.new()
    assert ReviewChanges.bar(demoted, "tier_note") == nil
    refute has_element?(view, "[data-desk-form-box] button.change-bar[data-desk-change-bar]")
    assert demoted.editor_form["title"] == "Pending Title"
    assert demoted.editor_form["bio"] == "Pending bio"
    assert demoted.editor_form["tier_note"] == %{"public" => "Pending public"}

    # Upgrade path fails safely if the DB errors (stays on restricted viewer so next refresh retries).
    {:ok, dead} = dead_pool()
    on_exit(fn -> Repo.stop_export_pool(dead) end)

    failed_upgrade =
      on_repo(dead, fn ->
        LiveRefresh.sync_viewer(demoted_socket, nil)
      end)

    assert %CallerContext{is_admin: false} = failed_upgrade.assigns.desk_viewer

    # Re-promote to admin and refresh while Review changes remains closed.
    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored_socket = :sys.get_state(view.pid).socket
    restored = restored_socket.assigns
    assert restored.desk_viewer == nil
    assert restored.desk_review == nil
    assert restored.desk_changes.fields == MapSet.new(["tier_note"])
    assert is_binary(ReviewChanges.bar(restored, "tier_note"))
    assert has_element?(view, "[data-desk-form-box] button.change-bar[data-desk-change-bar]")

    # Active draft, published twin, and restricted subfield are restored while readable pending edits survive.
    assert restored.editor_doc.content["tier_note"]["secret"] == "Draft secret"
    assert restored.desk_published.doc.content["tier_note"]["secret"] == "Published secret"
    assert restored.editor_form["title"] == "Pending Title"
    assert restored.editor_form["bio"] == "Pending bio"

    assert restored.editor_form["tier_note"] == %{
             "public" => "Pending public",
             "secret" => "Draft secret"
           }

    # Zero extra DB queries when the viewer did not transition.
    ref = make_ref()
    parent = self()
    handler_id = "p2-repro-no-transition-#{n}"

    :telemetry.attach(
      handler_id,
      [:barkpark, :repo, :query],
      fn _event, _meas, _meta, _cfg -> send(parent, {:repo_query, ref}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    _ = LiveRefresh.sync_viewer(restored_socket, nil)
    refute_received {:repo_query, ^ref}
  end

  test "P2 #6: bulk unpublish and bulk publish capability-gate DB outages close confirm, keep selection, push desk:bulk-toast, and halt writes",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_bconf_#{n}"
    ids = ["dhr-bconf-#{n}-1", "dhr-bconf-#{n}-2"]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Bulk Confirm Outage #{n}",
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
          %{"doc_id" => id, "title" => "Published #{idx}"},
          @dataset,
          c.scope
        )

      {:ok, _} = Content.publish_document(id, type, @dataset, c.scope)

      {:ok, _} =
        Content.upsert_document(
          type,
          %{"doc_id" => Content.draft_id(id), "title" => "Draft #{idx}"},
          @dataset,
          c.scope
        )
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

    {:ok, dead} = dead_pool()
    on_exit(fn -> Repo.stop_export_pool(dead) end)
    query_error_repo = start_query_error_repo!()

    open_confirm = fn ->
      page_repo(view, Repo)
      render_click(view, "bulk-unpublish", %{"pane" => pane})
      render_async(view, 5_000)

      confirm = :sys.get_state(view.pid).socket.assigns.desk_bulk_confirm
      assert %{pane: ^pane, checking: false, busy: false} = confirm
    end

    # 1. Bulk unpublish confirmation during DBConnection.ConnectionError at Caps.gate/3.
    open_confirm.()
    page_repo(view, dead)
    _ = render_click(view, "bulk-unpublish", %{"pane" => pane, "confirm" => "true"})
    assert Process.alive?(view.pid)
    assert_push_event(view, "desk:bulk-toast", %{tone: "critical", title: unpub_conn_title})
    assert unpub_conn_title =~ "Retry"

    assigns = :sys.get_state(view.pid).socket.assigns
    assert assigns.desk_bulk_confirm == nil
    assert assigns.desk_bulk[pane].ids == ids
    assert assigns.desk_bulk[pane].running == nil

    # 2. Bulk unpublish confirmation during Ecto.QueryError at Caps.gate/3.
    open_confirm.()
    page_repo(view, query_error_repo)
    _ = render_click(view, "bulk-unpublish", %{"pane" => pane, "confirm" => "true"})
    assert Process.alive?(view.pid)
    assert_push_event(view, "desk:bulk-toast", %{tone: "critical", title: unpub_query_title})
    assert unpub_query_title =~ "Retry"

    assigns = :sys.get_state(view.pid).socket.assigns
    assert assigns.desk_bulk_confirm == nil
    assert assigns.desk_bulk[pane].ids == ids
    assert assigns.desk_bulk[pane].running == nil

    # 3. Bulk publish during DBConnection.ConnectionError at Caps.gate/3 (with confirm open).
    open_confirm.()
    page_repo(view, dead)
    _ = render_click(view, "bulk-publish", %{"pane" => pane})
    assert Process.alive?(view.pid)
    assert_push_event(view, "desk:bulk-toast", %{tone: "critical", title: pub_conn_title})
    assert pub_conn_title =~ "Retry"

    assigns = :sys.get_state(view.pid).socket.assigns
    assert assigns.desk_bulk_confirm == nil
    assert assigns.desk_bulk[pane].ids == ids
    assert assigns.desk_bulk[pane].running == nil

    # 4. Bulk publish during Ecto.QueryError at Caps.gate/3 (with confirm open).
    open_confirm.()
    page_repo(view, query_error_repo)
    _ = render_click(view, "bulk-publish", %{"pane" => pane})
    assert Process.alive?(view.pid)
    assert_push_event(view, "desk:bulk-toast", %{tone: "critical", title: pub_query_title})
    assert pub_query_title =~ "Retry"

    assigns = :sys.get_state(view.pid).socket.assigns
    assert assigns.desk_bulk_confirm == nil
    assert assigns.desk_bulk[pane].ids == ids
    assert assigns.desk_bulk[pane].running == nil

    # Verify writes were halted: published rows are intact and still have their original published titles.
    page_repo(view, Repo)

    for {id, idx} <- Enum.with_index(ids, 1) do
      assert {:ok, pub} = Content.get_document(id, type, @dataset, c.scope)
      assert pub.title == "Published #{idx}"
    end
  end

  test "P2 #7: Ecto.QueryError on promotion refresh and patch keeps desk_viewer intact and retries cleanly",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_qerr_#{n}"
    doc_id = "dhr-p2-qerr-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "QueryErr Promote #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "tier_note",
              "title" => "Tier Note",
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
          "tier_note" => %{"public" => "Same public", "secret" => "Published secret"}
        },
        @dataset,
        c.scope
      )

    {:ok, _} = Content.publish_document(doc_id, type, @dataset, c.scope)

    {:ok, _} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Same Title",
          "content" => %{
            "tier_note" => %{"public" => "Same public", "secret" => "Draft secret"}
          }
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-desk-form-box]") end)

    # Stage a pending readable edit before demotion.
    :sys.replace_state(view.pid, fn state ->
      updated_form = Map.put(state.socket.assigns.editor_form, "title", "Pending Title")

      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: updated_form,
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["title"])
        )

      %{state | socket: socket}
    end)

    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    demoted = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = demoted.desk_viewer
    assert demoted.desk_review == nil
    assert demoted.desk_changes.fields == MapSet.new()
    assert demoted.editor_form["title"] == "Pending Title"

    promote!(c)
    query_error_repo = start_query_error_repo!()
    postgrex_error_repo = start_postgrex_error_repo!()
    {:ok, dead} = dead_pool()
    on_exit(fn -> Repo.stop_export_pool(dead) end)

    # 1. `:desk_refresh` viewer lookup raises Ecto.QueryError: stays alive, keeps desk_viewer
    #    and pending edit intact, and retains pending recheck for the next `:desk_refresh`.
    page_repo(view, query_error_repo)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)
    assert Process.alive?(view.pid)

    after_refresh_err = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = after_refresh_err.desk_viewer
    assert after_refresh_err.editor_form["title"] == "Pending Title"

    # 2. Real LiveView `render_patch` to the same document (`inspect=on`) under all three
    #    store errors (Ecto.QueryError, DBConnection.ConnectionError, Postgrex.Error):
    #    stays alive and leaves scope, desk_viewer, and pending edit intact.
    for fault_repo <- [query_error_repo, dead, postgrex_error_repo] do
      page_repo(view, fault_repo)
      _ = render_patch(view, "#{c.base}/#{type};#{doc_id},inspect=on")
      assert Process.alive?(view.pid)

      after_patch_err = :sys.get_state(view.pid).socket.assigns
      assert %CallerContext{is_admin: false} = after_patch_err.desk_viewer
      assert after_patch_err.editor_form["title"] == "Pending Title"
    end

    # 3. Once the store recovers, sending ONLY `:desk_refresh` (no new `:document_changed`)
    #    promotes, restores `desk_changes`, and preserves the pending edit.
    page_repo(view, Repo)

    send(view.pid, :desk_refresh)
    _ = render(view)

    recovered = :sys.get_state(view.pid).socket.assigns
    assert recovered.desk_viewer == nil
    assert recovered.desk_review == nil
    assert recovered.desk_changes.fields == MapSet.new(["tier_note"])
    assert recovered.editor_form["title"] == "Pending Title"
    assert has_element?(view, "[data-desk-form-box] button.change-bar[data-desk-change-bar]")
  end

  test "P2 #9: promotion :desk_refresh with Review changes open survives Ecto.QueryError and recovers on next :desk_refresh",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_revopen_#{n}"
    doc_id = "dhr-p2-revopen-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "ReviewOpen Outage #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "tier_note",
              "title" => "Tier Note",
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
          "tier_note" => %{"public" => "Same public", "secret" => "Published secret"}
        },
        @dataset,
        c.scope
      )

    {:ok, _} = Content.publish_document(doc_id, type, @dataset, c.scope)

    {:ok, _} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Same Title",
          "content" => %{
            "tier_note" => %{"public" => "Same public", "secret" => "Draft secret"}
          }
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id},inspect=review")
    assert eventually(fn -> has_element?(view, "[data-desk-form-box]") end)

    initial = :sys.get_state(view.pid).socket.assigns
    assert is_map(initial.desk_review)
    assert Enum.any?(initial.desk_review.changes, &(&1.name == "tier_note"))

    demote!(c)
    send(view.pid, :desk_refresh)
    _ = render(view)

    demoted = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = demoted.desk_viewer
    assert is_map(demoted.desk_review)
    assert demoted.desk_changes.fields == MapSet.new()

    promote!(c)
    query_error_repo = start_query_error_repo!()
    page_repo(view, query_error_repo)

    send(view.pid, :desk_refresh)
    _ = render(view)
    assert Process.alive?(view.pid)

    during_err = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = during_err.desk_viewer

    page_repo(view, Repo)
    send(view.pid, :desk_refresh)
    _ = render(view)

    recovered = :sys.get_state(view.pid).socket.assigns
    assert recovered.desk_viewer == nil
    assert recovered.desk_changes.fields == MapSet.new(["tier_note"])
    assert is_map(recovered.desk_review)
    assert Enum.any?(recovered.desk_review.changes, &(&1.name == "tier_note"))
  end

  test "P2 #8: promotion preserves newly stored keyed and non-keyed rows alongside pending readable edits",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_rows_#{n}"
    doc_id = "dhr-p2-rows-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Rows Promote #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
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
              "name" => "notes",
              "title" => "Notes",
              "type" => "arrayOf",
              "of" => [
                %{
                  "type" => "object",
                  "name" => "plain_note",
                  "fields" => [
                    %{"name" => "public", "title" => "Public", "type" => "string"},
                    %{
                      "name" => "secret",
                      "title" => "Secret",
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
          "title" => "Rows Doc",
          "items" => [
            %{
              "_key" => "a",
              "_type" => "row",
              "label" => "Row A",
              "secret_item" => "Published Secret A"
            }
          ],
          "notes" => [
            %{"public" => "Note 1", "secret" => "Published Secret 1"}
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, _} = Content.publish_document(doc_id, type, @dataset, c.scope)

    {:ok, _} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Rows Doc",
          "content" => %{
            "items" => [
              %{
                "_key" => "a",
                "_type" => "row",
                "label" => "Row A",
                "secret_item" => "Draft Secret A"
              }
            ],
            "notes" => [
              %{"public" => "Note 1", "secret" => "Published Secret 1"}
            ]
          }
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-desk-form-box]") end)

    # Stage readable pending edits on keyed row `a`, an unsaved locally added row `local_c`,
    # and a pending readable edit on non-keyed row 0.
    :sys.replace_state(view.pid, fn state ->
      updated_form =
        state.socket.assigns.editor_form
        |> Map.put("items", [
          %{
            "_key" => "a",
            "_type" => "row",
            "label" => "Edited Row A",
            "secret_item" => "Draft Secret A"
          },
          %{
            "_key" => "local_c",
            "_type" => "row",
            "label" => "Unsaved Local C"
          }
        ])
        |> Map.put("notes", [
          %{"public" => "Edited Note 1", "secret" => "Published Secret 1"}
        ])

      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: updated_form,
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["items", "notes"])
        )

      %{state | socket: socket}
    end)

    # Demote editor to reader.
    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    demoted = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = demoted.desk_viewer

    assert demoted.editor_form["items"] == [
             %{"_key" => "a", "_type" => "row", "label" => "Edited Row A"},
             %{"_key" => "local_c", "_type" => "row", "label" => "Unsaved Local C"}
           ]

    # Another session appends keyed row `b` and non-keyed row 1 to the stored draft
    # before this editor receives a `:doc_updated` frame.
    {:ok, stored_draft} =
      Content.get_document(Content.draft_id(doc_id), type, @dataset, c.scope)

    stored_draft
    |> Ecto.Changeset.change(
      content: %{
        "items" => [
          %{
            "_key" => "a",
            "_type" => "row",
            "label" => "Row A",
            "secret_item" => "Draft Secret A"
          },
          %{
            "_key" => "b",
            "_type" => "row",
            "label" => "Row B",
            "secret_item" => "Draft Secret B"
          }
        ],
        "notes" => [
          %{"public" => "Note 1", "secret" => "Published Secret 1"},
          %{"public" => "Note 2", "secret" => "Draft Secret 2"}
        ]
      }
    )
    |> Repo.update!()

    # Re-promote before the editor receives the remote update and trigger `:desk_refresh`.
    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil
    assert MapSet.member?(restored.desk_changes.fields, "items")
    assert MapSet.member?(restored.desk_changes.fields, "notes")

    assert Enum.map(restored.editor_doc.content["items"], & &1["_key"]) == ["a", "b"]

    assert restored.editor_form["items"] == [
             %{
               "_key" => "a",
               "_type" => "row",
               "label" => "Edited Row A",
               "secret_item" => "Draft Secret A"
             },
             %{
               "_key" => "b",
               "_type" => "row",
               "label" => "Row B",
               "secret_item" => "Draft Secret B"
             },
             %{
               "_key" => "local_c",
               "_type" => "row",
               "label" => "Unsaved Local C"
             }
           ]

    assert restored.editor_form["notes"] == [
             %{"public" => "Edited Note 1", "secret" => "Published Secret 1"},
             %{"public" => "Note 2", "secret" => "Draft Secret 2"}
           ]
  end

  test "P2 #10: promotion preserves middle-inserted keyed row position and merges remotely shifted unkeyed positional rows without splitting",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_pos_#{n}"
    doc_id = "dhr-p2-pos-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Row Position #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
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
              "name" => "notes",
              "title" => "Notes",
              "type" => "arrayOf",
              "of" => [
                %{
                  "type" => "object",
                  "name" => "plain_note",
                  "fields" => [
                    %{"name" => "public", "title" => "Public", "type" => "string"},
                    %{
                      "name" => "secret",
                      "title" => "Secret",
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
          "title" => "Position Doc",
          "items" => [
            %{"_key" => "a", "_type" => "row", "label" => "Row A", "secret_item" => "Sec A"},
            %{"_key" => "d", "_type" => "row", "label" => "Row D", "secret_item" => "Sec D"}
          ],
          "notes" => [
            %{"public" => "Note 0", "secret" => "Secret 0"},
            %{"public" => "Note 1", "secret" => "Secret 1"}
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, _} = Content.publish_document(doc_id, type, @dataset, c.scope)

    {:ok, _} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Position Doc",
          "content" => %{
            "items" => [
              %{
                "_key" => "a",
                "_type" => "row",
                "label" => "Row A",
                "secret_item" => "Draft Sec A"
              },
              %{"_key" => "d", "_type" => "row", "label" => "Row D", "secret_item" => "Sec D"}
            ],
            "notes" => [
              %{"public" => "Note 0", "secret" => "Secret 0"},
              %{"public" => "Note 1", "secret" => "Secret 1"}
            ]
          }
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-desk-form-box]") end)

    # Local edits:
    # - insert unsaved `local_c` between `a` and `d` -> `[a, local_c, d]`
    # - edit second unkeyed note `n1` locally -> `[n0, n1_edited]`
    :sys.replace_state(view.pid, fn state ->
      updated_form =
        state.socket.assigns.editor_form
        |> Map.put("items", [
          %{"_key" => "a", "_type" => "row", "label" => "Row A", "secret_item" => "Draft Sec A"},
          %{"_key" => "local_c", "_type" => "row", "label" => "Unsaved Local C"},
          %{"_key" => "d", "_type" => "row", "label" => "Row D", "secret_item" => "Sec D"}
        ])
        |> Map.put("notes", [
          %{"public" => "Note 0", "secret" => "Secret 0"},
          %{"public" => "Edited Note 1", "secret" => "Secret 1"}
        ])

      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: updated_form,
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["items", "notes"])
        )

      %{state | socket: socket}
    end)

    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    assert %CallerContext{is_admin: false} = :sys.get_state(view.pid).socket.assigns.desk_viewer

    # Remote session appends `b` to `items` (`[a, d, b]`) and deletes `n0` from `notes` (`[n1]`).
    {:ok, stored_draft} =
      Content.get_document(Content.draft_id(doc_id), type, @dataset, c.scope)

    stored_draft
    |> Ecto.Changeset.change(
      content: %{
        "items" => [
          %{"_key" => "a", "_type" => "row", "label" => "Row A", "secret_item" => "Draft Sec A"},
          %{"_key" => "d", "_type" => "row", "label" => "Row D", "secret_item" => "Sec D"},
          %{"_key" => "b", "_type" => "row", "label" => "Row B", "secret_item" => "Draft Sec B"}
        ],
        "notes" => [
          %{"public" => "Note 1", "secret" => "Secret 1"}
        ]
      }
    )
    |> Repo.update!()

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil

    assert restored.editor_form["items"] == [
             %{
               "_key" => "a",
               "_type" => "row",
               "label" => "Row A",
               "secret_item" => "Draft Sec A"
             },
             %{"_key" => "local_c", "_type" => "row", "label" => "Unsaved Local C"},
             %{"_key" => "d", "_type" => "row", "label" => "Row D", "secret_item" => "Sec D"},
             %{
               "_key" => "b",
               "_type" => "row",
               "label" => "Row B",
               "secret_item" => "Draft Sec B"
             }
           ]

    assert restored.editor_form["notes"] == [
             %{"public" => "Edited Note 1", "secret" => "Secret 1"}
           ]
  end

  test "P2 #11: promotion aligns local/remote unkeyed deletions with visible edits and anchors remote keyed insertions across local reorders",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_align_#{n}"
    doc_id = "dhr-p2-align-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Align Merge #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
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
              "name" => "notes",
              "title" => "Notes",
              "type" => "arrayOf",
              "of" => [
                %{
                  "type" => "object",
                  "name" => "plain_note",
                  "fields" => [
                    %{"name" => "public", "title" => "Public", "type" => "string"},
                    %{
                      "name" => "secret",
                      "title" => "Secret",
                      "type" => "string",
                      "private" => true
                    }
                  ]
                }
              ]
            },
            %{
              "name" => "notes2",
              "title" => "Notes2",
              "type" => "arrayOf",
              "of" => [
                %{
                  "type" => "object",
                  "name" => "rich_note",
                  "fields" => [
                    %{"name" => "heading", "title" => "Heading", "type" => "string"},
                    %{"name" => "body", "title" => "Body", "type" => "string"},
                    %{
                      "name" => "secret",
                      "title" => "Secret",
                      "type" => "string",
                      "private" => true
                    }
                  ]
                }
              ]
            },
            %{
              "name" => "notes3",
              "title" => "Notes3",
              "type" => "arrayOf",
              "of" => [
                %{
                  "type" => "object",
                  "name" => "single_note",
                  "fields" => [
                    %{"name" => "public", "title" => "Public", "type" => "string"},
                    %{
                      "name" => "secret",
                      "title" => "Secret",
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

    base_items = [
      %{"_key" => "a", "_type" => "row", "label" => "Row A", "secret_item" => "Sec A"},
      %{"_key" => "d", "_type" => "row", "label" => "Row D", "secret_item" => "Sec D"},
      %{"_key" => "e", "_type" => "row", "label" => "Row E", "secret_item" => "Sec E"},
      %{"_key" => "f", "_type" => "row", "label" => "Row F", "secret_item" => "Sec F"}
    ]

    base_notes = [
      %{"public" => "Alpha note", "secret" => "Secret 0"},
      %{"public" => "Beta note", "secret" => "Secret 1"}
    ]

    base_notes2 = [
      %{"heading" => "Alpha", "body" => "First", "secret" => "Secret 0"},
      %{"heading" => "Beta", "body" => "Second", "secret" => "Secret 1"}
    ]

    base_notes3 = [
      %{"public" => "Alpha note", "secret" => "Secret 0"},
      %{"public" => "Beta note", "secret" => "Secret 1"}
    ]

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Align Doc",
          "items" => base_items,
          "notes" => base_notes,
          "notes2" => base_notes2,
          "notes3" => base_notes3
        },
        @dataset,
        c.scope
      )

    {:ok, _} = Content.publish_document(doc_id, type, @dataset, c.scope)

    {:ok, _} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Align Doc",
          "content" => %{
            "items" => base_items,
            "notes" => base_notes,
            "notes2" => base_notes2,
            "notes3" => base_notes3
          }
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-desk-form-box]") end)

    # Local pending edits before demotion:
    # 1. `items`: reorder `[a, d, e, f]` -> `[d, a, e, f]`
    # 2. `notes`: delete `n0` locally and edit `n1` locally
    # 3. `notes2`: edit `n1.body` locally
    # 4. `notes3`: edit `n1.public` locally
    :sys.replace_state(view.pid, fn state ->
      updated_form =
        state.socket.assigns.editor_form
        |> Map.put("items", [
          %{"_key" => "d", "_type" => "row", "label" => "Row D", "secret_item" => "Sec D"},
          %{"_key" => "a", "_type" => "row", "label" => "Row A", "secret_item" => "Sec A"},
          %{"_key" => "e", "_type" => "row", "label" => "Row E", "secret_item" => "Sec E"},
          %{"_key" => "f", "_type" => "row", "label" => "Row F", "secret_item" => "Sec F"}
        ])
        |> Map.put("notes", [
          %{"public" => "Beta note edited", "secret" => "Secret 1"}
        ])
        |> Map.put("notes2", [
          %{"heading" => "Alpha", "body" => "First", "secret" => "Secret 0"},
          %{"heading" => "Beta", "body" => "Second local", "secret" => "Secret 1"}
        ])
        |> Map.put("notes3", [
          %{"public" => "Alpha note", "secret" => "Secret 0"},
          %{"public" => "Beta note local", "secret" => "Secret 1"}
        ])

      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: updated_form,
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["items", "notes", "notes2", "notes3"])
        )

      %{state | socket: socket}
    end)

    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    assert %CallerContext{is_admin: false} = :sys.get_state(view.pid).socket.assigns.desk_viewer

    # Remote session updates stored draft before `:doc_updated` arrives:
    # 1. `items`: insert `b` between `e` and `f` -> `[a, d, e, b, f]`
    # 2. `notes`: update `n1.secret` to `"Updated Secret 1"` while `n0` remains `"Secret 0"`
    # 3. `notes2`: delete `n0` AND change `n1.heading` to `"Beta remote"`
    # 4. `notes3`: delete `n0` AND change `n1.public` to `"Beta note remote"`
    {:ok, stored_draft} =
      Content.get_document(Content.draft_id(doc_id), type, @dataset, c.scope)

    stored_draft
    |> Ecto.Changeset.change(
      content: %{
        "items" => [
          %{"_key" => "a", "_type" => "row", "label" => "Row A", "secret_item" => "Sec A"},
          %{"_key" => "d", "_type" => "row", "label" => "Row D", "secret_item" => "Sec D"},
          %{"_key" => "e", "_type" => "row", "label" => "Row E", "secret_item" => "Sec E"},
          %{"_key" => "b", "_type" => "row", "label" => "Row B", "secret_item" => "Sec B"},
          %{"_key" => "f", "_type" => "row", "label" => "Row F", "secret_item" => "Sec F"}
        ],
        "notes" => [
          %{"public" => "Alpha note", "secret" => "Secret 0"},
          %{"public" => "Beta note", "secret" => "Updated Secret 1"}
        ],
        "notes2" => [
          %{"heading" => "Beta remote", "body" => "Second", "secret" => "Secret 1"}
        ],
        "notes3" => [
          %{"public" => "Beta note remote", "secret" => "Secret 1"}
        ]
      }
    )
    |> Repo.update!()

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil

    # P2 #3: `[d, a, e, b, f]` (remote insertion `b` anchored before `f` across local reorder).
    assert restored.editor_form["items"] == [
             %{"_key" => "d", "_type" => "row", "label" => "Row D", "secret_item" => "Sec D"},
             %{"_key" => "a", "_type" => "row", "label" => "Row A", "secret_item" => "Sec A"},
             %{"_key" => "e", "_type" => "row", "label" => "Row E", "secret_item" => "Sec E"},
             %{"_key" => "b", "_type" => "row", "label" => "Row B", "secret_item" => "Sec B"},
             %{"_key" => "f", "_type" => "row", "label" => "Row F", "secret_item" => "Sec F"}
           ]

    # P2 #1: local delete `n0` + edit `n1` attaches `n1`'s updated secret, NOT `n0`'s.
    assert restored.editor_form["notes"] == [
             %{"public" => "Beta note edited", "secret" => "Updated Secret 1"}
           ]

    # P2 #2 (multi-field): remote delete `n0` + visible edit on `n1` merges into ONE row.
    assert restored.editor_form["notes2"] == [
             %{"heading" => "Beta remote", "body" => "Second local", "secret" => "Secret 1"}
           ]

    # P2 #2 (single-field): remote delete `n0` + visible edit on `n1` merges into ONE row.
    assert restored.editor_form["notes3"] == [
             %{"public" => "Beta note local", "secret" => "Secret 1"}
           ]
  end

  test "P2 #12: promotion handles tie-safe unkeyed local delete, remote delete with heading/body collision, unkeyed reorder, and duplicate _key rows",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_adv_#{n}"
    doc_id = "dhr-p2-adv-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Advanced List Merge #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "cars",
              "title" => "Cars",
              "type" => "arrayOf",
              "of" => [
                %{
                  "type" => "object",
                  "name" => "car_row",
                  "fields" => [
                    %{"name" => "public", "title" => "Public", "type" => "string"},
                    %{
                      "name" => "secret",
                      "title" => "Secret",
                      "type" => "string",
                      "private" => true
                    }
                  ]
                }
              ]
            },
            %{
              "name" => "entries",
              "title" => "Entries",
              "type" => "arrayOf",
              "of" => [
                %{
                  "type" => "object",
                  "name" => "entry_row",
                  "fields" => [
                    %{"name" => "heading", "title" => "Heading", "type" => "string"},
                    %{"name" => "body", "title" => "Body", "type" => "string"},
                    %{"name" => "marker", "title" => "Marker", "type" => "string"},
                    %{"name" => "note", "title" => "Note", "type" => "string"},
                    %{
                      "name" => "secret",
                      "title" => "Secret",
                      "type" => "string",
                      "private" => true
                    }
                  ]
                }
              ]
            },
            %{
              "name" => "order_rows",
              "title" => "Order Rows",
              "type" => "arrayOf",
              "of" => [
                %{
                  "type" => "object",
                  "name" => "order_row",
                  "fields" => [
                    %{"name" => "public", "title" => "Public", "type" => "string"},
                    %{
                      "name" => "secret",
                      "title" => "Secret",
                      "type" => "string",
                      "private" => true
                    }
                  ]
                }
              ]
            },
            %{
              "name" => "dup_items",
              "title" => "Dup Items",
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

    base_content = %{
      "cars" => [
        %{"public" => "car", "secret" => "Secret Car"},
        %{"public" => "bar", "secret" => "Secret Bar"}
      ],
      "entries" => [
        %{
          "heading" => "H1",
          "body" => "B1",
          "marker" => "mA",
          "note" => "nA",
          "secret" => "Secret A"
        },
        %{
          "heading" => "H2",
          "body" => "B2",
          "marker" => "mB",
          "note" => "nB",
          "secret" => "Secret B"
        }
      ],
      "order_rows" => [
        %{"public" => "Alpha", "secret" => "Secret Alpha"},
        %{"public" => "Beta", "secret" => "Secret Beta"}
      ],
      "dup_items" => [
        %{"_key" => "x", "_type" => "row", "label" => "First", "secret_item" => "Sec 1"},
        %{"_key" => "x", "_type" => "row", "label" => "Second", "secret_item" => "Sec 2"}
      ]
    }

    {:ok, _} =
      Content.create_document(
        type,
        Map.merge(%{"doc_id" => doc_id, "title" => "Adv Doc"}, base_content),
        @dataset,
        c.scope
      )

    {:ok, _} = Content.publish_document(doc_id, type, @dataset, c.scope)

    {:ok, _} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Adv Doc",
          "content" => base_content
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-desk-form-box]") end)

    # Stage local edits before demotion:
    # - P2-1 (`cars`): delete `car`, rename `bar` -> `tar`
    # - P2-2 (`entries`): edit `B`'s `note` -> `"nB-local"`
    # - P2-3 (`order_rows`): reorder `[Alpha, Beta]` -> `[Beta, Alpha]`
    # - P2-4 (`dup_items`): edit ONLY the 2nd `_key: "x"` row
    :sys.replace_state(view.pid, fn state ->
      updated_form =
        state.socket.assigns.editor_form
        |> Map.put("cars", [%{"public" => "tar", "secret" => "Secret Bar"}])
        |> Map.put("entries", [
          %{
            "heading" => "H1",
            "body" => "B1",
            "marker" => "mA",
            "note" => "nA",
            "secret" => "Secret A"
          },
          %{
            "heading" => "H2",
            "body" => "B2",
            "marker" => "mB",
            "note" => "nB-local",
            "secret" => "Secret B"
          }
        ])
        |> Map.put("order_rows", [
          %{"public" => "Beta", "secret" => "Secret Beta"},
          %{"public" => "Alpha", "secret" => "Secret Alpha"}
        ])
        |> Map.put("dup_items", [
          %{"_key" => "x", "_type" => "row", "label" => "First", "secret_item" => "Sec 1"},
          %{"_key" => "x", "_type" => "row", "label" => "Second Edited", "secret_item" => "Sec 2"}
        ])

      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: updated_form,
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["cars", "entries", "order_rows", "dup_items"])
        )

      %{state | socket: socket}
    end)

    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    demoted = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = demoted.desk_viewer
    # Opaque HMAC tags only — zero plaintext private values held while demoted.
    refute inspect(demoted[:desk_row_tags]) =~ "Secret"

    # Remote session updates stored draft before `:doc_updated` arrives:
    # - P2-1 (`cars`): update `bar`'s restricted value to `"Updated Secret Bar"`
    # - P2-2 (`entries`): delete `A`, mutate `B` heading/body to match old `A` (`H1`, `B1`),
    #   keeping `marker: "mB"` and `secret: "Secret B"`
    # - P2-3 (`order_rows`): keep both `[Alpha, Beta]`
    # - P2-4 (`dup_items`): keep both duplicate `_key: "x"` rows
    {:ok, stored_draft} =
      Content.get_document(Content.draft_id(doc_id), type, @dataset, c.scope)

    stored_draft
    |> Ecto.Changeset.change(
      content: %{
        "cars" => [
          %{"public" => "car", "secret" => "Secret Car"},
          %{"public" => "bar", "secret" => "Updated Secret Bar"}
        ],
        "entries" => [
          %{
            "heading" => "H1",
            "body" => "B1",
            "marker" => "mB",
            "note" => "nB",
            "secret" => "Secret B"
          }
        ],
        "order_rows" => base_content["order_rows"],
        "dup_items" => base_content["dup_items"]
      }
    )
    |> Repo.update!()

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil

    # P2-1: `tar` receives `bar`'s updated restricted value, never `car`'s.
    assert restored.editor_form["cars"] == [
             %{"public" => "tar", "secret" => "Updated Secret Bar"}
           ]

    # P2-2: ONE merged `B` row with mutated heading/body, local note edit, and `Secret B`.
    assert restored.editor_form["entries"] == [
             %{
               "heading" => "H1",
               "body" => "B1",
               "marker" => "mB",
               "note" => "nB-local",
               "secret" => "Secret B"
             }
           ]

    # P2-3: Unkeyed local reorder `[Beta, Alpha]` keeps both restricted values.
    assert restored.editor_form["order_rows"] == [
             %{"public" => "Beta", "secret" => "Secret Beta"},
             %{"public" => "Alpha", "secret" => "Secret Alpha"}
           ]

    # P2-4: Editing only the 2nd duplicate `_key: "x"` row leaves row 1 untouched.
    assert restored.editor_form["dup_items"] == [
             %{"_key" => "x", "_type" => "row", "label" => "First", "secret_item" => "Sec 1"},
             %{
               "_key" => "x",
               "_type" => "row",
               "label" => "Second Edited",
               "secret_item" => "Sec 2"
             }
           ]

    # Stateless ListMerge tie-hardening: without tags, a shortened-list exact similarity tie
    # (`[car, bar]` -> `[tar]`) never attaches `car`'s restricted value to `tar`.
    stateless_cars =
      BarkparkWeb.Studio.Desk.ViewerRestore.ListMerge.merge_list(
        [
          %{"public" => "car", "secret" => "Secret Car"},
          %{"public" => "bar", "secret" => "Updated Secret Bar"}
        ],
        [%{"public" => "car"}, %{"public" => "bar"}],
        [%{"public" => "tar"}],
        [%{"public" => "car"}, %{"public" => "bar"}]
      )

    refute Enum.any?(stateless_cars, &(&1["public"] == "tar" and &1["secret"] == "Secret Car"))

    # Array-op provenance tracking (`remove_row`, `move_down`) keeps unkeyed
    # base indices aligned across local array mutations without storing restricted values.
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowTags

    base_socket = %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        desk_row_tags: %{
          salt: <<1::256>>,
          base_tags: %{["cars"] => [<<2::256>>, <<3::256>>]},
          local_base_indices: %{["cars"] => [0, 1]}
        }
      }
    }

    cars_list = [%{"public" => "car"}, %{"public" => "bar"}]

    tracked =
      RowTags.track_array_op(base_socket, ["cars"], "remove_row", 0, %{}, cars_list)

    assert tracked.assigns.desk_row_tags.local_base_indices[["cars"]] == [1]

    moved =
      RowTags.track_array_op(base_socket, ["cars"], "move_down", 0, %{}, cars_list)

    assert moved.assigns.desk_row_tags.local_base_indices[["cars"]] == [1, 0]
  end

  test "P2 #13: demoting a writer on Revision view or Published view clamps cached views and leaks zero private values on Copy document before refresh",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_revpub_#{n}"
    doc_id = "dhr-p2-revpub-#{n}"
    rev_secret = "TOP_SECRET_REV_#{n}"
    draft_secret = "TOP_SECRET_DRAFT_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "RevPub Redaction #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "secret_note",
              "title" => "Secret Note",
              "type" => "string",
              "private" => true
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
          "title" => "Public V1",
          "content" => %{"secret_note" => rev_secret}
        },
        @dataset,
        c.scope
      )

    {:ok, _} = Content.publish_document(doc_id, type, @dataset, c.scope)

    {:ok, _} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Public Draft",
          "content" => %{"secret_note" => draft_secret}
        },
        @dataset,
        c.scope
      )

    revs = Content.list_revisions(doc_id, type, @dataset, [limit: 10] ++ c.scope)
    rev = Enum.find(revs, fn r -> get_in(r.content || %{}, ["secret_note"]) == rev_secret end)
    assert rev != nil

    # Part A: Open Revision view as writer, demote, trigger Copy document before any refresh.
    {:ok, rev_view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id},rev=#{rev.id}")
    assert eventually(fn -> has_element?(rev_view, "[data-desk-revision-footer]") end)
    assert render(rev_view) =~ rev_secret

    demote!(c)
    render_hook(rev_view, "desk-doc-copy", %{})
    assert_push_event(rev_view, "desk:doc-copied", rev_copied)
    refute inspect(rev_copied) =~ rev_secret
    refute inspect(rev_copied) =~ draft_secret

    after_rev_html = render(rev_view)
    refute after_rev_html =~ rev_secret
    refute after_rev_html =~ draft_secret

    rev_assigns = :sys.get_state(rev_view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = rev_assigns.desk_viewer
    refute inspect(rev_assigns.desk_revision.doc.content) =~ rev_secret
    refute inspect(rev_assigns.desk_revision.form) =~ rev_secret

    # Part B: Open Published view as writer, demote, trigger Copy document before any refresh.
    promote!(c)
    {:ok, pub_view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}?perspective=published")
    assert eventually(fn -> has_element?(pub_view, "[data-desk-published-form]") end)
    assert render(pub_view) =~ rev_secret

    demote!(c)
    render_hook(pub_view, "desk-doc-copy", %{})
    assert_push_event(pub_view, "desk:doc-copied", pub_copied)
    refute inspect(pub_copied) =~ rev_secret
    refute inspect(pub_copied) =~ draft_secret

    after_pub_html = render(pub_view)
    refute after_pub_html =~ rev_secret
    refute after_pub_html =~ draft_secret

    pub_assigns = :sys.get_state(pub_view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = pub_assigns.desk_viewer
    refute inspect(pub_assigns.desk_published_view.doc.content) =~ rev_secret
    refute inspect(pub_assigns.desk_published_view.form) =~ rev_secret
  end

  test "P2 #14: duplicate-_key deletion, identical-after-redaction unkeyed reorder, and nested unkeyed rows inside keyed groups preserve exact restricted values",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_nested_#{n}"
    doc_id = "dhr-p2-nested-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Nested Merge #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "dup_rows",
              "title" => "Duplicate Key Rows",
              "type" => "array",
              "of" => [
                %{
                  "type" => "object",
                  "name" => "row",
                  "fields" => [
                    %{"name" => "label", "type" => "string"},
                    %{"name" => "secret", "type" => "string", "private" => true}
                  ]
                }
              ]
            },
            %{
              "name" => "same_rows",
              "title" => "Identical Visible Rows",
              "type" => "array",
              "of" => [
                %{
                  "type" => "object",
                  "fields" => [
                    %{"name" => "public", "type" => "string"},
                    %{"name" => "secret", "type" => "string", "private" => true}
                  ]
                }
              ]
            },
            %{
              "name" => "groups",
              "title" => "Keyed Groups",
              "type" => "array",
              "of" => [
                %{
                  "type" => "object",
                  "name" => "group",
                  "fields" => [
                    %{"name" => "name", "type" => "string"},
                    %{
                      "name" => "entries",
                      "type" => "array",
                      "of" => [
                        %{
                          "type" => "object",
                          "fields" => [
                            %{"name" => "heading", "type" => "string"},
                            %{"name" => "body", "type" => "string"},
                            %{"name" => "marker", "type" => "string"},
                            %{"name" => "note", "type" => "string"},
                            %{"name" => "secret", "type" => "string", "private" => true}
                          ]
                        }
                      ]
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

    base_content = %{
      "dup_rows" => [
        %{"_key" => "x", "_type" => "row", "label" => "Alpha", "secret" => "Secret Alpha"},
        %{"_key" => "x", "_type" => "row", "label" => "Beta", "secret" => "Secret Beta"}
      ],
      "same_rows" => [
        %{"public" => "Same", "secret" => "Secret One"},
        %{"public" => "Same", "secret" => "Secret Two"}
      ],
      "groups" => [
        %{
          "_key" => "g1",
          "_type" => "group",
          "name" => "Group 1",
          "entries" => [
            %{
              "heading" => "H1",
              "body" => "B1",
              "marker" => "mA",
              "note" => "nA",
              "secret" => "Secret A"
            },
            %{
              "heading" => "H2",
              "body" => "B2",
              "marker" => "mB",
              "note" => "nB",
              "secret" => "Secret B"
            }
          ]
        }
      ]
    }

    {:ok, _} =
      Content.create_document(
        type,
        %{"doc_id" => doc_id, "title" => "Nested Merge", "content" => base_content},
        @dataset,
        c.scope
      )

    {:ok, _} = Content.publish_document(doc_id, type, @dataset, c.scope)

    {:ok, _} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Nested Merge",
          "content" => base_content
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    # Pending local edits before demotion:
    # - P2-1 (`dup_rows`): delete 1st duplicate `_key: "x"` row (`Alpha`), keep `Beta`
    # - P2-3 (`same_rows`): reorder two unkeyed rows that look identical after redaction
    # - P2-4 (`groups[0].entries`): edit nested `B`'s note (`nB` -> `nB-local`)
    :sys.replace_state(view.pid, fn state ->
      updated_form =
        state.socket.assigns.editor_form
        |> Map.put("dup_rows", [
          %{"_key" => "x", "_type" => "row", "label" => "Beta", "secret" => "Secret Beta"}
        ])
        |> Map.put("same_rows", [
          %{"public" => "Same", "secret" => "Secret Two"},
          %{"public" => "Same", "secret" => "Secret One"}
        ])
        |> Map.put("groups", [
          %{
            "_key" => "g1",
            "_type" => "group",
            "name" => "Group 1",
            "entries" => [
              %{
                "heading" => "H1",
                "body" => "B1",
                "marker" => "mA",
                "note" => "nA",
                "secret" => "Secret A"
              },
              %{
                "heading" => "H2",
                "body" => "B2",
                "marker" => "mB",
                "note" => "nB-local",
                "secret" => "Secret B"
              }
            ]
          }
        ])

      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: updated_form,
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["dup_rows", "same_rows", "groups"])
        )

      %{state | socket: socket}
    end)

    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    demoted = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = demoted.desk_viewer
    refute inspect(demoted[:desk_row_tags]) =~ "Secret"

    # Remote session updates stored draft while demoted:
    # - P2-1 (`dup_rows`): updates `Beta`'s secret to `"Updated Secret Beta"`
    # - P2-3 (`same_rows`): unchanged remotely
    # - P2-4 (`groups[0].entries`): deletes `A`, mutates `B` heading/body to `H1`/`B1`
    {:ok, stored_draft} =
      Content.get_document(Content.draft_id(doc_id), type, @dataset, c.scope)

    stored_draft
    |> Ecto.Changeset.change(
      content: %{
        "dup_rows" => [
          %{"_key" => "x", "_type" => "row", "label" => "Alpha", "secret" => "Secret Alpha"},
          %{"_key" => "x", "_type" => "row", "label" => "Beta", "secret" => "Updated Secret Beta"}
        ],
        "same_rows" => base_content["same_rows"],
        "groups" => [
          %{
            "_key" => "g1",
            "_type" => "group",
            "name" => "Group 1",
            "entries" => [
              %{
                "heading" => "H1",
                "body" => "B1",
                "marker" => "mB",
                "note" => "nB",
                "secret" => "Secret B"
              }
            ]
          }
        ]
      }
    )
    |> Repo.update!()

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil

    # P2-1: Survivor `Beta` gets `Beta`'s updated restricted value, NEVER `Alpha`'s.
    assert restored.editor_form["dup_rows"] == [
             %{
               "_key" => "x",
               "_type" => "row",
               "label" => "Beta",
               "secret" => "Updated Secret Beta"
             }
           ]

    # P2-3: Pending reorder of identical-after-redaction unkeyed rows is preserved!
    assert restored.editor_form["same_rows"] == [
             %{"public" => "Same", "secret" => "Secret Two"},
             %{"public" => "Same", "secret" => "Secret One"}
           ]

    # P2-4: Nested unkeyed `entries` inside keyed group merges into 1 row with `Secret B`.
    assert restored.editor_form["groups"] == [
             %{
               "_key" => "g1",
               "_type" => "group",
               "name" => "Group 1",
               "entries" => [
                 %{
                   "heading" => "H1",
                   "body" => "B1",
                   "marker" => "mB",
                   "note" => "nB-local",
                   "secret" => "Secret B"
                 }
               ]
             }
           ]

    # Nested `array_op` provenance canonicalizes keyed parent index to `{:key, "g1"}`.
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowTags

    nested_socket = %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        editor_form: base_content,
        desk_row_tags: nil
      }
    }

    nested_tracked =
      RowTags.track_array_op(
        nested_socket,
        ["groups", 0, "entries"],
        "remove_row",
        0,
        %{},
        base_content["groups"] |> hd() |> Map.fetch!("entries")
      )

    assert nested_tracked.assigns.desk_row_tags.local_base_indices[
             ["groups", {:key, "g1"}, "entries"]
           ] == [1]
  end

  test "P2 #15: saving an unkeyed reorder via array-op clears provenance so demote/promote does not swap private values",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_saved_reorder_#{n}"
    doc_id = "dhr-p2-saved-reorder-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Saved Reorder #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "order_rows",
              "title" => "Order Rows",
              "type" => "array",
              "of" => [
                %{
                  "type" => "object",
                  "fields" => [
                    %{"name" => "public", "type" => "string"},
                    %{"name" => "secret", "type" => "string", "private" => true}
                  ]
                }
              ]
            }
          ]
        },
        @dataset,
        c.scope
      )

    initial_rows = [
      %{"public" => "Alpha", "secret" => "Secret Alpha"},
      %{"public" => "Beta", "secret" => "Secret Beta"}
    ]

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Saved Reorder",
          "content" => %{"order_rows" => initial_rows}
        },
        @dataset,
        c.scope
      )

    {:ok, _} = Content.publish_document(doc_id, type, @dataset, c.scope)

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    # Reorder `[Alpha, Beta]` -> `[Beta, Alpha]` via real LiveView `array_op`, which saves to DB.
    render_click(view, "array_op", %{
      "action" => "move_down",
      "path" => "order_rows",
      "index" => "0",
      "_bp_doc" => BarkparkWeb.Studio.StudioLive.PostIdentity.value(@dataset, type, doc_id)
    })

    after_save = :sys.get_state(view.pid).socket.assigns

    assert after_save.editor_doc.content["order_rows"] == [
             %{"public" => "Beta", "secret" => "Secret Beta"},
             %{"public" => "Alpha", "secret" => "Secret Alpha"}
           ]

    # Provenance must be cleared when save advances `editor_doc`.
    assert after_save[:desk_row_tags] == nil

    # Demote and re-promote: private values must stay attached to their own rows, never swapped.
    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)
    assert %CallerContext{is_admin: false} = :sys.get_state(view.pid).socket.assigns.desk_viewer

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil

    assert restored.editor_form["order_rows"] == [
             %{"public" => "Beta", "secret" => "Secret Beta"},
             %{"public" => "Alpha", "secret" => "Secret Alpha"}
           ]
  end

  test "P2 #16: demoting clamps desk_history entries as well as revisions, and promoting an unchanged published doc reloads history so Review changes restores private-field diffs",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_hist_#{n}"
    doc_id = "dhr-p2-hist-#{n}"
    secret_v1 = "HIST_SECRET_V1_#{n}"
    secret_v2 = "HIST_SECRET_V2_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "History Clamp #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "secret_note",
              "title" => "Secret Note",
              "type" => "string",
              "private" => true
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
          "content" => %{"secret_note" => secret_v1}
        },
        @dataset,
        c.scope
      )

    {:ok, _} = Content.publish_document(doc_id, type, @dataset, c.scope)

    {:ok, _} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Same Title",
          "content" => %{"secret_note" => secret_v2}
        },
        @dataset,
        c.scope
      )

    {:ok, _} = Content.publish_document(doc_id, type, @dataset, c.scope)

    # Open the unchanged published document directly on the Review changes tab as writer.
    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id},inspect=review")

    assert eventually(fn ->
             assigns = :sys.get_state(view.pid).socket.assigns
             is_map(assigns[:desk_history]) and is_map(assigns[:desk_review])
           end)

    writer_html = render(view)
    assert writer_html =~ secret_v1
    assert writer_html =~ secret_v2

    # Demote writer and trigger an event before refresh (`desk-doc-copy`).
    demote!(c)
    render_hook(view, "desk-doc-copy", %{})
    assert_push_event(view, "desk:doc-copied", _copied)

    demoted_html = render(view)
    refute demoted_html =~ secret_v1
    refute demoted_html =~ secret_v2

    demoted = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = demoted.desk_viewer
    # Neither `revisions` NOR `entries` inside `desk_history` may retain private values.
    refute inspect(demoted.desk_history.revisions) =~ secret_v1
    refute inspect(demoted.desk_history.revisions) =~ secret_v2
    refute inspect(demoted.desk_history.entries) =~ secret_v1
    refute inspect(demoted.desk_history.entries) =~ secret_v2
    refute inspect(demoted.desk_review) =~ secret_v1
    refute inspect(demoted.desk_review) =~ secret_v2

    # Re-promote without modifying the published document (doc_id / rev / updated_at unchanged).
    promote!(c)
    send(view.pid, :desk_refresh)
    promoted_html = render(view)

    promoted = :sys.get_state(view.pid).socket.assigns
    assert promoted.desk_viewer == nil
    assert inspect(promoted.desk_history.revisions) =~ secret_v2
    assert inspect(promoted.desk_history.entries) =~ secret_v2
    assert promoted_html =~ secret_v1
    assert promoted_html =~ secret_v2
  end
end
