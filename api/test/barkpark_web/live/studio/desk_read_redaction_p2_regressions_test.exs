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

  describe "Desk publish controls after a permission change" do
    setup c do
      n = System.unique_integer([:positive])
      type = "desk_publish_#{n}"
      id = "desk-publish-#{n}"

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => type,
            "title" => "Story",
            "visibility" => "public",
            "fields" => [
              %{"name" => "title", "title" => "Title", "type" => "string"},
              %{"name" => "notes", "title" => "Notes", "type" => "string", "private" => true}
            ]
          },
          @dataset,
          c.scope
        )

      attrs = %{"doc_id" => id, "title" => "A new story", "notes" => "Private draft notes"}
      {:ok, _} = Content.create_document(type, attrs, @dataset, c.scope)

      if c[:document_state] in [:published, :published_with_draft] do
        {:ok, _} = Content.publish_document(id, type, @dataset, c.scope)
      end

      if c[:document_state] == :published_with_draft do
        {:ok, _} =
          Content.upsert_document(
            type,
            %{attrs | "doc_id" => "drafts." <> id, "title" => "Edited story"},
            @dataset,
            c.scope
          )
      end

      path = "#{c.base}/#{type};#{id}"
      {:ok, view, _} = live(c.conn, path)
      render_async(view, 5_000)

      if c[:document_state] != :published do
        assert has_element?(view, "[data-desk-publish]:not([disabled])")
      end

      assert render(view) =~ "Private draft notes"

      %{view: view, path: path, type: type, id: id}
    end

    test "a refused publish disables Publish until permissions can be read again", c do
      page_repo(c.view, start_postgrex_error_repo!())

      assert BarkparkWeb.EditorPost.press_on(c.view, element(c.view, "[data-desk-publish]")) =~
               "Could not verify access right now"

      assert has_element?(c.view, "[data-desk-publish][disabled]")

      page_repo(c.view, Repo)
      render_patch(c.view, c.path)
      assert has_element?(c.view, "[data-desk-publish]:not([disabled])")

      # Change the role directly so the publish request sees it before the Desk hears about it.
      Repo.update!(Ecto.Changeset.change(c.seat, role: "contributor"))

      assert BarkparkWeb.EditorPost.press_on(c.view, element(c.view, "[data-desk-publish]")) =~
               "Your role can edit drafts"

      assert has_element?(c.view, "[data-desk-publish][disabled]")
      assert {:error, :not_found} = Content.get_document(c.id, c.type, @dataset, c.scope)
    end

    test "a seat notification during a store outage keeps the Desk up and drops privileged state",
         c do
      shares = ~s(button[phx-click="shares-open"])
      assert has_element?(c.view, shares)

      page_repo(c.view, start_postgrex_error_repo!())
      send(c.view.pid, {:workspace_seats_changed, c.ws.id})

      html = render(c.view)
      assert has_element?(c.view, "#desk-panes")
      assert html =~ "A new story"
      refute html =~ "Private draft notes"
      refute has_element?(c.view, "[data-desk-publish]:not([disabled])")
      refute has_element?(c.view, shares)

      page_repo(c.view, Repo)
      send(c.view.pid, {:workspace_seats_changed, c.ws.id})
      assert has_element?(c.view, "[data-desk-publish]:not([disabled])")
      assert render(c.view) =~ "Private draft notes"
    end

    test "a permission refresh closes the open Schedule publish dialog", c do
      item =
        ~s([data-pane-editing] [id$="-editor-actions"] [data-desk-doc-action="schedule-publish"])

      dialog = ~s([data-desk-dialog="schedule-publish"])

      c.view |> element(item) |> render_click()
      assert has_element?(c.view, "#{dialog} button[type=submit]:not([disabled])")

      refresh_publish_access(c)

      refute has_element?(c.view, item)
      refute has_element?(c.view, dialog)
    end

    for {action, dialog, state} <- [
          {"unpublish", "unpublish", :published},
          {"discard-draft", "discard", :published_with_draft},
          {"delete-doc", "delete", :published_with_draft}
        ] do
      @tag document_state: state
      test "a permission refresh closes the open #{dialog} dialog", c do
        item =
          ~s([data-pane-editing] [id$="-editor-actions"] [data-desk-doc-action="#{unquote(action)}"])

        dialog = ~s([data-desk-dialog="#{unquote(dialog)}"])

        BarkparkWeb.EditorPost.press_on(c.view, element(c.view, item))
        assert has_element?(c.view, "#{dialog} button[data-desk-confirm]:not([disabled])")

        refresh_publish_access(c)

        refute has_element?(c.view, dialog)
      end
    end

    @tag document_state: :published_with_draft
    test "a refused Delete of a published document closes the dialog and disables Publish", c do
      item = ~s([data-pane-editing] [id$="-editor-actions"] [data-desk-doc-action="delete-doc"])
      dialog = ~s([data-desk-dialog="delete"])
      confirm = ~s(#{dialog} button[data-desk-confirm="delete"])

      BarkparkWeb.EditorPost.press_on(c.view, element(c.view, item))
      assert has_element?(c.view, "#{confirm}:not([disabled])")

      # Refuse the confirmation before the Desk receives a seat notification.
      Repo.update!(Ecto.Changeset.change(c.seat, role: "contributor"))

      assert BarkparkWeb.EditorPost.press_on(c.view, element(c.view, confirm)) =~
               "Your role can edit drafts"

      assert has_element?(c.view, "[data-desk-publish][disabled]")
      refute has_element?(c.view, dialog)

      assert {:ok, %{title: "A new story"}} =
               Content.get_document(c.id, c.type, @dataset, c.scope)

      assert {:ok, %{title: "Edited story"}} =
               Content.get_document("drafts." <> c.id, c.type, @dataset, c.scope)
    end

    defp refresh_publish_access(c) do
      Repo.update!(Ecto.Changeset.change(c.seat, role: "contributor"))

      send(c.view.pid, {
        :document_changed,
        %{type: c.type, doc_id: c.id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
      })

      send(c.view.pid, :desk_refresh)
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

  test "P2 #17: deleting one of two duplicate-_key rows keeps tracking provenance on the subsequent held move",
       c do
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowTags

    n = System.unique_integer([:positive])
    type = "dhr_p2_dup_move_#{n}"
    doc_id = "dhr-p2-dup-move-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Dup Move #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "dup_rows",
              "title" => "Dup Rows",
              "type" => "arrayOf",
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
            }
          ]
        },
        @dataset,
        c.scope
      )

    base_rows = [
      %{"_key" => "x", "_type" => "row", "label" => "Same", "secret" => "Secret Alpha"},
      %{"_key" => "x", "_type" => "row", "label" => "Same", "secret" => "Secret Beta"},
      %{"_key" => "y", "_type" => "row", "label" => "Gamma", "secret" => "Secret Gamma"}
    ]

    {:ok, _} =
      Content.create_document(
        type,
        %{"doc_id" => doc_id, "title" => "Dup Move", "content" => %{"dup_rows" => base_rows}},
        @dataset,
        c.scope
      )

    {:ok, _} = Content.publish_document(doc_id, type, @dataset, c.scope)

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    # Held op 1: delete first duplicate `_key: "x"` row (`Alpha`), leaving unique keys `["x", "y"]`.
    # Held op 2: move surviving `"x"` (`Beta`) down past `"y"` (`Gamma`) -> `[Gamma, Beta]`.
    :sys.replace_state(view.pid, fn state ->
      s0 = state.socket
      list0 = s0.assigns.editor_form["dup_rows"]
      list1 = List.delete_at(list0, 0)
      s1 = RowTags.track_array_op(s0, ["dup_rows"], "remove_row", 0, %{}, list0)

      s1 =
        Phoenix.Component.assign(s1,
          editor_form: Map.put(s1.assigns.editor_form, "dup_rows", list1),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["dup_rows"])
        )

      list2 = [Enum.at(list1, 1), Enum.at(list1, 0)]
      s2 = RowTags.track_array_op(s1, ["dup_rows"], "move_down", 0, %{}, list1)

      s2 =
        Phoenix.Component.assign(s2,
          editor_form: Map.put(s2.assigns.editor_form, "dup_rows", list2)
        )

      %{state | socket: s2}
    end)

    after_ops = :sys.get_state(view.pid).socket.assigns
    assert after_ops.desk_row_tags.local_base_indices[["dup_rows"]] == [2, 1]

    # Demote and re-promote: Beta must stay in second position with `Secret Beta`, never `Secret Alpha`.
    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil

    assert restored.editor_form["dup_rows"] == [
             %{"_key" => "y", "_type" => "row", "label" => "Gamma", "secret" => "Secret Gamma"},
             %{"_key" => "x", "_type" => "row", "label" => "Same", "secret" => "Secret Beta"}
           ]
  end

  test "P2 #18: remote reorder advancing editor_store_doc rebases RowTags so held move preserves each row's private value on promotion",
       c do
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowTags

    n = System.unique_integer([:positive])
    type = "dhr_p2_store_base_#{n}"
    doc_id = "dhr-p2-store-base-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Store Base #{n}",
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

    row_a = %{"public" => "A", "secret" => "Secret A"}
    row_b = %{"public" => "B", "secret" => "Secret B"}
    row_c = %{"public" => "C", "secret" => "Secret C"}

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Store Base",
          "content" => %{"order_rows" => [row_a, row_b, row_c]}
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
          "title" => "Store Base",
          "content" => %{"order_rows" => [row_a, row_b, row_c]}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    initial = :sys.get_state(view.pid).socket.assigns
    rev1_doc = initial.editor_doc

    # Remote session reorders stored draft `[A, B, C]` -> `[B, C, A]`.
    {:ok, rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Store Base",
          "content" => %{"order_rows" => [row_b, row_c, row_a]}
        },
        @dataset,
        c.scope
      )

    other_sender = spawn(fn -> :ok end)

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev2_doc,
        rev: rev2_doc.rev,
        event_id: (Map.get(rev1_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    _ = render(view)
    after_remote = :sys.get_state(view.pid).socket.assigns
    assert after_remote.editor_form["order_rows"] == [row_b, row_c, row_a]
    assert after_remote.editor_store_doc.rev == rev2_doc.rev
    assert after_remote.editor_doc.rev == rev1_doc.rev

    # Local held move `[B, C, A]` -> `[C, B, A]` (move_up idx 1).
    :sys.replace_state(view.pid, fn state ->
      s0 = state.socket
      current = s0.assigns.editor_form["order_rows"]
      moved = [Enum.at(current, 1), Enum.at(current, 0), Enum.at(current, 2)]
      s1 = RowTags.track_array_op(s0, ["order_rows"], "move_up", 1, %{}, current)

      s1 =
        Phoenix.Component.assign(s1,
          editor_form: Map.put(s1.assigns.editor_form, "order_rows", moved),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["order_rows"])
        )

      %{state | socket: s1}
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

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil

    # Every row keeps its own private value in `[C, B, A]` order.
    assert restored.editor_form["order_rows"] == [row_c, row_b, row_a]
  end

  test "P2 #19: remote insertion duplicating a unique parent _key preserves pending child reorder of identically-projected rows",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_dup_parent_#{n}"
    doc_id = "dhr-p2-dup-parent-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Dup Parent #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "groups",
              "title" => "Groups",
              "type" => "arrayOf",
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
                            %{"name" => "public", "type" => "string"},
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

    entry_one = %{"public" => "Same", "secret" => "Secret One"}
    entry_two = %{"public" => "Same", "secret" => "Secret Two"}

    base_group = %{
      "_key" => "g1",
      "_type" => "group",
      "name" => "Group 1",
      "entries" => [entry_one, entry_two]
    }

    {:ok, _} =
      Content.create_document(
        type,
        %{"doc_id" => doc_id, "title" => "Dup Parent", "content" => %{"groups" => [base_group]}},
        @dataset,
        c.scope
      )

    {:ok, _} = Content.publish_document(doc_id, type, @dataset, c.scope)

    {:ok, _} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Dup Parent",
          "content" => %{"groups" => [base_group]}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    # Pending local reorder inside `groups[0].entries`: `[entry_one, entry_two]` -> `[entry_two, entry_one]`.
    :sys.replace_state(view.pid, fn state ->
      reordered_group = Map.put(base_group, "entries", [entry_two, entry_one])

      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: Map.put(state.socket.assigns.editor_form, "groups", [reordered_group]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["groups"])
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

    # Remote writer inserts a duplicate `_key: "g1"` group, switching promotion merge to positional.
    dup_group = %{
      "_key" => "g1",
      "_type" => "group",
      "name" => "Remote Dup Group",
      "entries" => [%{"public" => "Other", "secret" => "Secret Dup"}]
    }

    {:ok, stored_draft} =
      Content.get_document(Content.draft_id(doc_id), type, @dataset, c.scope)

    stored_draft
    |> Ecto.Changeset.change(content: %{"groups" => [dup_group, base_group]})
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

    assert restored.editor_form["groups"] == [
             dup_group,
             %{
               "_key" => "g1",
               "_type" => "group",
               "name" => "Group 1",
               "entries" => [entry_two, entry_one]
             }
           ]
  end

  test "P2 #20: positional merge preserves remote insertion X when its next anchor A was deleted locally and survivors were reordered" do
    alias BarkparkWeb.Studio.Desk.ViewerRestore.PositionalMerge

    a = %{"public" => "A", "secret" => "Secret A"}
    b = %{"public" => "B", "secret" => "Secret B"}
    c_row = %{"public" => "C", "secret" => "Secret C"}
    x = %{"public" => "X", "secret" => "Secret X"}
    y = %{"public" => "Y", "secret" => "Secret Y"}

    clamp = &Map.delete(&1, "secret")

    # base [A, B, C], local [C, B], remote [X, A, B, C] -> X must be preserved once!
    merged =
      PositionalMerge.merge(
        [x, a, b, c_row],
        Enum.map([x, a, b, c_row], clamp),
        Enum.map([c_row, b], clamp),
        Enum.map([a, b, c_row], clamp),
        ["rows"],
        nil
      )

    assert length(merged) == 3
    assert x in merged
    assert b in merged
    assert c_row in merged
    refute a in merged

    # Multiple insertions before deleted anchor A and insertion before deleted anchor at end.
    merged_multi =
      PositionalMerge.merge(
        [x, y, a, b, c_row],
        Enum.map([x, y, a, b, c_row], clamp),
        Enum.map([c_row, b], clamp),
        Enum.map([a, b, c_row], clamp),
        ["rows"],
        nil
      )

    assert Enum.count(merged_multi, &(&1 == x)) == 1
    assert Enum.count(merged_multi, &(&1 == y)) == 1
    refute a in merged_multi

    merged_tail =
      PositionalMerge.merge(
        [b, c_row, x, a],
        Enum.map([b, c_row, x, a], clamp),
        Enum.map([c_row, b], clamp),
        Enum.map([a, b, c_row], clamp),
        ["rows"],
        nil
      )

    assert merged_tail == [c_row, b, x]
  end

  test "P2 #21: duplicating the last keyless row is preserved on promotion even when the copy equals the original",
       c do
    alias BarkparkWeb.Studio.Desk.ViewerRestore.PositionalMerge
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowTags

    # Direct PositionalMerge check with `:new` provenance on the duplicated last row.
    a = %{"label" => "Alpha"}
    b = %{"label" => "Beta"}

    row_tags = %{
      salt: :crypto.strong_rand_bytes(32),
      base_tags: %{["items"] => [nil, nil]},
      local_base_indices: %{["items"] => [0, 1, :new]}
    }

    assert PositionalMerge.merge([a, b], [a, b], [a, b, b], [a, b], ["items"], row_tags) == [
             a,
             b,
             b
           ]

    # Full LiveView demote -> promote check with held `duplicate_row` on the last keyless row.
    n = System.unique_integer([:positive])
    type = "dhr_p2_dup_last_#{n}"
    doc_id = "dhr-p2-dup-last-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Dup Last #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "items",
              "title" => "Items",
              "type" => "array",
              "of" => [
                %{
                  "type" => "object",
                  "fields" => [%{"name" => "label", "type" => "string"}]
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
        %{"doc_id" => doc_id, "title" => "Dup Last", "content" => %{"items" => [a, b]}},
        @dataset,
        c.scope
      )

    {:ok, _} = Content.publish_document(doc_id, type, @dataset, c.scope)

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    :sys.replace_state(view.pid, fn state ->
      s0 = state.socket
      current = s0.assigns.editor_form["items"]
      s1 = RowTags.track_array_op(s0, ["items"], "duplicate_row", 1, %{}, current)

      s1 =
        Phoenix.Component.assign(s1,
          editor_form: Map.put(s1.assigns.editor_form, "items", current ++ [b]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["items"])
        )

      %{state | socket: s1}
    end)

    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil
    assert restored.editor_form["items"] == [a, b, b]
  end

  test "P2 #22: writer-era pane title announcement queued across demotion is discarded instead of overwriting restricted title cache",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_pane_title_#{n}"
    doc_a = "dhr-p2-pt-a-#{n}"
    doc_b = "dhr-p2-pt-b-#{n}"
    secret_title = "SECRET_PANE_TITLE_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Pane Title #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string", "private" => true}
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.create_document(
        type,
        %{"doc_id" => doc_a, "title" => secret_title},
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.create_document(
        type,
        %{"doc_id" => doc_b, "title" => "Second Secret #{n}"},
        @dataset,
        c.scope
      )

    # Open doc_a as a read-only pane before doc_b (the active editor).
    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_a};#{doc_b},type=#{type}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)
    render_async(view, 5_000)

    before_assigns = :sys.get_state(view.pid).socket.assigns
    doc_a_view = Enum.find(before_assigns.desk_panes, &(&1.pane[:id] == doc_a))
    assert doc_a_view != nil
    assert before_assigns.titles[doc_a_view.id] == secret_title

    # Demote and refresh so restricted viewer drops writer-era titles.
    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_a, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    render_async(view, 5_000)
    _ = render(view)

    demoted_assigns = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = viewer = demoted_assigns.desk_viewer
    refute demoted_assigns.titles[doc_a_view.id] == secret_title

    # Simulate a writer-era announcement arriving in the mailbox after demotion
    # (both viewer-tagged `nil` and legacy viewerless 3-tuple).
    send(view.pid, {:desk_pane_title, doc_a_view.id, secret_title, nil})
    send(view.pid, {:desk_pane_title, doc_a_view.id, secret_title})
    _ = render(view)

    after_stale = :sys.get_state(view.pid).socket.assigns
    refute after_stale.titles[doc_a_view.id] == secret_title
    refute after_stale.page_title == secret_title
    refute view |> element(~s([id="#{doc_a_view.id}"])) |> render() =~ secret_title

    # Positive control: announcement carrying the matching restricted viewer IS accepted.
    send(view.pid, {:desk_pane_title, doc_a_view.id, doc_a, viewer})
    _ = render(view)
    assert :sys.get_state(view.pid).socket.assigns.titles[doc_a_view.id] == doc_a
  end

  test "P2 #23: demotion with failing reference lookup fails closed and never renders writer-era reference titles",
       c do
    alias BarkparkWeb.Studio.Plugins.Adapter

    n = System.unique_integer([:positive])
    target_type = "dhr_p2_reftgt_#{n}"
    host_type = "dhr_p2_refhost_#{n}"
    target_id = "dhr-p2-tgt-#{n}"
    host_id = "dhr-p2-host-#{n}"
    secret_ref_title = "SECRET_REF_TARGET_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => target_type,
          "title" => "Ref Target #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string", "private" => true}
          ]
        },
        @dataset,
        c.scope
      )

    links_field = %{
      "name" => "links",
      "title" => "Links",
      "type" => "arrayOf",
      "of" => [
        %{
          "type" => "object",
          "name" => "link",
          "preview" => %{"title" => "label", "subtitle" => "target"},
          "fields" => [
            %{"name" => "label", "title" => "Label", "type" => "string"},
            %{
              "name" => "target",
              "title" => "Target",
              "type" => "reference",
              "to" => [%{"type" => target_type}]
            }
          ]
        }
      ]
    }

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => host_type,
          "title" => "Ref Host #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "lead",
              "title" => "Lead",
              "type" => "reference",
              "to" => [%{"type" => target_type}]
            },
            links_field
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.create_document(
        target_type,
        %{"doc_id" => target_id, "title" => secret_ref_title},
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.create_document(
        host_type,
        %{
          "doc_id" => host_id,
          "title" => "Host Doc",
          "content" => %{
            "lead" => %{"_ref" => target_id},
            "links" => [
              %{
                "_key" => "l1",
                "_type" => "link",
                "label" => "Item 1",
                "target" => %{"_ref" => target_id}
              }
            ]
          }
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{host_type};#{host_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    # CONTROL: writer sees the restricted reference target title in both caches and HTML.
    writer_socket = :sys.get_state(view.pid).socket
    assert Enum.any?(writer_socket.assigns.active_refs, &(&1.title == secret_ref_title))
    assert writer_socket.assigns.desk_item_refs[target_id] == secret_ref_title
    assert render(view) =~ secret_ref_title

    # 1. Adapter fails closed if rendered with restricted `desk_viewer` and stale writer-era `desk_item_refs`.
    restricted_viewer = %CallerContext{is_admin: false, user_id: c.user.id}

    stale_assigns =
      writer_socket.assigns
      |> Map.put(:desk_viewer, restricted_viewer)
      |> Map.put(:desk_item_ref_viewer, nil)

    adapter_html =
      Phoenix.LiveViewTest.rendered_to_string(Adapter.render(stale_assigns, links_field))

    refute adapter_html =~ secret_ref_title

    # 2. Demotion succeeds while reference lookup raises Ecto.QueryError: must fail closed!
    err_repo = start_query_error_repo!()

    demoted_socket =
      on_repo(err_repo, fn ->
        LiveRefresh.sync_viewer_with_refs(writer_socket, restricted_viewer)
      end)

    assert demoted_socket.assigns.desk_viewer == restricted_viewer
    assert demoted_socket.assigns.active_refs == []
    assert demoted_socket.assigns.desk_item_refs == %{}
    assert demoted_socket.assigns.viewer_recheck_pending == true
  end

  test "P2 #24: failing history reload during promotion clears desk_history to nil so the next refresh reloads unredacted Review changes",
       c do
    alias BarkparkWeb.Studio.Desk.ViewerRestore

    n = System.unique_integer([:positive])
    type = "dhr_p2_hist_fail_#{n}"
    doc_id = "dhr-p2-hist-fail-#{n}"
    secret_v1 = "HIST_FAIL_SECRET_V1_#{n}"
    secret_v2 = "HIST_FAIL_SECRET_V2_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "History Fail #{n}",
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

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id},inspect=review")

    assert eventually(fn ->
             assigns = :sys.get_state(view.pid).socket.assigns
             is_map(assigns[:desk_history]) and is_map(assigns[:desk_review])
           end)

    # Demote so `desk_history` holds clamped/redacted revisions.
    demote!(c)
    render_hook(view, "desk-doc-copy", %{})
    assert_push_event(view, "desk:doc-copied", _copied)

    demoted_socket = :sys.get_state(view.pid).socket
    assert %CallerContext{is_admin: false} = previous_viewer = demoted_socket.assigns.desk_viewer
    assert is_map(demoted_socket.assigns.desk_history)
    refute inspect(demoted_socket.assigns.desk_history.revisions) =~ secret_v2

    # Promote seat, then run `ViewerRestore.restore` while ONLY `revisions` queries raise Postgrex.Error.
    promote!(c)

    _ =
      Repo.transaction(fn ->
        Repo.query!("CREATE TEMP TABLE revisions (bogus integer) ON COMMIT DROP")
        Repo.query!("SET LOCAL search_path TO pg_temp, public")
        res = ViewerRestore.restore(demoted_socket, previous_viewer)
        send(self(), {:restore_res, res})
        Repo.rollback(:done)
      end)

    assert_received {:restore_res, {:ok, promoted_after_hist_fail}}
    assert promoted_after_hist_fail.assigns.desk_viewer == nil
    # Must clear `desk_history` to nil (unloaded) instead of retaining stale redacted history.
    assert promoted_after_hist_fail.assigns.desk_history == nil

    # Install that post-promotion state into the LiveView and fire a normal `:desk_refresh` tick:
    # fresh history and unredacted Review changes must reload cleanly.
    :sys.replace_state(view.pid, fn state ->
      %{state | socket: promoted_after_hist_fail}
    end)

    send(view.pid, :desk_refresh)
    recovered_html = render(view)

    recovered = :sys.get_state(view.pid).socket.assigns
    assert is_map(recovered.desk_history)
    assert inspect(recovered.desk_history.revisions) =~ secret_v2
    assert recovered_html =~ secret_v1
    assert recovered_html =~ secret_v2
  end

  test "P2 #25: live remote :doc_updated duplicating parent _key ahead of original while demoted preserves held child reorder on promotion",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_live_dup_parent_#{n}"
    doc_id = "dhr-p2-live-dup-parent-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Live Dup Parent #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "groups",
              "title" => "Groups",
              "type" => "arrayOf",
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
                            %{"name" => "public", "type" => "string"},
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

    entry_one = %{"public" => "Same", "secret" => "Secret One"}
    entry_two = %{"public" => "Same", "secret" => "Secret Two"}

    base_group = %{
      "_key" => "g1",
      "_type" => "group",
      "name" => "Group 1",
      "entries" => [entry_one, entry_two]
    }

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Live Dup Parent",
          "content" => %{"groups" => [base_group]}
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
          "title" => "Live Dup Parent",
          "content" => %{"groups" => [base_group]}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    initial_doc = :sys.get_state(view.pid).socket.assigns.editor_doc

    # Pending local child reorder inside `groups[0].entries`: `[entry_one, entry_two]` -> `[entry_two, entry_one]`.
    :sys.replace_state(view.pid, fn state ->
      reordered_group = Map.put(base_group, "entries", [entry_two, entry_one])

      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: Map.put(state.socket.assigns.editor_form, "groups", [reordered_group]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["groups"])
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

    # While demoted, a remote writer inserts a duplicate `_key: "g1"` parent AHEAD of `base_group`
    # and a live `:doc_updated` frame arrives.
    dup_group = %{
      "_key" => "g1",
      "_type" => "group",
      "name" => "Remote Dup Group",
      "entries" => [%{"public" => "Other", "secret" => "Secret Dup"}]
    }

    {:ok, rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Live Dup Parent",
          "content" => %{"groups" => [dup_group, base_group]}
        },
        @dataset,
        c.scope
      )

    other_sender = spawn(fn -> :ok end)

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev2_doc,
        rev: rev2_doc.rev,
        event_id: (Map.get(initial_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    _ = render(view)
    after_remote = :sys.get_state(view.pid).socket.assigns
    assert is_map(after_remote.desk_row_tags)

    assert after_remote.desk_row_tags.local_base_indices[["groups", {:idx, 1}, "entries"]] == [
             1,
             0
           ]

    refute inspect(after_remote.desk_row_tags) =~ "Secret"

    # Also test a second live `:doc_updated` inserting a visibly-identical duplicate ahead of both.
    same_visible_dup = %{
      "_key" => "g1",
      "_type" => "group",
      "name" => "Group 1",
      "entries" => [
        %{"public" => "Same", "secret" => "Dup Visible Secret A"},
        %{"public" => "Same", "secret" => "Dup Visible Secret B"}
      ]
    }

    {:ok, rev3_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Live Dup Parent",
          "content" => %{"groups" => [same_visible_dup, dup_group, base_group]}
        },
        @dataset,
        c.scope
      )

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev3_doc,
        rev: rev3_doc.rev,
        event_id: (Map.get(initial_doc, :event_id) || 0) + 20,
        project_id: c.scope[:project_id]
      }
    })

    _ = render(view)
    after_remote2 = :sys.get_state(view.pid).socket.assigns
    assert is_map(after_remote2.desk_row_tags)

    assert after_remote2.desk_row_tags.local_base_indices[["groups", {:idx, 2}, "entries"]] == [
             1,
             0
           ]

    refute inspect(after_remote2.desk_row_tags) =~ "Secret"

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil

    # Both remote-inserted duplicate parents survive AND the original parent's held child reorder is preserved.
    assert restored.editor_form["groups"] == [
             same_visible_dup,
             dup_group,
             %{
               "_key" => "g1",
               "_type" => "group",
               "name" => "Group 1",
               "entries" => [entry_two, entry_one]
             }
           ]
  end

  test "P2 #26: demotion with failing reference lookup pushes reset desk:ref-targets on both refresh and same-editor patch paths",
       c do
    n = System.unique_integer([:positive])
    target_type = "dhr_p2_refreset_tgt_#{n}"
    host_type = "dhr_p2_refreset_host_#{n}"
    target_id = "dhr-p2-rr-tgt-#{n}"
    host_id = "dhr-p2-rr-host-#{n}"
    secret_ref_title = "SECRET_REF_RESET_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => target_type,
          "title" => "Ref Reset Target #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string", "private" => true}
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => host_type,
          "title" => "Ref Reset Host #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "lead",
              "title" => "Lead",
              "type" => "reference",
              "to" => [%{"type" => target_type}]
            }
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.create_document(
        target_type,
        %{"doc_id" => target_id, "title" => secret_ref_title},
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.create_document(
        host_type,
        %{
          "doc_id" => host_id,
          "title" => "Public Host Doc",
          "content" => %{"lead" => %{"_ref" => target_id}}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{host_type};#{host_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    writer_socket = :sys.get_state(view.pid).socket
    assert Enum.any?(writer_socket.assigns.active_refs, &(&1.title == secret_ref_title))
    before_gen = writer_socket.assigns.editor_form_gen

    restricted_viewer = %CallerContext{is_admin: false, user_id: c.user.id}
    err_repo = start_query_error_repo!()

    # 1. `LiveRefresh.sync_viewer_with_refs` during ref lookup outage: host doc has no private fields,
    # so `editor_form_gen` stays unchanged (picker remains mounted) and the pushed `desk:ref-targets`
    # event carries `refs: [], reset: true` to clear the mounted picker's rendered title.
    demoted_socket =
      on_repo(err_repo, fn ->
        LiveRefresh.sync_viewer_with_refs(writer_socket, restricted_viewer)
      end)

    assert demoted_socket.assigns.desk_viewer == restricted_viewer
    assert demoted_socket.assigns.editor_form_gen == before_gen
    assert demoted_socket.assigns.active_refs == []
    assert demoted_socket.assigns.viewer_recheck_pending == true

    push_events = get_in(demoted_socket.private, [:live_temp, :push_events]) || []

    assert Enum.any?(push_events, fn
             ["desk:ref-targets", %{refs: [], reset: true}] -> true
             _ -> false
           end)

    # 2. Same-editor `EditorHost.follow` path under demoted viewer when ref lookup raises:
    # must fail closed without crashing and push the same reset payload.
    clamped_only =
      writer_socket
      |> Phoenix.Component.assign(:desk_viewer, restricted_viewer)
      |> EditorHost.clamp_for_viewer(restricted_viewer)

    followed_socket =
      on_repo(err_repo, fn ->
        EditorHost.follow(clamped_only, clamped_only.assigns.chain, @dataset)
      end)

    assert followed_socket.assigns.active_refs == []
    assert followed_socket.assigns.viewer_recheck_pending == true

    follow_events = get_in(followed_socket.private, [:live_temp, :push_events]) || []

    assert Enum.any?(follow_events, fn
             ["desk:ref-targets", %{refs: [], reset: true}] -> true
             _ -> false
           end)
  end

  test "P2 #27: DeskLive.handle_params URL patch completes promotion when history read fails and recovers on next :desk_refresh",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_patch_hist_fail_#{n}"
    doc_id = "dhr-p2-patch-hist-fail-#{n}"
    secret_v1 = "PATCH_HIST_SECRET_V1_#{n}"
    secret_v2 = "PATCH_HIST_SECRET_V2_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Patch History Fail #{n}",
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

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id},inspect=review")

    assert eventually(fn ->
             assigns = :sys.get_state(view.pid).socket.assigns
             is_map(assigns[:desk_history]) and is_map(assigns[:desk_review])
           end)

    # Demote so `desk_history` holds clamped/redacted revisions.
    demote!(c)
    render_hook(view, "desk-doc-copy", %{})
    assert_push_event(view, "desk:doc-copied", _copied)

    demoted_socket = :sys.get_state(view.pid).socket
    assert %CallerContext{is_admin: false} = demoted_socket.assigns.desk_viewer
    assert is_map(demoted_socket.assigns.desk_history)
    refute inspect(demoted_socket.assigns.desk_history.revisions) =~ secret_v2

    # Promote seat, then invoke same-editor `DeskLive.handle_params/3` while ONLY `revisions` queries raise Postgrex.Error.
    promote!(c)

    patch_params = %{
      "dataset" => @dataset,
      "panes" => ["#{type};#{doc_id},inspect=review"]
    }

    patch_uri = "http://localhost#{c.base}/#{type};#{doc_id},inspect=review"

    _ =
      Repo.transaction(fn ->
        Repo.query!("CREATE TEMP TABLE revisions (bogus integer) ON COMMIT DROP")
        Repo.query!("SET LOCAL search_path TO pg_temp, public")
        res = BarkparkWeb.Studio.DeskLive.handle_params(patch_params, patch_uri, demoted_socket)
        send(self(), {:patch_res, res})
        Repo.rollback(:done)
      end)

    assert_received {:patch_res, {:noreply, promoted_after_patch}}
    assert promoted_after_patch.assigns.desk_viewer == nil
    assert promoted_after_patch.assigns.desk_history == nil
    assert promoted_after_patch.assigns.editor_doc.content["secret_note"] == secret_v2

    # Install promoted socket state and fire `:desk_refresh`: history & unredacted Review changes reload cleanly.
    :sys.replace_state(view.pid, fn state ->
      %{state | socket: promoted_after_patch}
    end)

    send(view.pid, :desk_refresh)
    recovered_html = render(view)

    recovered = :sys.get_state(view.pid).socket.assigns
    assert is_map(recovered.desk_history)
    assert inspect(recovered.desk_history.revisions) =~ secret_v2
    assert recovered_html =~ secret_v1
    assert recovered_html =~ secret_v2
  end

  test "P2 #28: live :doc_updated inserting identically-visible duplicate parent ahead of locally-renamed parent with held child reorder preserves both parents and all private values on promotion",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_dup_parent_rename_#{n}"
    doc_id = "dhr-p2-dup-parent-rename-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Dup Parent Rename #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "groups",
              "title" => "Groups",
              "type" => "arrayOf",
              "of" => [
                %{
                  "type" => "object",
                  "name" => "group",
                  "fields" => [
                    %{"name" => "name", "type" => "string"},
                    %{"name" => "secret_parent", "type" => "string", "private" => true},
                    %{
                      "name" => "entries",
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
                }
              ]
            }
          ]
        },
        @dataset,
        c.scope
      )

    entry_one = %{"public" => "Same", "secret" => "Secret One"}
    entry_two = %{"public" => "Same", "secret" => "Secret Two"}

    base_group = %{
      "_key" => "g1",
      "_type" => "group",
      "name" => "Group 1",
      "secret_parent" => "Parent Secret Orig",
      "entries" => [entry_one, entry_two]
    }

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Dup Parent Rename",
          "content" => %{"groups" => [base_group]}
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
          "title" => "Dup Parent Rename",
          "content" => %{"groups" => [base_group]}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    initial_doc = :sys.get_state(view.pid).socket.assigns.editor_doc

    # Hold BOTH a readable parent rename AND a child reorder before demotion.
    :sys.replace_state(view.pid, fn state ->
      edited_group =
        base_group
        |> Map.put("name", "Group 1 Renamed")
        |> Map.put("entries", [entry_two, entry_one])

      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: Map.put(state.socket.assigns.editor_form, "groups", [edited_group]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["groups"])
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

    # Deliver ONE live `:doc_updated` frame inserting a duplicate `_key: "g1"` parent
    # with IDENTICAL visible fields ahead of the original.
    dup_group = %{
      "_key" => "g1",
      "_type" => "group",
      "name" => "Group 1",
      "secret_parent" => "Parent Secret Dup",
      "entries" => [
        %{"public" => "Same", "secret" => "Dup Child A"},
        %{"public" => "Same", "secret" => "Dup Child B"}
      ]
    }

    {:ok, rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Dup Parent Rename",
          "content" => %{"groups" => [dup_group, base_group]}
        },
        @dataset,
        c.scope
      )

    other_sender = spawn(fn -> :ok end)

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev2_doc,
        rev: rev2_doc.rev,
        event_id: (Map.get(initial_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    _ = render(view)
    after_remote = :sys.get_state(view.pid).socket.assigns
    assert is_map(after_remote.desk_row_tags)
    assert after_remote.desk_row_tags.local_base_indices[["groups"]] == [1]

    assert after_remote.desk_row_tags.local_base_indices[["groups", {:idx, 1}, "entries"]] == [
             1,
             0
           ]

    refute inspect(after_remote.desk_row_tags) =~ "Secret"

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil

    assert restored.editor_form["groups"] == [
             dup_group,
             %{
               "_key" => "g1",
               "_type" => "group",
               "name" => "Group 1 Renamed",
               "secret_parent" => "Parent Secret Orig",
               "entries" => [entry_two, entry_one]
             }
           ]
  end

  test "P2 #28b: sequential :doc_updated duplicate-parent insertions with multiple locally-reordered parents preserve all parents and private values on promotion",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_multi_dup_parent_#{n}"
    doc_id = "dhr-p2-multi-dup-parent-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Multi Dup Parent #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "groups",
              "title" => "Groups",
              "type" => "arrayOf",
              "of" => [
                %{
                  "type" => "object",
                  "name" => "group",
                  "fields" => [
                    %{"name" => "name", "type" => "string"},
                    %{"name" => "secret_parent", "type" => "string", "private" => true},
                    %{
                      "name" => "entries",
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
                }
              ]
            }
          ]
        },
        @dataset,
        c.scope
      )

    entry_one = %{"public" => "Same", "secret" => "Secret One"}
    entry_two = %{"public" => "Same", "secret" => "Secret Two"}

    g1 = %{
      "_key" => "g1",
      "_type" => "group",
      "name" => "Group 1",
      "secret_parent" => "Parent Secret G1",
      "entries" => [entry_one, entry_two]
    }

    g2 = %{
      "_key" => "g2",
      "_type" => "group",
      "name" => "Group 2",
      "secret_parent" => "Parent Secret G2",
      "entries" => [%{"public" => "Keep", "secret" => "Secret G2 Child"}]
    }

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Multi Dup Parent",
          "content" => %{"groups" => [g1, g2]}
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
          "title" => "Multi Dup Parent",
          "content" => %{"groups" => [g1, g2]}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    initial_doc = :sys.get_state(view.pid).socket.assigns.editor_doc

    # Local edits: rename g1, reorder g1.entries, AND reorder parents [g1, g2] -> [g2, g1_edited].
    :sys.replace_state(view.pid, fn state ->
      g1_edited =
        g1
        |> Map.put("name", "Group 1 Renamed")
        |> Map.put("entries", [entry_two, entry_one])

      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: Map.put(state.socket.assigns.editor_form, "groups", [g2, g1_edited]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["groups"])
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

    other_sender = spawn(fn -> :ok end)

    dup_a = %{
      "_key" => "g1",
      "_type" => "group",
      "name" => "Group 1",
      "secret_parent" => "Parent Secret Dup A",
      "entries" => [
        %{"public" => "Same", "secret" => "Dup A Child 1"},
        %{"public" => "Same", "secret" => "Dup A Child 2"}
      ]
    }

    {:ok, rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Multi Dup Parent",
          "content" => %{"groups" => [dup_a, g1, g2]}
        },
        @dataset,
        c.scope
      )

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev2_doc,
        rev: rev2_doc.rev,
        event_id: (Map.get(initial_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    _ = render(view)
    after_f1 = :sys.get_state(view.pid).socket.assigns
    assert after_f1.desk_row_tags.local_base_indices[["groups"]] == [2, 1]
    assert after_f1.desk_row_tags.local_base_indices[["groups", {:idx, 1}, "entries"]] == [1, 0]
    refute inspect(after_f1.desk_row_tags) =~ "Secret"

    dup_b = %{
      "_key" => "g1",
      "_type" => "group",
      "name" => "Group 1",
      "secret_parent" => "Parent Secret Dup B",
      "entries" => [
        %{"public" => "Same", "secret" => "Dup B Child 1"},
        %{"public" => "Same", "secret" => "Dup B Child 2"}
      ]
    }

    {:ok, rev3_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Multi Dup Parent",
          "content" => %{"groups" => [dup_b, dup_a, g1, g2]}
        },
        @dataset,
        c.scope
      )

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev3_doc,
        rev: rev3_doc.rev,
        event_id: (Map.get(initial_doc, :event_id) || 0) + 20,
        project_id: c.scope[:project_id]
      }
    })

    _ = render(view)
    after_f2 = :sys.get_state(view.pid).socket.assigns
    assert after_f2.desk_row_tags.local_base_indices[["groups"]] == [3, 2]
    assert after_f2.desk_row_tags.local_base_indices[["groups", {:idx, 2}, "entries"]] == [1, 0]
    refute inspect(after_f2.desk_row_tags) =~ "Secret"

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil

    assert restored.editor_form["groups"] == [
             g2,
             dup_b,
             dup_a,
             %{
               "_key" => "g1",
               "_type" => "group",
               "name" => "Group 1 Renamed",
               "secret_parent" => "Parent Secret G1",
               "entries" => [entry_two, entry_one]
             }
           ]
  end

  test "P2 #29a: live :doc_updated exact duplicate_row on unkeyed parent with held rename and child reorder preserves both rows and all private values on promotion",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_unkeyed_exact_dup_#{n}"
    doc_id = "dhr-p2-unkeyed-exact-dup-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Unkeyed Exact Dup #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "groups",
              "title" => "Groups",
              "type" => "array",
              "of" => [
                %{
                  "type" => "object",
                  "fields" => [
                    %{"name" => "name", "type" => "string"},
                    %{"name" => "secret_parent", "type" => "string", "private" => true},
                    %{
                      "name" => "entries",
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
                }
              ]
            }
          ]
        },
        @dataset,
        c.scope
      )

    entry_one = %{"public" => "Same", "secret" => "Secret One"}
    entry_two = %{"public" => "Same", "secret" => "Secret Two"}

    base_group = %{
      "name" => "Group 1",
      "secret_parent" => "Parent Secret Orig",
      "entries" => [entry_one, entry_two]
    }

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Unkeyed Exact Dup",
          "content" => %{"groups" => [base_group]}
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
          "title" => "Unkeyed Exact Dup",
          "content" => %{"groups" => [base_group]}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    initial_doc = :sys.get_state(view.pid).socket.assigns.editor_doc

    :sys.replace_state(view.pid, fn state ->
      edited_group =
        base_group
        |> Map.put("name", "Group 1 Renamed")
        |> Map.put("entries", [entry_two, entry_one])

      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: Map.put(state.socket.assigns.editor_form, "groups", [edited_group]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["groups"])
        )

      %{state | socket: socket}
    end)

    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    demoted_html = render(view)

    demoted = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = demoted.desk_viewer
    refute inspect(demoted[:desk_row_tags]) =~ "Secret"
    refute inspect(demoted[:editor_form]) =~ "Secret"
    refute demoted_html =~ "Secret"

    {:ok, rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Unkeyed Exact Dup",
          "content" => %{"groups" => [base_group, base_group]}
        },
        @dataset,
        c.scope
      )

    other_sender = spawn(fn -> :ok end)

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev2_doc,
        rev: rev2_doc.rev,
        event_id: (Map.get(initial_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    remote_html = render(view)
    after_remote = :sys.get_state(view.pid).socket.assigns
    assert is_map(after_remote.desk_row_tags)
    assert after_remote.desk_row_tags.local_base_indices[["groups"]] == [0]
    assert after_remote.desk_row_tags.remote_base_indices[["groups"]] == MapSet.new([1])

    assert after_remote.desk_row_tags.local_base_indices[["groups", {:idx, 0}, "entries"]] == [
             1,
             0
           ]

    refute inspect(after_remote.desk_row_tags) =~ "Secret"
    refute inspect(after_remote.editor_form) =~ "Secret"
    refute remote_html =~ "Secret"

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil

    assert restored.editor_form["groups"] == [
             %{
               "name" => "Group 1 Renamed",
               "secret_parent" => "Parent Secret Orig",
               "entries" => [entry_two, entry_one]
             },
             base_group
           ]

    # Defense-in-depth: even if promotion runs without row_tags on an ambiguous tie
    # between identical stored rows, it never drops unmapped stored rows or strips private values.
    alias BarkparkWeb.Studio.Desk.ViewerRestore.PositionalMerge

    clamped_base = %{
      "name" => "Group 1",
      "entries" => [%{"public" => "Same"}, %{"public" => "Same"}]
    }

    clamped_edited = %{
      "name" => "Group 1 Renamed",
      "entries" => [%{"public" => "Same"}, %{"public" => "Same"}]
    }

    safe_fallback =
      PositionalMerge.merge(
        [base_group, base_group],
        [clamped_base, clamped_base],
        [clamped_edited],
        [clamped_base, clamped_base],
        ["groups"],
        nil
      )

    assert Enum.count(safe_fallback, &(&1 == base_group)) == 2
  end

  test "P2 #29b: live :doc_updated raw-identical duplicate with same _key and held rename + child reorder preserves both rows and all private values on promotion",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_keyed_exact_dup_#{n}"
    doc_id = "dhr-p2-keyed-exact-dup-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Keyed Exact Dup #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "groups",
              "title" => "Groups",
              "type" => "arrayOf",
              "of" => [
                %{
                  "type" => "object",
                  "name" => "group",
                  "fields" => [
                    %{"name" => "name", "type" => "string"},
                    %{"name" => "secret_parent", "type" => "string", "private" => true},
                    %{
                      "name" => "entries",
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
                }
              ]
            }
          ]
        },
        @dataset,
        c.scope
      )

    entry_one = %{"public" => "Same", "secret" => "Secret One"}
    entry_two = %{"public" => "Same", "secret" => "Secret Two"}

    base_group = %{
      "_key" => "g1",
      "_type" => "group",
      "name" => "Group 1",
      "secret_parent" => "Parent Secret Orig",
      "entries" => [entry_one, entry_two]
    }

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Keyed Exact Dup",
          "content" => %{"groups" => [base_group]}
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
          "title" => "Keyed Exact Dup",
          "content" => %{"groups" => [base_group]}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    initial_doc = :sys.get_state(view.pid).socket.assigns.editor_doc

    :sys.replace_state(view.pid, fn state ->
      edited_group =
        base_group
        |> Map.put("name", "Group 1 Renamed")
        |> Map.put("entries", [entry_two, entry_one])

      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: Map.put(state.socket.assigns.editor_form, "groups", [edited_group]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["groups"])
        )

      %{state | socket: socket}
    end)

    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    demoted_html = render(view)

    demoted = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = demoted.desk_viewer
    refute inspect(demoted[:desk_row_tags]) =~ "Secret"
    refute inspect(demoted[:editor_form]) =~ "Secret"
    refute demoted_html =~ "Secret"

    {:ok, rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Keyed Exact Dup",
          "content" => %{"groups" => [base_group, base_group]}
        },
        @dataset,
        c.scope
      )

    other_sender = spawn(fn -> :ok end)

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev2_doc,
        rev: rev2_doc.rev,
        event_id: (Map.get(initial_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    remote_html = render(view)
    after_remote = :sys.get_state(view.pid).socket.assigns
    assert is_map(after_remote.desk_row_tags)
    assert after_remote.desk_row_tags.local_base_indices[["groups"]] == [0]
    assert after_remote.desk_row_tags.remote_base_indices[["groups"]] == MapSet.new([1])

    assert after_remote.desk_row_tags.local_base_indices[["groups", {:idx, 0}, "entries"]] == [
             1,
             0
           ]

    refute inspect(after_remote.desk_row_tags) =~ "Secret"
    refute inspect(after_remote.editor_form) =~ "Secret"
    refute remote_html =~ "Secret"

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil

    assert restored.editor_form["groups"] == [
             %{
               "_key" => "g1",
               "_type" => "group",
               "name" => "Group 1 Renamed",
               "secret_parent" => "Parent Secret Orig",
               "entries" => [entry_two, entry_one]
             },
             base_group
           ]
  end

  test "P2 #30a: live :doc_updated inserting duplicate _key parent while deleting a child of original preserves duplicate, rename, child reorder, and drops deleted child on promotion",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_dup_key_child_del_#{n}"
    doc_id = "dhr-p2-dup-key-child-del-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Dup Key Child Del #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "groups",
              "title" => "Groups",
              "type" => "arrayOf",
              "of" => [
                %{
                  "type" => "object",
                  "name" => "group",
                  "fields" => [
                    %{"name" => "name", "type" => "string"},
                    %{"name" => "secret_parent", "type" => "string", "private" => true},
                    %{
                      "name" => "entries",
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
                }
              ]
            }
          ]
        },
        @dataset,
        c.scope
      )

    entry_one = %{"public" => "Same", "secret" => "Secret One"}
    entry_two = %{"public" => "Same", "secret" => "Secret Two"}
    entry_three = %{"public" => "Same", "secret" => "Secret Three"}

    base_group = %{
      "_key" => "g1",
      "_type" => "group",
      "name" => "Group 1",
      "secret_parent" => "Parent Secret Orig",
      "entries" => [entry_one, entry_two, entry_three]
    }

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Dup Key Child Del",
          "content" => %{"groups" => [base_group]}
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
          "title" => "Dup Key Child Del",
          "content" => %{"groups" => [base_group]}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    initial_doc = :sys.get_state(view.pid).socket.assigns.editor_doc

    :sys.replace_state(view.pid, fn state ->
      edited_group =
        base_group
        |> Map.put("name", "Group 1 Renamed")
        |> Map.put("entries", [entry_three, entry_one, entry_two])

      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: Map.put(state.socket.assigns.editor_form, "groups", [edited_group]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["groups"])
        )

      %{state | socket: socket}
    end)

    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    demoted_html = render(view)

    demoted = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = demoted.desk_viewer
    refute inspect(demoted[:desk_row_tags]) =~ "Secret"
    refute inspect(demoted[:editor_form]) =~ "Secret"
    refute demoted_html =~ "Secret"

    # Insert an identically-visible duplicate `_key: "g1"` parent (with 3 "Same" entries)
    # ahead of the original while simultaneously deleting `entry_two` from the original.
    dup_group = %{
      "_key" => "g1",
      "_type" => "group",
      "name" => "Group 1",
      "secret_parent" => "Parent Secret Dup",
      "entries" => [
        %{"public" => "Same", "secret" => "Dup Child 1"},
        %{"public" => "Same", "secret" => "Dup Child 2"},
        %{"public" => "Same", "secret" => "Dup Child 3"}
      ]
    }

    orig_after_del = Map.put(base_group, "entries", [entry_one, entry_three])

    {:ok, rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Dup Key Child Del",
          "content" => %{"groups" => [dup_group, orig_after_del]}
        },
        @dataset,
        c.scope
      )

    other_sender = spawn(fn -> :ok end)

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev2_doc,
        rev: rev2_doc.rev,
        event_id: (Map.get(initial_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    remote_html = render(view)
    after_remote = :sys.get_state(view.pid).socket.assigns
    assert is_map(after_remote.desk_row_tags)
    assert after_remote.desk_row_tags.local_base_indices[["groups"]] == [1]
    assert after_remote.desk_row_tags.remote_base_indices[["groups"]] == MapSet.new([0])

    assert after_remote.desk_row_tags.local_base_indices[["groups", {:idx, 1}, "entries"]] == [
             1,
             0,
             :dropped
           ]

    refute inspect(after_remote.desk_row_tags) =~ "Secret"
    refute inspect(after_remote.desk_row_tags) =~ "Dup Child"
    refute inspect(after_remote.editor_form) =~ "Secret"
    refute remote_html =~ "Secret"

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil

    assert restored.editor_form["groups"] == [
             dup_group,
             %{
               "_key" => "g1",
               "_type" => "group",
               "name" => "Group 1 Renamed",
               "secret_parent" => "Parent Secret Orig",
               "entries" => [entry_three, entry_one]
             }
           ]

    # Child-subset similarity tie-break: when a duplicate shares the exact same shallow
    # own-fields (including `secret_parent`) as the original, child HMAC overlap still
    # disambiguates the original from the duplicate.
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowDigest
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowMatcher

    salt = :crypto.strong_rand_bytes(32)
    same_shallow_dup = Map.put(dup_group, "secret_parent", "Parent Secret Orig")

    old_clamped = [
      Map.drop(base_group, ["secret_parent"])
      |> Map.put("entries", List.duplicate(%{"public" => "Same"}, 3))
    ]

    new_raw = [same_shallow_dup, orig_after_del]

    new_clamped = [
      Map.drop(same_shallow_dup, ["secret_parent"])
      |> Map.put("entries", List.duplicate(%{"public" => "Same"}, 3)),
      Map.drop(orig_after_del, ["secret_parent"])
      |> Map.put("entries", List.duplicate(%{"public" => "Same"}, 2))
    ]

    tie_tags = %{
      salt: salt,
      base_tags: %{
        ["groups"] => RowDigest.tag_list([base_group], old_clamped, salt),
        ["groups", {:key, "g1"}, "entries"] =>
          RowDigest.tag_list(
            [entry_one, entry_two, entry_three],
            List.duplicate(%{"public" => "Same"}, 3),
            salt
          )
      },
      shallow_tags: %{
        ["groups"] => RowDigest.shallow_tag_list([base_group], old_clamped, salt)
      }
    }

    assert RowMatcher.map_rebased_indices(old_clamped, new_clamped, new_raw, ["groups"], tie_tags) ==
             %{0 => 1}
  end

  test "P2 #30b: live :doc_updated deleting a child of an unkeyed parent while user holds rename + child reorder keeps reorder and does not resurrect deleted child on promotion",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_unkeyed_child_del_#{n}"
    doc_id = "dhr-p2-unkeyed-child-del-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Unkeyed Child Del #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "groups",
              "title" => "Groups",
              "type" => "array",
              "of" => [
                %{
                  "type" => "object",
                  "fields" => [
                    %{"name" => "name", "type" => "string"},
                    %{"name" => "secret_parent", "type" => "string", "private" => true},
                    %{
                      "name" => "entries",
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
                }
              ]
            }
          ]
        },
        @dataset,
        c.scope
      )

    entry_one = %{"public" => "Same", "secret" => "Secret One"}
    entry_two = %{"public" => "Same", "secret" => "Secret Two"}
    entry_three = %{"public" => "Same", "secret" => "Secret Three"}

    base_group = %{
      "name" => "Group 1",
      "secret_parent" => "Parent Secret Orig",
      "entries" => [entry_one, entry_two, entry_three]
    }

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Unkeyed Child Del",
          "content" => %{"groups" => [base_group]}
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
          "title" => "Unkeyed Child Del",
          "content" => %{"groups" => [base_group]}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    initial_doc = :sys.get_state(view.pid).socket.assigns.editor_doc

    :sys.replace_state(view.pid, fn state ->
      edited_group =
        base_group
        |> Map.put("name", "Group 1 Renamed")
        |> Map.put("entries", [entry_three, entry_one, entry_two])

      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: Map.put(state.socket.assigns.editor_form, "groups", [edited_group]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["groups"])
        )

      %{state | socket: socket}
    end)

    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    demoted_html = render(view)

    demoted = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = demoted.desk_viewer
    refute inspect(demoted[:desk_row_tags]) =~ "Secret"
    refute inspect(demoted[:editor_form]) =~ "Secret"
    refute demoted_html =~ "Secret"

    orig_after_del = Map.put(base_group, "entries", [entry_one, entry_three])

    {:ok, rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Unkeyed Child Del",
          "content" => %{"groups" => [orig_after_del]}
        },
        @dataset,
        c.scope
      )

    other_sender = spawn(fn -> :ok end)

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev2_doc,
        rev: rev2_doc.rev,
        event_id: (Map.get(initial_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    remote_html = render(view)
    after_remote = :sys.get_state(view.pid).socket.assigns
    assert is_map(after_remote.desk_row_tags)
    assert after_remote.desk_row_tags.local_base_indices[["groups"]] == [0]

    assert after_remote.desk_row_tags.local_base_indices[["groups", {:idx, 0}, "entries"]] == [
             1,
             0,
             :dropped
           ]

    refute inspect(after_remote.desk_row_tags) =~ "Secret"
    refute inspect(after_remote.editor_form) =~ "Secret"
    refute remote_html =~ "Secret"

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil

    assert restored.editor_form["groups"] == [
             %{
               "name" => "Group 1 Renamed",
               "secret_parent" => "Parent Secret Orig",
               "entries" => [entry_three, entry_one]
             }
           ]
  end

  test "P2 #31a: renaming 2nd of two identical unkeyed copies locally, demoting, receiving remote 3rd copy, and promoting preserves all 3 copies and private values",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_unkeyed_dup_rename2_#{n}"
    doc_id = "dhr-p2-unkeyed-dup-rename2-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Unkeyed Dup Rename 2 #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "groups",
              "title" => "Groups",
              "type" => "array",
              "of" => [
                %{
                  "type" => "object",
                  "fields" => [
                    %{"name" => "name", "type" => "string"},
                    %{"name" => "secret_parent", "type" => "string", "private" => true},
                    %{
                      "name" => "entries",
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
                }
              ]
            }
          ]
        },
        @dataset,
        c.scope
      )

    child = %{"public" => "Child Public", "secret" => "Child Secret Value"}

    bg = %{
      "name" => "Group Copy",
      "secret_parent" => "Parent Secret Value",
      "entries" => [child]
    }

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Unkeyed Dup Rename 2",
          "content" => %{"groups" => [bg, bg]}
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
          "title" => "Unkeyed Dup Rename 2",
          "content" => %{"groups" => [bg, bg]}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    initial_doc = :sys.get_state(view.pid).socket.assigns.editor_doc
    bg_renamed = Map.put(bg, "name", "Group Copy Renamed")

    # Plain field edit on 2nd copy (no array-op).
    :sys.replace_state(view.pid, fn state ->
      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: Map.put(state.socket.assigns.editor_form, "groups", [bg, bg_renamed]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["groups"])
        )

      %{state | socket: socket}
    end)

    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    demoted_html = render(view)

    demoted = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = demoted.desk_viewer
    refute inspect(demoted[:desk_row_tags]) =~ "Secret"
    refute inspect(demoted[:editor_form]) =~ "Secret"
    refute demoted_html =~ "Secret"

    {:ok, rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Unkeyed Dup Rename 2",
          "content" => %{"groups" => [bg, bg, bg]}
        },
        @dataset,
        c.scope
      )

    other_sender = spawn(fn -> :ok end)

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev2_doc,
        rev: rev2_doc.rev,
        event_id: (Map.get(initial_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    remote_html = render(view)
    after_remote = :sys.get_state(view.pid).socket.assigns
    assert is_map(after_remote.desk_row_tags)
    refute inspect(after_remote.desk_row_tags) =~ "Secret"
    refute inspect(after_remote.editor_form) =~ "Secret"
    refute remote_html =~ "Secret"

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil
    assert restored.editor_form["groups"] == [bg, bg_renamed, bg]
  end

  test "P2 #31b: renaming 1st of two identical unkeyed copies locally, demoting, receiving remote 3rd copy, and promoting preserves all 3 copies and private values",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_unkeyed_dup_rename1_#{n}"
    doc_id = "dhr-p2-unkeyed-dup-rename1-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Unkeyed Dup Rename 1 #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "groups",
              "title" => "Groups",
              "type" => "array",
              "of" => [
                %{
                  "type" => "object",
                  "fields" => [
                    %{"name" => "name", "type" => "string"},
                    %{"name" => "secret_parent", "type" => "string", "private" => true},
                    %{
                      "name" => "entries",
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
                }
              ]
            }
          ]
        },
        @dataset,
        c.scope
      )

    child = %{"public" => "Child Public", "secret" => "Child Secret Value"}

    bg = %{
      "name" => "Group Copy",
      "secret_parent" => "Parent Secret Value",
      "entries" => [child]
    }

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Unkeyed Dup Rename 1",
          "content" => %{"groups" => [bg, bg]}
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
          "title" => "Unkeyed Dup Rename 1",
          "content" => %{"groups" => [bg, bg]}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    initial_doc = :sys.get_state(view.pid).socket.assigns.editor_doc
    bg_renamed = Map.put(bg, "name", "Group Copy Renamed")

    # Plain field edit on 1st copy (no array-op).
    :sys.replace_state(view.pid, fn state ->
      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: Map.put(state.socket.assigns.editor_form, "groups", [bg_renamed, bg]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["groups"])
        )

      %{state | socket: socket}
    end)

    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    demoted_html = render(view)

    demoted = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = demoted.desk_viewer
    refute inspect(demoted[:desk_row_tags]) =~ "Secret"
    refute inspect(demoted[:editor_form]) =~ "Secret"
    refute demoted_html =~ "Secret"

    {:ok, rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Unkeyed Dup Rename 1",
          "content" => %{"groups" => [bg, bg, bg]}
        },
        @dataset,
        c.scope
      )

    other_sender = spawn(fn -> :ok end)

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev2_doc,
        rev: rev2_doc.rev,
        event_id: (Map.get(initial_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    remote_html = render(view)
    after_remote = :sys.get_state(view.pid).socket.assigns
    assert is_map(after_remote.desk_row_tags)
    refute inspect(after_remote.desk_row_tags) =~ "Secret"
    refute inspect(after_remote.editor_form) =~ "Secret"
    refute remote_html =~ "Secret"

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil
    assert restored.editor_form["groups"] == [bg_renamed, bg, bg]
  end

  test "P2 #32: remote swap of identical-after-redaction unkeyed rows does not apply row A's held edit to row B",
       c do
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowDigest
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowMatcher
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowTags

    n = System.unique_integer([:positive])
    type = "dhr_p2_redacted_swap_#{n}"
    doc_id = "dhr-p2-redacted-swap-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Redacted Swap #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "rows",
              "title" => "Rows",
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
              "title" => "Groups",
              "type" => "array",
              "of" => [
                %{
                  "type" => "object",
                  "fields" => [
                    %{"name" => "name", "type" => "string"},
                    %{"name" => "secret_parent", "type" => "string", "private" => true},
                    %{
                      "name" => "entries",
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
                }
              ]
            }
          ]
        },
        @dataset,
        c.scope
      )

    row_a = %{"public" => "Same", "secret" => "Secret A"}
    row_b = %{"public" => "Same", "secret" => "Secret B"}
    row_a_edited = %{"public" => "Edited A", "secret" => "Secret A"}

    child_a1 = %{"public" => "Same Child", "secret" => "Child Secret A1"}
    child_a2 = %{"public" => "Same Child", "secret" => "Child Secret A2"}
    child_b1 = %{"public" => "Same Child", "secret" => "Child Secret B1"}

    group_a = %{
      "name" => "Same Group",
      "secret_parent" => "Parent Secret A",
      "entries" => [child_a1, child_a2]
    }

    group_b = %{
      "name" => "Same Group",
      "secret_parent" => "Parent Secret B",
      "entries" => [child_b1]
    }

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Redacted Swap",
          "content" => %{"rows" => [row_a, row_b], "groups" => [group_a, group_b]}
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
          "title" => "Redacted Swap",
          "content" => %{"rows" => [row_a, row_b], "groups" => [group_a, group_b]}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    initial_doc = :sys.get_state(view.pid).socket.assigns.editor_doc

    # Local writer holds an unsaved edit on row A and a child edit inside group A (no local reorder).
    group_a_edited =
      Map.put(group_a, "entries", [
        Map.put(child_a1, "public", "Edited Child A1"),
        child_a2
      ])

    :sys.replace_state(view.pid, fn state ->
      socket =
        Phoenix.Component.assign(state.socket,
          editor_form:
            state.socket.assigns.editor_form
            |> Map.put("rows", [row_a_edited, row_b])
            |> Map.put("groups", [group_a_edited, group_b]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["rows", "groups"])
        )

      %{state | socket: socket}
    end)

    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    demoted_html = render(view)

    demoted = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = demoted.desk_viewer
    refute inspect(demoted[:desk_row_tags]) =~ "Secret"
    refute inspect(demoted[:editor_form]) =~ "Secret"
    refute demoted_html =~ "Secret"

    # While demoted, another writer swaps the two identical-after-redaction rows
    # `[row_a, row_b]` -> `[row_b, row_a]` AND `[group_a, group_b]` -> `[group_b, group_a]`.
    {:ok, rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Redacted Swap",
          "content" => %{"rows" => [row_b, row_a], "groups" => [group_b, group_a]}
        },
        @dataset,
        c.scope
      )

    other_sender = spawn(fn -> :ok end)

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev2_doc,
        rev: rev2_doc.rev,
        event_id: (Map.get(initial_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    remote_html = render(view)
    after_remote = :sys.get_state(view.pid).socket.assigns
    assert is_map(after_remote.desk_row_tags)
    assert after_remote.desk_row_tags.local_base_indices[["rows"]] == [1, 0]
    assert after_remote.desk_row_tags.local_base_indices[["groups"]] == [1, 0]
    refute inspect(after_remote.desk_row_tags) =~ "Secret"
    refute inspect(after_remote.editor_form) =~ "Secret"
    refute remote_html =~ "Secret"

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil

    # Row A's held edit MUST stay on row A ("Secret A") and MUST NOT be applied to row B ("Secret B").
    restored_rows = restored.editor_form["rows"]
    assert Enum.find(restored_rows, &(&1["secret"] == "Secret A")) == row_a_edited
    assert Enum.find(restored_rows, &(&1["secret"] == "Secret B")) == row_b

    # Same for nested unkeyed parent swap: group A's child edit stays on group A, never group B.
    restored_groups = restored.editor_form["groups"]

    assert Enum.find(restored_groups, &(&1["secret_parent"] == "Parent Secret A")) ==
             group_a_edited

    assert Enum.find(restored_groups, &(&1["secret_parent"] == "Parent Secret B")) == group_b

    # Fail-closed check: when two identical-after-redaction rows cannot be matched
    # (either raw_new_base is absent OR both hidden secrets changed during a swap),
    # map_rebased_indices and rebase MUST NOT falsely pair 0 -> 0 / 1 -> 1.
    salt = :crypto.strong_rand_bytes(32)
    vis = [%{"public" => "Same"}, %{"public" => "Same"}]

    old_tags = %{
      salt: salt,
      doc_stamp: :old,
      base_tags: %{["rows"] => RowDigest.tag_list([row_a, row_b], vis, salt)},
      shallow_tags: %{["rows"] => RowDigest.shallow_tag_list([row_a, row_b], vis, salt)},
      local_base_indices: %{["rows"] => [0, 1]},
      remote_base_indices: %{}
    }

    assert RowMatcher.map_rebased_indices(vis, vis, nil, ["rows"], old_tags) == %{}

    mutated_raw = [
      %{"public" => "Same", "secret" => "Secret B New"},
      %{"public" => "Same", "secret" => "Secret A New"}
    ]

    assert RowMatcher.map_rebased_indices(vis, vis, mutated_raw, ["rows"], old_tags) == %{}

    {:ok, schema} = Content.resolve_schema(type, @dataset, c.scope)

    old_doc = %{
      doc_id: doc_id,
      title: "Redacted Swap",
      status: "draft",
      rev: "r1",
      content: %{"rows" => vis}
    }

    new_doc = %{
      doc_id: doc_id,
      title: "Redacted Swap",
      status: "draft",
      rev: "r2",
      content: %{"rows" => vis}
    }

    raw_new_doc = %{
      doc_id: doc_id,
      title: "Redacted Swap",
      status: "draft",
      rev: "r2",
      content: %{"rows" => mutated_raw}
    }

    local_form = %{"rows" => [%{"public" => "Edited A"}, %{"public" => "Same"}]}

    rebased_fail_closed =
      RowTags.rebase(
        old_tags,
        old_doc,
        new_doc,
        schema,
        MapSet.new(["rows"]),
        raw_new_doc,
        local_form
      )

    assert rebased_fail_closed.local_base_indices[["rows"]] == [:new, :dropped]
    assert rebased_fail_closed.remote_base_indices[["rows"]] == MapSet.new([0, 1])

    merged_fail_closed =
      BarkparkWeb.Studio.Desk.ViewerRestore.ListMerge.merge_list(
        mutated_raw,
        vis,
        local_form["rows"],
        vis,
        ["rows"],
        rebased_fail_closed
      )

    assert Enum.find(merged_fail_closed, &(&1["secret"] == "Secret B New")) ==
             %{"public" => "Same", "secret" => "Secret B New"}

    assert Enum.find(merged_fail_closed, &(&1["secret"] == "Secret A New")) ==
             %{"public" => "Same", "secret" => "Secret A New"}
  end

  test "P2 #33: failed permission refresh on desk patch and live refresh drops writer-era titles, warm pane data, and privileged state",
       c do
    alias BarkparkWeb.Studio.Desk.HoverRead

    n = System.unique_integer([:positive])
    secret_title = "FailClosedPrivateTitle#{n}"
    secret_email = "FailClosedSecretEmail#{n}"
    target_type = "dhr_p2_fc_t_#{n}"
    story_type = "dhr_p2_fc_s_#{n}"
    target_id = "dhr-p2-fc-t-#{n}"
    story_id = "dhr-p2-fc-s-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => target_type,
          "title" => "FC Author #{n}",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Name", "type" => "string"}]
        },
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => story_type,
          "title" => "FC Story #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string", "private" => true},
            %{"name" => "bio", "title" => "Bio", "type" => "string"},
            %{"name" => "email", "title" => "Email", "type" => "string", "private" => true},
            %{
              "name" => "author",
              "title" => "Author",
              "type" => "reference",
              "to" => [target_type]
            }
          ]
        },
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.create_document(
        target_type,
        %{"doc_id" => target_id, "title" => "Ada"},
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.create_document(
        story_type,
        %{
          "doc_id" => story_id,
          "title" => secret_title,
          "bio" => "Public FC bio",
          "email" => secret_email,
          "author" => %{"_ref" => target_id, "_type" => "reference"}
        },
        @dataset,
        c.scope
      )

    # 1. Desk patch path: writer hovers a document (populating warm pane data & doc_titles),
    #    loses write access, and the store lookup in `fresh_viewer/2` errors during patch.
    {:ok, view, _} = live(c.conn, "#{c.base}/#{story_type}")

    assert eventually(fn ->
             has_element?(view, ~s([data-pane-index="1"] a[data-desk-row]))
           end)

    view
    |> element("#desk-panes")
    |> render_hook("warm", %{"href" => "#{c.base}/#{story_type};#{story_id}"})

    render_async(view, 5_000)

    before_assigns = :sys.get_state(view.pid).socket.assigns
    assert before_assigns.desk_viewer == nil
    assert inspect(before_assigns.warm) =~ secret_email
    assert before_assigns.doc_titles[story_id] == secret_title

    # Demote writer and simulate store outage on DeskLive's `fresh_viewer/2` lookup
    # (as when LiveScope's seat check passes before a transient store failure on
    # `Caps.derive/1`, or when `handle_params/3` runs directly via `desk-leave-go`).
    demote!(c)
    {:ok, dead} = dead_pool()
    on_exit(fn -> Repo.stop_export_pool(dead) end)

    :sys.replace_state(view.pid, fn state ->
      Repo.put_dynamic_repo(dead)

      %{
        state
        | socket: Phoenix.Component.assign(state.socket, :live_scope_admitted_at_mount, true)
      }
    end)

    doc_chain_path =
      "#{c.base}/#{story_type};#{story_id};#{target_id},type=#{target_type},parentRefPath=author"

    patched_html =
      ExUnit.CaptureLog.capture_log(fn ->
        send(self(), {:patched_html, render_patch(view, doc_chain_path)})
      end)
      |> then(fn _log ->
        assert_received {:patched_html, html}
        html
      end)

    assert Process.alive?(view.pid)

    after_assigns = :sys.get_state(view.pid).socket.assigns
    # Must fail closed: never retain nil (writer) viewer, stale titles, or warm pane data.
    assert %CallerContext{is_admin: false} = after_assigns.desk_viewer
    assert after_assigns.viewer_recheck_pending == true
    assert after_assigns.doc_titles == %{}
    assert after_assigns.warm == %{}

    story_view = Enum.find(after_assigns.desk_panes, &(&1.pane[:id] == story_id))
    assert story_view != nil

    assert HoverRead.pane_data(after_assigns.warm, story_view.key, after_assigns.desk_viewer) ==
             nil

    refute story_view.title =~ secret_title
    refute (after_assigns.titles[story_view.id] || "") =~ secret_title
    refute (after_assigns.page_title || "") =~ secret_title
    story_pane_html = view |> element(~s([data-pane-index="2"])) |> render()
    refute story_pane_html =~ secret_title
    refute story_pane_html =~ secret_email
    refute patched_html =~ secret_email

    # 2. LiveRefresh path: writer has the document open in the editor, loses write access,
    #    and `:desk_refresh` encounters a permission lookup error -> fails closed too.
    GenServer.stop(view.pid)
    promote!(c)
    {:ok, view2, _} = live(c.conn, "#{c.base}/#{story_type};#{story_id}")
    assert eventually(fn -> has_element?(view2, "[data-pane-editing] #editor-form") end)

    writer_before = :sys.get_state(view2.pid).socket.assigns
    assert writer_before.desk_viewer == nil
    assert writer_before.page_title == secret_title
    assert has_element?(view2, "[data-desk-publish]:not([disabled])")
    assert render(view2) =~ secret_email

    demote!(c)
    page_repo(view2, dead)

    send(view2.pid, {
      :document_changed,
      %{
        type: story_type,
        doc_id: story_id,
        workspace_id: c.ws.id,
        project_id: c.scope[:project_id]
      }
    })

    refreshed_html =
      ExUnit.CaptureLog.capture_log(fn ->
        send(view2.pid, :desk_refresh)
        send(self(), {:refreshed_html, render(view2)})
      end)
      |> then(fn _log ->
        assert_received {:refreshed_html, html}
        html
      end)

    assert Process.alive?(view2.pid)
    refreshed_assigns = :sys.get_state(view2.pid).socket.assigns
    assert %CallerContext{is_admin: false} = refreshed_assigns.desk_viewer
    assert refreshed_assigns.viewer_recheck_pending == true
    refute has_element?(view2, "[data-desk-publish]:not([disabled])")
    assert refreshed_assigns.doc_titles == %{}
    assert refreshed_assigns.warm == %{}
    refute (refreshed_assigns.page_title || "") =~ secret_title
    editor_pane_html = view2 |> element("[data-pane-editing]") |> render()
    refute editor_pane_html =~ secret_title
    refute editor_pane_html =~ secret_email
    refute refreshed_html =~ secret_email

    # Recovery: once the store is back, refresh resolves the real demoted viewer cleanly.
    page_repo(view2, Repo)
    send(view2.pid, :desk_refresh)
    recovered_html = render(view2)
    recovered_assigns = :sys.get_state(view2.pid).socket.assigns
    assert %CallerContext{is_admin: false, user_id: uid} = recovered_assigns.desk_viewer
    assert uid == c.user.id
    assert recovered_assigns.viewer_recheck_pending == false
    refute view2 |> element("[data-pane-editing]") |> render() =~ secret_title
    refute recovered_html =~ secret_email
  end

  test "P2 #34: partial HMAC match on visually identical unkeyed rows fails closed when replaced row has different HMAC, while unchanged row preserves held edit",
       c do
    alias BarkparkWeb.Studio.Desk.ViewerRestore.ListMerge
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowDigest
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowMatcher
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowTags

    n = System.unique_integer([:positive])
    type = "dhr_p2_partial_hmac_#{n}"
    doc_id = "dhr-p2-partial-hmac-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Partial HMAC #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "rows",
              "title" => "Rows",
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

    row_a = %{"public" => "Same", "secret" => "Secret A"}
    row_b = %{"public" => "Same", "secret" => "Secret B"}
    row_c = %{"public" => "Same", "secret" => "Secret C"}
    row_d = %{"public" => "Same", "secret" => "Secret D"}
    row_b_edited = %{"public" => "Edited B", "secret" => "Secret B"}

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Partial HMAC",
          "content" => %{"rows" => [row_a, row_b]}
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
          "title" => "Partial HMAC",
          "content" => %{"rows" => [row_a, row_b]}
        },
        @dataset,
        c.scope
      )

    # 1. Fail-closed case: `[A, B]` -> `[A, C]` (A survives by HMAC, B is deleted and
    #    replaced by visually identical C with a different hidden secret/HMAC).
    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    initial_doc = :sys.get_state(view.pid).socket.assigns.editor_doc

    :sys.replace_state(view.pid, fn state ->
      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: Map.put(state.socket.assigns.editor_form, "rows", [row_a, row_b_edited]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["rows"])
        )

      %{state | socket: socket}
    end)

    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    demoted_html = render(view)

    demoted = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = demoted.desk_viewer
    refute inspect(demoted[:desk_row_tags]) =~ "Secret"
    refute inspect(demoted[:editor_form]) =~ "Secret"
    refute demoted_html =~ "Secret"

    {:ok, rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Partial HMAC",
          "content" => %{"rows" => [row_a, row_c]}
        },
        @dataset,
        c.scope
      )

    other_sender = spawn(fn -> :ok end)

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev2_doc,
        rev: rev2_doc.rev,
        event_id: (Map.get(initial_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    remote_html = render(view)
    after_remote = :sys.get_state(view.pid).socket.assigns
    assert is_map(after_remote.desk_row_tags)
    assert after_remote.desk_row_tags.local_base_indices[["rows"]] == [0, :new]
    assert after_remote.desk_row_tags.remote_base_indices[["rows"]] == MapSet.new([1])
    refute inspect(after_remote.desk_row_tags) =~ "Secret"
    refute inspect(after_remote.editor_form) =~ "Secret"
    refute remote_html =~ "Secret"

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil
    restored_rows = restored.editor_form["rows"]

    assert Enum.find(restored_rows, &(&1["secret"] == "Secret A")) == row_a
    assert Enum.find(restored_rows, &(&1["secret"] == "Secret C")) == row_c

    refute Enum.any?(
             restored_rows,
             &(&1["secret"] == "Secret C" and &1["public"] == "Edited B")
           )

    # Direct unit checks for `map_rebased_indices/5` and direct `ListMerge.merge_list/6`:
    salt = :crypto.strong_rand_bytes(32)
    vis2 = [%{"public" => "Same"}, %{"public" => "Same"}]
    vis1 = [%{"public" => "Same"}]

    pair_tags = %{
      salt: salt,
      doc_stamp: :old,
      base_tags: %{["rows"] => RowDigest.tag_list([row_a, row_b], vis2, salt)},
      shallow_tags: %{["rows"] => RowDigest.shallow_tag_list([row_a, row_b], vis2, salt)},
      local_base_indices: %{["rows"] => [0, 1]},
      remote_base_indices: %{}
    }

    # Only row A (index 0) matches; row B (index 1) MUST NOT fall back to visually identical C.
    assert RowMatcher.map_rebased_indices(vis2, vis2, [row_a, row_c], ["rows"], pair_tags) == %{
             0 => 0
           }

    # Even a single unkeyed row carrying an HMAC tag MUST NOT match a replacement with a different HMAC.
    single_tags = %{
      salt: salt,
      doc_stamp: :old,
      base_tags: %{["rows"] => RowDigest.tag_list([row_b], vis1, salt)},
      shallow_tags: %{["rows"] => RowDigest.shallow_tag_list([row_b], vis1, salt)},
      local_base_indices: %{["rows"] => [0]},
      remote_base_indices: %{}
    }

    assert RowMatcher.map_rebased_indices(vis1, vis1, [row_c], ["rows"], single_tags) == %{}

    # Direct promotion without an intermediate `:doc_updated` rebase also refuses to attach B's edit to C.
    direct_merged =
      ListMerge.merge_list(
        [row_a, row_c],
        vis2,
        [%{"public" => "Same"}, %{"public" => "Edited B"}],
        vis2,
        ["rows"],
        pair_tags
      )

    assert Enum.find(direct_merged, &(&1["secret"] == "Secret A")) == row_a
    assert Enum.find(direct_merged, &(&1["secret"] == "Secret C")) == row_c

    # 2. Positive control: `[A, B]` -> `[A, B, D]` (both A and B survive with unchanged
    #    hidden fields / HMACs alongside a visually identical remote insertion D) preserves B's held edit.
    GenServer.stop(view.pid)

    ctrl_doc_id = "dhr-p2-partial-hmac-ctrl-#{n}"

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => ctrl_doc_id,
          "title" => "Partial HMAC Ctrl",
          "content" => %{"rows" => [row_a, row_b]}
        },
        @dataset,
        c.scope
      )

    {:ok, _} = Content.publish_document(ctrl_doc_id, type, @dataset, c.scope)

    {:ok, _} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(ctrl_doc_id),
          "title" => "Partial HMAC Ctrl",
          "content" => %{"rows" => [row_a, row_b]}
        },
        @dataset,
        c.scope
      )

    {:ok, ctrl_view, _} = live(c.conn, "#{c.base}/#{type};#{ctrl_doc_id}")
    assert eventually(fn -> has_element?(ctrl_view, "[data-pane-editing] #editor-form") end)

    ctrl_initial_doc = :sys.get_state(ctrl_view.pid).socket.assigns.editor_doc

    :sys.replace_state(ctrl_view.pid, fn state ->
      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: Map.put(state.socket.assigns.editor_form, "rows", [row_a, row_b_edited]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["rows"])
        )

      %{state | socket: socket}
    end)

    demote!(c)

    send(ctrl_view.pid, {
      :document_changed,
      %{type: type, doc_id: ctrl_doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(ctrl_view.pid, :desk_refresh)
    _ = render(ctrl_view)

    {:ok, ctrl_rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(ctrl_doc_id),
          "title" => "Partial HMAC Ctrl",
          "content" => %{"rows" => [row_a, row_b, row_d]}
        },
        @dataset,
        c.scope
      )

    send(ctrl_view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: ctrl_rev2_doc,
        rev: ctrl_rev2_doc.rev,
        event_id: (Map.get(ctrl_initial_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    _ = render(ctrl_view)
    ctrl_after_remote = :sys.get_state(ctrl_view.pid).socket.assigns
    assert ctrl_after_remote.desk_row_tags.local_base_indices[["rows"]] == [0, 1]
    assert ctrl_after_remote.desk_row_tags.remote_base_indices[["rows"]] == MapSet.new([2])

    promote!(c)

    send(ctrl_view.pid, {
      :document_changed,
      %{type: type, doc_id: ctrl_doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(ctrl_view.pid, :desk_refresh)
    _ = render(ctrl_view)

    ctrl_restored = :sys.get_state(ctrl_view.pid).socket.assigns
    assert ctrl_restored.desk_viewer == nil
    assert ctrl_restored.editor_form["rows"] == [row_a, row_b_edited, row_d]
  end

  test "P2 #35: shared shallow HMAC with differing full HMAC on child-private rows fails closed on direct merge and LiveView rebase, while unique parent child change preserves held edit",
       c do
    alias BarkparkWeb.Studio.Desk.ViewerRestore.ListMerge
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowDigest
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowMatcher

    n = System.unique_integer([:positive])
    type = "dhr_p2_shared_shallow_#{n}"
    doc_id = "dhr-p2-shared-shallow-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Shared Shallow HMAC #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "groups",
              "title" => "Groups",
              "type" => "array",
              "of" => [
                %{
                  "type" => "object",
                  "fields" => [
                    %{"name" => "public", "type" => "string"},
                    %{
                      "name" => "entries",
                      "type" => "array",
                      "of" => [
                        %{
                          "type" => "object",
                          "fields" => [
                            %{"name" => "label", "type" => "string"},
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

    group_a = %{
      "public" => "Same",
      "entries" => [%{"label" => "Same Child", "secret" => "Secret A"}]
    }

    group_b = %{
      "public" => "Same",
      "entries" => [%{"label" => "Same Child", "secret" => "Secret B"}]
    }

    group_c = %{
      "public" => "Same",
      "entries" => [%{"label" => "Same Child", "secret" => "Secret C"}]
    }

    group_b_edited = %{
      "public" => "Edited B",
      "entries" => [%{"label" => "Same Child", "secret" => "Secret B"}]
    }

    vis_same = %{"public" => "Same", "entries" => [%{"label" => "Same Child"}]}
    vis_edited_b = %{"public" => "Edited B", "entries" => [%{"label" => "Same Child"}]}
    vis2 = [vis_same, vis_same]

    # 1. Direct unit checks: `[A, B] -> [A, C]` with private values only in child rows.
    #    A, B, and C all share the exact same shallow own-field HMAC, while B and C carry
    #    differing full HMACs. Neither `ListMerge.merge_list/6` nor `map_rebased_indices/5`
    #    may attach B's held edit to C.
    salt = :crypto.strong_rand_bytes(32)

    pair_tags = %{
      salt: salt,
      doc_stamp: :old,
      base_tags: %{["groups"] => RowDigest.tag_list([group_a, group_b], vis2, salt)},
      shallow_tags: %{["groups"] => RowDigest.shallow_tag_list([group_a, group_b], vis2, salt)},
      local_base_indices: %{["groups"] => [0, 1]},
      remote_base_indices: %{}
    }

    assert RowMatcher.map_rebased_indices(vis2, vis2, [group_a, group_c], ["groups"], pair_tags) ==
             %{0 => 0}

    direct_merged =
      ListMerge.merge_list(
        [group_a, group_c],
        vis2,
        [vis_same, vis_edited_b],
        vis2,
        ["groups"],
        pair_tags
      )

    assert Enum.find(direct_merged, &(&1["entries"] == group_a["entries"])) == group_a
    assert Enum.find(direct_merged, &(&1["entries"] == group_c["entries"])) == group_c

    refute Enum.any?(
             direct_merged,
             &(&1["public"] == "Edited B" and &1["entries"] == group_c["entries"])
           )

    # Also verify non-unique shallow restricted-own HMAC (`br == tr`) cannot bypass full-tag mismatch.
    shared_rest_a = Map.put(group_a, "own_secret", "Shared Own Secret")
    shared_rest_b = Map.put(group_b, "own_secret", "Shared Own Secret")
    shared_rest_c = Map.put(group_c, "own_secret", "Shared Own Secret")

    shared_rest_tags = %{
      salt: salt,
      doc_stamp: :old,
      base_tags: %{["groups"] => RowDigest.tag_list([shared_rest_a, shared_rest_b], vis2, salt)},
      shallow_tags: %{
        ["groups"] => RowDigest.shallow_tag_list([shared_rest_a, shared_rest_b], vis2, salt)
      },
      local_base_indices: %{["groups"] => [0, 1]},
      remote_base_indices: %{}
    }

    assert RowMatcher.map_rebased_indices(
             vis2,
             vis2,
             [shared_rest_a, shared_rest_c],
             ["groups"],
             shared_rest_tags
           ) == %{0 => 0}

    shared_rest_merged =
      ListMerge.merge_list(
        [shared_rest_a, shared_rest_c],
        vis2,
        [vis_same, vis_edited_b],
        vis2,
        ["groups"],
        shared_rest_tags
      )

    assert Enum.find(shared_rest_merged, &(&1["entries"] == shared_rest_a["entries"])) ==
             shared_rest_a

    assert Enum.find(shared_rest_merged, &(&1["entries"] == shared_rest_c["entries"])) ==
             shared_rest_c

    refute Enum.any?(
             shared_rest_merged,
             &(&1["public"] == "Edited B" and &1["entries"] == shared_rest_c["entries"])
           )

    # 2. LiveView `:doc_updated` + promotion for `[A, B] -> [A, C]`.
    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Shared Shallow HMAC",
          "content" => %{"groups" => [group_a, group_b]}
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
          "title" => "Shared Shallow HMAC",
          "content" => %{"groups" => [group_a, group_b]}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    initial_doc = :sys.get_state(view.pid).socket.assigns.editor_doc

    :sys.replace_state(view.pid, fn state ->
      socket =
        Phoenix.Component.assign(state.socket,
          editor_form:
            Map.put(state.socket.assigns.editor_form, "groups", [group_a, group_b_edited]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["groups"])
        )

      %{state | socket: socket}
    end)

    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    demoted_html = render(view)

    demoted = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = demoted.desk_viewer
    refute inspect(demoted[:desk_row_tags]) =~ "Secret"
    refute inspect(demoted[:editor_form]) =~ "Secret"
    refute demoted_html =~ "Secret"

    {:ok, rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Shared Shallow HMAC",
          "content" => %{"groups" => [group_a, group_c]}
        },
        @dataset,
        c.scope
      )

    other_sender = spawn(fn -> :ok end)

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev2_doc,
        rev: rev2_doc.rev,
        event_id: (Map.get(initial_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    remote_html = render(view)
    after_remote = :sys.get_state(view.pid).socket.assigns
    assert is_map(after_remote.desk_row_tags)
    assert after_remote.desk_row_tags.local_base_indices[["groups"]] == [0, :new]
    assert after_remote.desk_row_tags.remote_base_indices[["groups"]] == MapSet.new([1])
    refute inspect(after_remote.desk_row_tags) =~ "Secret"
    refute inspect(after_remote.editor_form) =~ "Secret"
    refute remote_html =~ "Secret"

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil
    restored_groups = restored.editor_form["groups"]

    assert Enum.find(restored_groups, &(&1["entries"] == group_a["entries"])) == group_a
    assert Enum.find(restored_groups, &(&1["entries"] == group_c["entries"])) == group_c

    refute Enum.any?(
             restored_groups,
             &(&1["public"] == "Edited B" and &1["entries"] == group_c["entries"])
           )

    # 3. Positive control: unique parent whose child row changed remotely still matches by
    #    its unique shallow HMAC and preserves the held parent edit on both direct merge and
    #    LiveView `:doc_updated` + promotion.
    GenServer.stop(view.pid)

    unique_a = %{
      "public" => "Alpha",
      "entries" => [%{"label" => "Same Child", "secret" => "Secret A"}]
    }

    unique_b = %{
      "public" => "Beta",
      "entries" => [%{"label" => "Same Child", "secret" => "Secret B"}]
    }

    unique_b_remote = %{
      "public" => "Beta",
      "entries" => [%{"label" => "Same Child", "secret" => "Secret B Updated"}]
    }

    unique_b_edited = %{
      "public" => "Beta Edited",
      "entries" => [%{"label" => "Same Child", "secret" => "Secret B"}]
    }

    vis_unique_a = %{"public" => "Alpha", "entries" => [%{"label" => "Same Child"}]}
    vis_unique_b = %{"public" => "Beta", "entries" => [%{"label" => "Same Child"}]}
    vis_unique_b_edited = %{"public" => "Beta Edited", "entries" => [%{"label" => "Same Child"}]}
    vis_unique = [vis_unique_a, vis_unique_b]

    unique_tags = %{
      salt: salt,
      doc_stamp: :old,
      base_tags: %{["groups"] => RowDigest.tag_list([unique_a, unique_b], vis_unique, salt)},
      shallow_tags: %{
        ["groups"] => RowDigest.shallow_tag_list([unique_a, unique_b], vis_unique, salt)
      },
      local_base_indices: %{["groups"] => [0, 1]},
      remote_base_indices: %{}
    }

    assert RowMatcher.map_rebased_indices(
             vis_unique,
             vis_unique,
             [unique_a, unique_b_remote],
             ["groups"],
             unique_tags
           ) == %{0 => 0, 1 => 1}

    assert ListMerge.merge_list(
             [unique_a, unique_b_remote],
             vis_unique,
             [vis_unique_a, vis_unique_b_edited],
             vis_unique,
             ["groups"],
             unique_tags
           ) == [
             unique_a,
             %{
               "public" => "Beta Edited",
               "entries" => [%{"label" => "Same Child", "secret" => "Secret B Updated"}]
             }
           ]

    ctrl_doc_id = "dhr-p2-shared-shallow-ctrl-#{n}"

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => ctrl_doc_id,
          "title" => "Shared Shallow Ctrl",
          "content" => %{"groups" => [unique_a, unique_b]}
        },
        @dataset,
        c.scope
      )

    {:ok, _} = Content.publish_document(ctrl_doc_id, type, @dataset, c.scope)

    {:ok, _} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(ctrl_doc_id),
          "title" => "Shared Shallow Ctrl",
          "content" => %{"groups" => [unique_a, unique_b]}
        },
        @dataset,
        c.scope
      )

    {:ok, ctrl_view, _} = live(c.conn, "#{c.base}/#{type};#{ctrl_doc_id}")
    assert eventually(fn -> has_element?(ctrl_view, "[data-pane-editing] #editor-form") end)

    ctrl_initial_doc = :sys.get_state(ctrl_view.pid).socket.assigns.editor_doc

    :sys.replace_state(ctrl_view.pid, fn state ->
      socket =
        Phoenix.Component.assign(state.socket,
          editor_form:
            Map.put(state.socket.assigns.editor_form, "groups", [unique_a, unique_b_edited]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["groups"])
        )

      %{state | socket: socket}
    end)

    demote!(c)

    send(ctrl_view.pid, {
      :document_changed,
      %{type: type, doc_id: ctrl_doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(ctrl_view.pid, :desk_refresh)
    _ = render(ctrl_view)

    {:ok, ctrl_rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(ctrl_doc_id),
          "title" => "Shared Shallow Ctrl",
          "content" => %{"groups" => [unique_a, unique_b_remote]}
        },
        @dataset,
        c.scope
      )

    send(ctrl_view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: ctrl_rev2_doc,
        rev: ctrl_rev2_doc.rev,
        event_id: (Map.get(ctrl_initial_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    _ = render(ctrl_view)
    ctrl_after_remote = :sys.get_state(ctrl_view.pid).socket.assigns
    assert ctrl_after_remote.desk_row_tags.local_base_indices[["groups"]] == [0, 1]

    promote!(c)

    send(ctrl_view.pid, {
      :document_changed,
      %{type: type, doc_id: ctrl_doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(ctrl_view.pid, :desk_refresh)
    _ = render(ctrl_view)

    ctrl_restored = :sys.get_state(ctrl_view.pid).socket.assigns
    assert ctrl_restored.desk_viewer == nil

    assert ctrl_restored.editor_form["groups"] == [
             unique_a,
             %{
               "public" => "Beta Edited",
               "entries" => [%{"label" => "Same Child", "secret" => "Secret B Updated"}]
             }
           ]
  end

  test "P2 #36a: direct promotion rejects exact visible match when full HMACs disagree and shallow HMAC is shared",
       c do
    alias BarkparkWeb.Studio.Desk.ViewerRestore.ListMerge
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowDigest

    n = System.unique_integer([:positive])
    type = "dhr_p2_36a_#{n}"
    doc_id = "dhr-p2-36a-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Exact Match Shared Shallow #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "groups",
              "title" => "Groups",
              "type" => "array",
              "of" => [
                %{
                  "type" => "object",
                  "fields" => [
                    %{"name" => "public", "type" => "string"},
                    %{
                      "name" => "entries",
                      "type" => "array",
                      "of" => [
                        %{
                          "type" => "object",
                          "fields" => [
                            %{"name" => "label", "type" => "string"},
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

    group_a = %{
      "public" => "Same",
      "entries" => [%{"label" => "Child A", "secret" => "Secret A"}]
    }

    group_b = %{
      "public" => "Same",
      "entries" => [%{"label" => "Child B", "secret" => "Secret B"}]
    }

    group_c = %{
      "public" => "Same",
      "entries" => [%{"label" => "Child B", "secret" => "Secret C"}]
    }

    group_b_edited = %{
      "public" => "Edited B",
      "entries" => [%{"label" => "Child B", "secret" => "Secret B"}]
    }

    vis_a = %{"public" => "Same", "entries" => [%{"label" => "Child A"}]}
    vis_b = %{"public" => "Same", "entries" => [%{"label" => "Child B"}]}
    vis_b_edited = %{"public" => "Edited B", "entries" => [%{"label" => "Child B"}]}
    vis_base = [vis_a, vis_b]

    salt = :crypto.strong_rand_bytes(32)

    tags = %{
      salt: salt,
      doc_stamp: :old,
      base_tags: %{["groups"] => RowDigest.tag_list([group_a, group_b], vis_base, salt)},
      shallow_tags: %{
        ["groups"] => RowDigest.shallow_tag_list([group_a, group_b], vis_base, salt)
      },
      local_base_indices: %{["groups"] => [0, 1]},
      remote_base_indices: %{}
    }

    direct_merged =
      ListMerge.merge_list(
        [group_a, group_c],
        vis_base,
        [vis_a, vis_b_edited],
        vis_base,
        ["groups"],
        tags
      )

    assert Enum.find(direct_merged, &(&1["entries"] == group_a["entries"])) == group_a
    assert Enum.find(direct_merged, &(&1["entries"] == group_c["entries"])) == group_c

    refute Enum.any?(
             direct_merged,
             &(&1["public"] == "Edited B" and &1["entries"] == group_c["entries"])
           )

    # End-to-end LiveView direct promotion (no `:doc_updated` frame while demoted).
    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "P2 36a",
          "content" => %{"groups" => [group_a, group_b]}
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
          "title" => "P2 36a",
          "content" => %{"groups" => [group_a, group_b]}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    :sys.replace_state(view.pid, fn state ->
      socket =
        Phoenix.Component.assign(state.socket,
          editor_form:
            Map.put(state.socket.assigns.editor_form, "groups", [group_a, group_b_edited]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["groups"])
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

    {:ok, stored_draft} =
      Content.get_document(Content.draft_id(doc_id), type, @dataset, c.scope)

    stored_draft
    |> Ecto.Changeset.change(content: %{"groups" => [group_a, group_c]})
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
    restored_groups = restored.editor_form["groups"]
    assert Enum.find(restored_groups, &(&1["entries"] == group_a["entries"])) == group_a
    assert Enum.find(restored_groups, &(&1["entries"] == group_c["entries"])) == group_c

    refute Enum.any?(
             restored_groups,
             &(&1["public"] == "Edited B" and &1["entries"] == group_c["entries"])
           )
  end

  test "P2 #36b: child-subset scoring ignores private children shared across multiple parents on rebase and merge",
       c do
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowDigest
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowMatcher

    n = System.unique_integer([:positive])
    type = "dhr_p2_36b_#{n}"
    doc_id = "dhr-p2-36b-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Shared Private Child #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "groups",
              "title" => "Groups",
              "type" => "array",
              "of" => [
                %{
                  "type" => "object",
                  "fields" => [
                    %{"name" => "public", "type" => "string"},
                    %{
                      "name" => "entries",
                      "type" => "array",
                      "of" => [
                        %{
                          "type" => "object",
                          "fields" => [
                            %{"name" => "label", "type" => "string"},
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

    shared_child = %{"label" => "Same Child", "secret" => "Shared Secret K"}

    group_a = %{
      "public" => "Same",
      "entries" => [shared_child, %{"label" => "Same Child", "secret" => "Secret A"}]
    }

    group_b = %{
      "public" => "Same",
      "entries" => [shared_child, %{"label" => "Same Child", "secret" => "Secret B"}]
    }

    group_c = %{
      "public" => "Same",
      "entries" => [shared_child, %{"label" => "Same Child", "secret" => "Secret C"}]
    }

    group_b_edited = %{
      "public" => "Edited B",
      "entries" => group_b["entries"]
    }

    vis_child = %{"label" => "Same Child"}
    vis_entries = [vis_child, vis_child]
    vis_same = %{"public" => "Same", "entries" => vis_entries}
    vis2 = [vis_same, vis_same]

    salt = :crypto.strong_rand_bytes(32)

    tags = %{
      salt: salt,
      doc_stamp: :old,
      base_tags: %{
        ["groups"] => RowDigest.tag_list([group_a, group_b], vis2, salt),
        ["groups", {:idx, 0}, "entries"] =>
          RowDigest.tag_list(group_a["entries"], vis_entries, salt),
        ["groups", {:idx, 1}, "entries"] =>
          RowDigest.tag_list(group_b["entries"], vis_entries, salt)
      },
      shallow_tags: %{
        ["groups"] => RowDigest.shallow_tag_list([group_a, group_b], vis2, salt)
      },
      local_base_indices: %{["groups"] => [0, 1]},
      remote_base_indices: %{}
    }

    assert RowMatcher.map_rebased_indices(vis2, vis2, [group_a, group_c], ["groups"], tags) ==
             %{0 => 0}

    # Unrestricted visible-only fallback must also reject public children shared across full old_l/new_l.
    shared_pub = %{"label" => "Shared Pub"}
    plain_a = %{"public" => "Same", "entries" => [shared_pub, %{"label" => "Only A"}]}
    plain_b = %{"public" => "Same", "entries" => [shared_pub, %{"label" => "Only B"}]}
    plain_c = %{"public" => "Same", "entries" => [shared_pub, %{"label" => "Only C"}]}

    plain_tags = %{
      salt: salt,
      doc_stamp: :old,
      base_tags: %{["groups"] => RowDigest.tag_list([plain_a, plain_b], [plain_a, plain_b], salt)},
      shallow_tags: %{
        ["groups"] => RowDigest.shallow_tag_list([plain_a, plain_b], [plain_a, plain_b], salt)
      },
      local_base_indices: %{["groups"] => [0, 1]},
      remote_base_indices: %{}
    }

    assert RowMatcher.map_rebased_indices(
             [plain_a, plain_b],
             [plain_a, plain_c],
             [plain_a, plain_c],
             ["groups"],
             plain_tags
           ) == %{0 => 0}

    # LiveView `:doc_updated` rebase + promotion must not apply B's edit to C.
    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "P2 36b",
          "content" => %{"groups" => [group_a, group_b]}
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
          "title" => "P2 36b",
          "content" => %{"groups" => [group_a, group_b]}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)
    initial_doc = :sys.get_state(view.pid).socket.assigns.editor_doc

    :sys.replace_state(view.pid, fn state ->
      socket =
        Phoenix.Component.assign(state.socket,
          editor_form:
            Map.put(state.socket.assigns.editor_form, "groups", [group_a, group_b_edited]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["groups"])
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

    {:ok, rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "P2 36b",
          "content" => %{"groups" => [group_a, group_c]}
        },
        @dataset,
        c.scope
      )

    other_sender = spawn(fn -> :ok end)

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev2_doc,
        rev: rev2_doc.rev,
        event_id: (Map.get(initial_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    _ = render(view)
    after_remote = :sys.get_state(view.pid).socket.assigns
    assert after_remote.desk_row_tags.local_base_indices[["groups"]] == [0, :new]
    assert after_remote.desk_row_tags.remote_base_indices[["groups"]] == MapSet.new([1])

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil
    restored_groups = restored.editor_form["groups"]
    assert Enum.find(restored_groups, &(&1["entries"] == group_a["entries"])) == group_a
    assert Enum.find(restored_groups, &(&1["entries"] == group_c["entries"])) == group_c

    refute Enum.any?(
             restored_groups,
             &(&1["public"] == "Edited B" and &1["entries"] == group_c["entries"])
           )
  end

  test "P2 #36c: shallow private field does not mask a fully hidden child array into visible child-overlap fallback",
       c do
    alias BarkparkWeb.Studio.Desk.ViewerRestore.ListMerge
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowDigest
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowMatcher

    n = System.unique_integer([:positive])
    type = "dhr_p2_36c_#{n}"
    doc_id = "dhr-p2-36c-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Shallow Private Mask Case #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "groups",
              "title" => "Groups",
              "type" => "array",
              "of" => [
                %{
                  "type" => "object",
                  "fields" => [
                    %{"name" => "public", "type" => "string"},
                    %{"name" => "own_secret", "type" => "string", "private" => true},
                    %{
                      "name" => "public_entries",
                      "type" => "array",
                      "of" => [
                        %{
                          "type" => "object",
                          "fields" => [%{"name" => "label", "type" => "string"}]
                        }
                      ]
                    },
                    %{
                      "name" => "secret_entries",
                      "type" => "array",
                      "private" => true,
                      "of" => [
                        %{
                          "type" => "object",
                          "fields" => [%{"name" => "label", "type" => "string"}]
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

    # Variant 1: B & C share a public child NOT in A (uniquely owned public child), while B has
    # BOTH a shallow private field (`own_secret`) AND a fully hidden child array (`secret_entries`),
    # and C omits `secret_entries`. Must still fail closed (no visible_child_overlap fallback)!
    group_a = %{
      "public" => "Same",
      "own_secret" => "Shared Own Secret",
      "public_entries" => [%{"label" => "Pub A"}],
      "secret_entries" => [%{"label" => "Hidden A"}]
    }

    group_b = %{
      "public" => "Same",
      "own_secret" => "Shared Own Secret",
      "public_entries" => [%{"label" => "Pub BC"}],
      "secret_entries" => [%{"label" => "Hidden B"}]
    }

    group_c = %{
      "public" => "Same",
      "own_secret" => "Shared Own Secret",
      "public_entries" => [%{"label" => "Pub BC"}]
    }

    group_b_edited = Map.put(group_b, "public", "Edited B")

    vis_a = %{"public" => "Same", "public_entries" => [%{"label" => "Pub A"}]}
    vis_bc = %{"public" => "Same", "public_entries" => [%{"label" => "Pub BC"}]}
    vis_bc_edited = %{"public" => "Edited B", "public_entries" => [%{"label" => "Pub BC"}]}
    vis_ab = [vis_a, vis_bc]

    salt = :crypto.strong_rand_bytes(32)

    tags = %{
      salt: salt,
      doc_stamp: :old,
      base_tags: %{["groups"] => RowDigest.tag_list([group_a, group_b], vis_ab, salt)},
      shallow_tags: %{["groups"] => RowDigest.shallow_tag_list([group_a, group_b], vis_ab, salt)},
      local_base_indices: %{["groups"] => [0, 1]},
      remote_base_indices: %{}
    }

    assert RowMatcher.map_rebased_indices(vis_ab, vis_ab, [group_a, group_c], ["groups"], tags) ==
             %{0 => 0}

    direct_merged =
      ListMerge.merge_list(
        [group_a, group_c],
        vis_ab,
        [vis_a, vis_bc_edited],
        vis_ab,
        ["groups"],
        tags
      )

    assert Enum.find(direct_merged, &(&1 == group_a)) == group_a
    assert Enum.find(direct_merged, &(&1 == group_c)) == group_c

    refute Enum.any?(
             direct_merged,
             &(&1["public"] == "Edited B" and Map.get(&1, "own_secret") == "Shared Own Secret" and
                 not Map.has_key?(&1, "secret_entries"))
           )

    # Variant 2: A, B, and C also share the same public child (`Pub Shared`).
    pub_shared = [%{"label" => "Pub Shared"}]
    shared_a = Map.put(group_a, "public_entries", pub_shared)
    shared_b = Map.put(group_b, "public_entries", pub_shared)
    shared_c = Map.put(group_c, "public_entries", pub_shared)
    vis_shared = %{"public" => "Same", "public_entries" => pub_shared}
    vis_shared2 = [vis_shared, vis_shared]

    shared_tags = %{
      salt: salt,
      doc_stamp: :old,
      base_tags: %{["groups"] => RowDigest.tag_list([shared_a, shared_b], vis_shared2, salt)},
      shallow_tags: %{
        ["groups"] => RowDigest.shallow_tag_list([shared_a, shared_b], vis_shared2, salt)
      },
      local_base_indices: %{["groups"] => [0, 1]},
      remote_base_indices: %{}
    }

    assert RowMatcher.map_rebased_indices(
             vis_shared2,
             vis_shared2,
             [shared_a, shared_c],
             ["groups"],
             shared_tags
           ) == %{0 => 0}

    # LiveView `:doc_updated` rebase + promotion for B (shallow private + hidden child array) -> C.
    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "P2 36c",
          "content" => %{"groups" => [group_a, group_b]}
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
          "title" => "P2 36c",
          "content" => %{"groups" => [group_a, group_b]}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)
    initial_doc = :sys.get_state(view.pid).socket.assigns.editor_doc

    :sys.replace_state(view.pid, fn state ->
      socket =
        Phoenix.Component.assign(state.socket,
          editor_form:
            Map.put(state.socket.assigns.editor_form, "groups", [group_a, group_b_edited]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["groups"])
        )

      %{state | socket: socket}
    end)

    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    demoted_html = render(view)
    demoted = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{is_admin: false} = demoted.desk_viewer
    refute inspect(demoted[:desk_row_tags]) =~ "Hidden"
    refute inspect(demoted[:desk_row_tags]) =~ "Secret"
    refute demoted_html =~ "Hidden A"
    refute demoted_html =~ "Hidden B"
    refute demoted_html =~ "Shared Own Secret"

    {:ok, rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "P2 36c",
          "content" => %{"groups" => [group_a, group_c]}
        },
        @dataset,
        c.scope
      )

    other_sender = spawn(fn -> :ok end)

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev2_doc,
        rev: rev2_doc.rev,
        event_id: (Map.get(initial_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    _ = render(view)
    after_remote = :sys.get_state(view.pid).socket.assigns
    assert after_remote.desk_row_tags.local_base_indices[["groups"]] == [0, :new]
    assert after_remote.desk_row_tags.remote_base_indices[["groups"]] == MapSet.new([1])

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil
    restored_groups = restored.editor_form["groups"]
    assert Enum.any?(restored_groups, &(&1 == group_a))
    assert Enum.any?(restored_groups, &(&1 == group_c))

    refute Enum.any?(
             restored_groups,
             &(&1["public"] == "Edited B" and Map.get(&1, "own_secret") == "Shared Own Secret" and
                 not Map.has_key?(&1, "secret_entries"))
           )
  end

  test "P2 #36d: positive control — parent with a uniquely-owned child still matches when another child changes",
       c do
    alias BarkparkWeb.Studio.Desk.ViewerRestore.ListMerge
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowDigest
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowMatcher

    n = System.unique_integer([:positive])
    type = "dhr_p2_36d_#{n}"
    doc_id = "dhr-p2-36d-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Unique Child Positive Control #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "groups",
              "title" => "Groups",
              "type" => "array",
              "of" => [
                %{
                  "type" => "object",
                  "fields" => [
                    %{"name" => "public", "type" => "string"},
                    %{
                      "name" => "entries",
                      "type" => "array",
                      "of" => [
                        %{
                          "type" => "object",
                          "fields" => [
                            %{"name" => "label", "type" => "string"},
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

    # 1. Shared-shallow parent B with a uniquely-owned private child (`unique_b_child`) alongside
    #    a shared child (`shared_k`): when B's other child changes remotely, B still matches by
    #    the uniquely-owned child.
    shared_k = %{"label" => "Same Child", "secret" => "Shared Secret K"}
    unique_b_child = %{"label" => "Same Child", "secret" => "Unique B Keep"}

    shared_a = %{
      "public" => "Same",
      "entries" => [shared_k, %{"label" => "Same Child", "secret" => "Secret A"}]
    }

    shared_b = %{
      "public" => "Same",
      "entries" => [shared_k, unique_b_child, %{"label" => "Same Child", "secret" => "B Old"}]
    }

    shared_b_remote = %{
      "public" => "Same",
      "entries" => [shared_k, unique_b_child, %{"label" => "Same Child", "secret" => "B New"}]
    }

    vis_child = %{"label" => "Same Child"}
    vis_a_entries = [vis_child, vis_child]
    vis_b_entries = [vis_child, vis_child, vis_child]
    vis_a = %{"public" => "Same", "entries" => vis_a_entries}
    vis_b = %{"public" => "Same", "entries" => vis_b_entries}
    vis_ab = [vis_a, vis_b]

    salt = :crypto.strong_rand_bytes(32)

    shared_tags = %{
      salt: salt,
      doc_stamp: :old,
      base_tags: %{
        ["groups"] => RowDigest.tag_list([shared_a, shared_b], vis_ab, salt),
        ["groups", {:idx, 0}, "entries"] =>
          RowDigest.tag_list(shared_a["entries"], vis_a_entries, salt),
        ["groups", {:idx, 1}, "entries"] =>
          RowDigest.tag_list(shared_b["entries"], vis_b_entries, salt)
      },
      shallow_tags: %{
        ["groups"] => RowDigest.shallow_tag_list([shared_a, shared_b], vis_ab, salt)
      },
      local_base_indices: %{["groups"] => [0, 1]},
      remote_base_indices: %{}
    }

    assert RowMatcher.map_rebased_indices(
             vis_ab,
             vis_ab,
             [shared_a, shared_b_remote],
             ["groups"],
             shared_tags
           ) == %{0 => 0, 1 => 1}

    # 2. Unique parent B with a uniquely-owned child when another child changes remotely:
    #    both direct promotion and LiveView rebase + promotion preserve B's held edit.
    uniq_a = %{
      "public" => "Alpha",
      "entries" => [%{"label" => "Child A", "secret" => "Secret A"}]
    }

    uniq_b = %{
      "public" => "Beta",
      "entries" => [
        %{"label" => "Child Keep", "secret" => "Secret Keep"},
        %{"label" => "Child Old", "secret" => "Secret Old"}
      ]
    }

    uniq_b_remote = %{
      "public" => "Beta",
      "entries" => [
        %{"label" => "Child Keep", "secret" => "Secret Keep"},
        %{"label" => "Child New", "secret" => "Secret New"}
      ]
    }

    uniq_b_edited = Map.put(uniq_b, "public", "Beta Edited")

    vis_uniq_a = %{"public" => "Alpha", "entries" => [%{"label" => "Child A"}]}

    vis_uniq_b = %{
      "public" => "Beta",
      "entries" => [%{"label" => "Child Keep"}, %{"label" => "Child Old"}]
    }

    vis_uniq_b_remote = %{
      "public" => "Beta",
      "entries" => [%{"label" => "Child Keep"}, %{"label" => "Child New"}]
    }

    vis_uniq_b_edited = Map.put(vis_uniq_b, "public", "Beta Edited")

    uniq_tags = %{
      salt: salt,
      doc_stamp: :old,
      base_tags: %{
        ["groups"] => RowDigest.tag_list([uniq_a, uniq_b], [vis_uniq_a, vis_uniq_b], salt)
      },
      shallow_tags: %{
        ["groups"] => RowDigest.shallow_tag_list([uniq_a, uniq_b], [vis_uniq_a, vis_uniq_b], salt)
      },
      local_base_indices: %{["groups"] => [0, 1]},
      remote_base_indices: %{}
    }

    assert ListMerge.merge_list(
             [uniq_a, uniq_b_remote],
             [vis_uniq_a, vis_uniq_b_remote],
             [vis_uniq_a, vis_uniq_b_edited],
             [vis_uniq_a, vis_uniq_b],
             ["groups"],
             uniq_tags
           ) == [uniq_a, Map.put(uniq_b_remote, "public", "Beta Edited")]

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "P2 36d",
          "content" => %{"groups" => [uniq_a, uniq_b]}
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
          "title" => "P2 36d",
          "content" => %{"groups" => [uniq_a, uniq_b]}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)
    initial_doc = :sys.get_state(view.pid).socket.assigns.editor_doc

    :sys.replace_state(view.pid, fn state ->
      socket =
        Phoenix.Component.assign(state.socket,
          editor_form:
            Map.put(state.socket.assigns.editor_form, "groups", [uniq_a, uniq_b_edited]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["groups"])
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

    {:ok, rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "P2 36d",
          "content" => %{"groups" => [uniq_a, uniq_b_remote]}
        },
        @dataset,
        c.scope
      )

    other_sender = spawn(fn -> :ok end)

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev2_doc,
        rev: rev2_doc.rev,
        event_id: (Map.get(initial_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    _ = render(view)
    after_remote = :sys.get_state(view.pid).socket.assigns
    assert after_remote.desk_row_tags.local_base_indices[["groups"]] == [0, 1]

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil

    assert restored.editor_form["groups"] == [
             uniq_a,
             Map.put(uniq_b_remote, "public", "Beta Edited")
           ]
  end

  test "P2 #37a: direct promotion rejects unique visible match when shallow restricted tag is duplicated on base or target while candidate tag differs",
       c do
    alias BarkparkWeb.Studio.Desk.ViewerRestore.ListMerge
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowDigest

    n = System.unique_integer([:positive])
    type = "dhr_p2_37a_#{n}"
    doc_id = "dhr-p2-37a-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Duplicated Shallow Restricted Tag #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "groups",
              "title" => "Groups",
              "type" => "array",
              "of" => [
                %{
                  "type" => "object",
                  "fields" => [
                    %{"name" => "public", "type" => "string"},
                    %{"name" => "own_secret", "type" => "string", "private" => true}
                  ]
                }
              ]
            }
          ]
        },
        @dataset,
        c.scope
      )

    # Base side has duplicated shallow restricted tag (`Shared Secret`), unique visible rows,
    # and replacement row C carries a DIFFERENT shallow restricted tag (`Different Secret C`).
    row_a = %{"public" => "Alpha", "own_secret" => "Shared Secret"}
    row_b = %{"public" => "Beta", "own_secret" => "Shared Secret"}
    row_c = %{"public" => "Beta", "own_secret" => "Different Secret C"}
    row_b_edited = %{"public" => "Beta Edited", "own_secret" => "Shared Secret"}

    vis_a = %{"public" => "Alpha"}
    vis_b = %{"public" => "Beta"}
    vis_b_edited = %{"public" => "Beta Edited"}
    vis_base = [vis_a, vis_b]

    salt = :crypto.strong_rand_bytes(32)

    base_dup_tags = %{
      salt: salt,
      doc_stamp: :old,
      base_tags: %{["groups"] => RowDigest.tag_list([row_a, row_b], vis_base, salt)},
      shallow_tags: %{["groups"] => RowDigest.shallow_tag_list([row_a, row_b], vis_base, salt)},
      local_base_indices: %{["groups"] => [0, 1]},
      remote_base_indices: %{}
    }

    direct_merged_base_dup =
      ListMerge.merge_list(
        [row_a, row_c],
        vis_base,
        [vis_a, vis_b_edited],
        vis_base,
        ["groups"],
        base_dup_tags
      )

    assert Enum.any?(direct_merged_base_dup, &(&1 == row_a))
    assert Enum.any?(direct_merged_base_dup, &(&1 == row_c))

    refute Enum.any?(
             direct_merged_base_dup,
             &(&1["public"] == "Beta Edited" and &1["own_secret"] == "Different Secret C")
           )

    # Symmetric case: target side has duplicated shallow restricted tag (`Secret A`) while
    # base row B carried a distinct shallow restricted tag (`Secret B`).
    sym_a = %{"public" => "Alpha", "own_secret" => "Secret A"}
    sym_b = %{"public" => "Beta", "own_secret" => "Secret B"}
    sym_c = %{"public" => "Beta", "own_secret" => "Secret A"}

    target_dup_tags = %{
      salt: salt,
      doc_stamp: :old,
      base_tags: %{["groups"] => RowDigest.tag_list([sym_a, sym_b], vis_base, salt)},
      shallow_tags: %{["groups"] => RowDigest.shallow_tag_list([sym_a, sym_b], vis_base, salt)},
      local_base_indices: %{["groups"] => [0, 1]},
      remote_base_indices: %{}
    }

    direct_merged_target_dup =
      ListMerge.merge_list(
        [sym_a, sym_c],
        vis_base,
        [vis_a, vis_b_edited],
        vis_base,
        ["groups"],
        target_dup_tags
      )

    assert Enum.any?(direct_merged_target_dup, &(&1 == sym_a))
    assert Enum.any?(direct_merged_target_dup, &(&1 == sym_c))

    refute Enum.any?(
             direct_merged_target_dup,
             &(&1["public"] == "Beta Edited" and &1["own_secret"] == "Secret A")
           )

    # End-to-end LiveView direct promotion (no `:doc_updated` frame while demoted).
    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "P2 37a",
          "content" => %{"groups" => [row_a, row_b]}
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
          "title" => "P2 37a",
          "content" => %{"groups" => [row_a, row_b]}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    :sys.replace_state(view.pid, fn state ->
      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: Map.put(state.socket.assigns.editor_form, "groups", [row_a, row_b_edited]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["groups"])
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

    {:ok, stored_draft} =
      Content.get_document(Content.draft_id(doc_id), type, @dataset, c.scope)

    stored_draft
    |> Ecto.Changeset.change(content: %{"groups" => [row_a, row_c]})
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
    restored_groups = restored.editor_form["groups"]
    assert Enum.any?(restored_groups, &(&1 == row_a))
    assert Enum.any?(restored_groups, &(&1 == row_c))

    refute Enum.any?(
             restored_groups,
             &(&1["public"] == "Beta Edited" and &1["own_secret"] == "Different Secret C")
           )
  end

  test "P2 #37b: visible child ownership counts maps inside sibling mixed scalar+map arrays on rebase and merge",
       c do
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowDigest
    alias BarkparkWeb.Studio.Desk.ViewerRestore.RowMatcher

    n = System.unique_integer([:positive])
    type = "dhr_p2_37b_#{n}"
    doc_id = "dhr-p2-37b-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Mixed Array Sibling Ownership #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "groups",
              "title" => "Groups",
              "type" => "array",
              "of" => [
                %{
                  "type" => "object",
                  "fields" => [
                    %{"name" => "public", "type" => "string"},
                    %{
                      "name" => "entries",
                      "type" => "array",
                      "of" => [
                        %{"type" => "string"},
                        %{
                          "type" => "object",
                          "fields" => [%{"name" => "label", "type" => "string"}]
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

    shared_pub = %{"label" => "Shared Pub"}
    sibling_mixed = %{"public" => "Alpha", "entries" => ["legacy-scalar", shared_pub]}
    group_b = %{"public" => "Same", "entries" => [shared_pub, %{"label" => "Only B"}]}
    group_c = %{"public" => "Same", "entries" => [shared_pub, %{"label" => "Only C"}]}
    group_d = %{"public" => "Same", "entries" => [%{"label" => "Only D"}]}
    group_b_edited = Map.put(group_b, "public", "Edited B")

    salt = :crypto.strong_rand_bytes(32)
    old_rows = [sibling_mixed, group_b, group_d]
    new_rows = [sibling_mixed, group_c, group_d]

    tags = %{
      salt: salt,
      doc_stamp: :old,
      base_tags: %{["groups"] => RowDigest.tag_list(old_rows, old_rows, salt)},
      shallow_tags: %{["groups"] => RowDigest.shallow_tag_list(old_rows, old_rows, salt)},
      local_base_indices: %{["groups"] => [0, 1, 2]},
      remote_base_indices: %{}
    }

    # Sibling A holds `shared_pub` inside a mixed scalar+map array; ownership must count A so
    # B does NOT falsely match C via `shared_pub`.
    assert RowMatcher.map_rebased_indices(old_rows, new_rows, new_rows, ["groups"], tags) ==
             %{0 => 0, 2 => 2}

    assert RowMatcher.rebase_list_provenance(
             {old_rows, new_rows, new_rows, [sibling_mixed, group_b_edited, group_d]},
             ["groups"],
             [0, 1, 2],
             MapSet.new(),
             tags
           ) == {:ok, [0, :new, 2], MapSet.new([1])}

    # Nested-array sibling variant must also count `shared_pub` as owned by the sibling.
    sibling_nested = %{"public" => "Alpha", "entries" => [[shared_pub]]}
    nested_old = [sibling_nested, group_b, group_d]
    nested_new = [sibling_nested, group_c, group_d]

    nested_tags = %{
      salt: salt,
      doc_stamp: :old,
      base_tags: %{["groups"] => RowDigest.tag_list(nested_old, nested_old, salt)},
      shallow_tags: %{["groups"] => RowDigest.shallow_tag_list(nested_old, nested_old, salt)},
      local_base_indices: %{["groups"] => [0, 1, 2]},
      remote_base_indices: %{}
    }

    assert RowMatcher.map_rebased_indices(
             nested_old,
             nested_new,
             nested_new,
             ["groups"],
             nested_tags
           ) == %{0 => 0, 2 => 2}

    # LiveView `:doc_updated` rebase + promotion must not attach B's provenance or edit onto C.
    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "P2 37b",
          "content" => %{"groups" => old_rows}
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
          "title" => "P2 37b",
          "content" => %{"groups" => old_rows}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)
    initial_doc = :sys.get_state(view.pid).socket.assigns.editor_doc

    :sys.replace_state(view.pid, fn state ->
      socket =
        Phoenix.Component.assign(state.socket,
          editor_form:
            Map.put(state.socket.assigns.editor_form, "groups", [
              sibling_mixed,
              group_b_edited,
              group_d
            ]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["groups"])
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

    {:ok, rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "P2 37b",
          "content" => %{"groups" => new_rows}
        },
        @dataset,
        c.scope
      )

    other_sender = spawn(fn -> :ok end)

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev2_doc,
        rev: rev2_doc.rev,
        event_id: (Map.get(initial_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    _ = render(view)
    after_remote = :sys.get_state(view.pid).socket.assigns
    assert after_remote.desk_row_tags.local_base_indices[["groups"]] == [0, nil, 2]
    assert after_remote.desk_row_tags.remote_base_indices[["groups"]] == MapSet.new([1])

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil
    restored_groups = restored.editor_form["groups"]
    assert Enum.any?(restored_groups, &(&1 == sibling_mixed))
    assert Enum.any?(restored_groups, &(&1 == group_c))
    assert Enum.any?(restored_groups, &(&1 == group_d))

    refute Enum.any?(
             restored_groups,
             &(&1["public"] == "Edited B" and &1["entries"] == group_c["entries"])
           )
  end

  test "P2 #38: restricted-to-restricted viewer re-clamp preserves row HMAC tags, refresh cancels pending timer, and ViewerClamp reads membership once",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_reclamp_#{n}"
    doc_id = "dhr-p2-reclamp-#{n}"

    {:ok, auditor_role} =
      Repo.insert(Role.changeset(%Role{}, %{name: "auditor", workspace_id: c.ws.id}))

    {:ok, _} =
      Repo.insert(
        RolePermission.changeset(%RolePermission{}, %{role_id: auditor_role.id, action: "read"})
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Reclamp #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "groups",
              "title" => "Groups",
              "type" => "arrayOf",
              "of" => [
                %{
                  "type" => "object",
                  "name" => "group",
                  "fields" => [
                    %{"name" => "name", "type" => "string"},
                    %{"name" => "secret_parent", "type" => "string", "private" => true},
                    %{
                      "name" => "entries",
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
                }
              ]
            }
          ]
        },
        @dataset,
        c.scope
      )

    entry_one = %{"public" => "Same", "secret" => "Secret One"}
    entry_two = %{"public" => "Same", "secret" => "Secret Two"}
    entry_three = %{"public" => "Same", "secret" => "Secret Three"}

    base_group = %{
      "_key" => "g1",
      "_type" => "group",
      "name" => "Group 1",
      "secret_parent" => "Parent Secret Orig",
      "entries" => [entry_one, entry_two, entry_three]
    }

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Reclamp Test",
          "content" => %{"groups" => [base_group]}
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
          "title" => "Reclamp Test",
          "content" => %{"groups" => [base_group]}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    initial_doc = :sys.get_state(view.pid).socket.assigns.editor_doc

    :sys.replace_state(view.pid, fn state ->
      edited_group =
        base_group
        |> Map.put("name", "Group 1 Renamed")
        |> Map.put("entries", [entry_three, entry_one, entry_two])

      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: Map.put(state.socket.assigns.editor_form, "groups", [edited_group]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["groups"])
        )

      %{state | socket: socket}
    end)

    demote!(c)

    # Pre-arm a controlled long timer before :document_changed so changed/2
    # reuses it (no real 120 ms timer can race with the assertion) and we can
    # verify LiveRefresh.refresh/1 cancels a still-armed timer rather than
    # observing a coincidental expiry.
    long_timer = Process.send_after(view.pid, :desk_refresh, 60_000)

    :sys.replace_state(view.pid, fn state ->
      %{state | socket: Phoenix.Component.assign(state.socket, :refresh_timer, long_timer)}
    end)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    _ = render(view)
    assert :sys.get_state(view.pid).socket.assigns.refresh_timer == long_timer
    assert is_integer(Process.read_timer(long_timer))

    send(view.pid, :desk_refresh)
    _ = render(view)
    assert Process.read_timer(long_timer) == false
    assert :sys.get_state(view.pid).socket.assigns.refresh_timer == nil

    # ViewerClamp.viewer/1 must resolve capabilities and CallerContext from a
    # single membership lookup (no second memberships query / TOCTOU window).
    demoted_socket = :sys.get_state(view.pid).socket
    counter = :counters.new(1, [])
    handler_id = "viewer-clamp-single-read-#{n}"

    :telemetry.attach(
      handler_id,
      [:barkpark, :repo, :query],
      fn _event, _meas, %{query: query}, _cfg ->
        if is_binary(query) and String.contains?(query, "memberships"),
          do: :counters.add(counter, 1, 1)
      end,
      nil
    )

    try do
      assert %CallerContext{roles: ["reader"], is_admin: false} =
               BarkparkWeb.Studio.StudioLive.ViewerClamp.viewer(demoted_socket)

      assert :counters.get(counter, 1) == 1
    after
      :telemetry.detach(handler_id)
    end

    dup_group = %{
      "_key" => "g1",
      "_type" => "group",
      "name" => "Group 1",
      "secret_parent" => "Parent Secret Dup",
      "entries" => [
        %{"public" => "Same", "secret" => "Dup Child 1"},
        %{"public" => "Same", "secret" => "Dup Child 2"},
        %{"public" => "Same", "secret" => "Dup Child 3"}
      ]
    }

    orig_after_del = Map.put(base_group, "entries", [entry_one, entry_three])

    {:ok, rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Reclamp Test",
          "content" => %{"groups" => [dup_group, orig_after_del]}
        },
        @dataset,
        c.scope
      )

    other_sender = spawn(fn -> :ok end)

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev2_doc,
        rev: rev2_doc.rev,
        event_id: (Map.get(initial_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    _ = render(view)
    tags_before_reclamp = :sys.get_state(view.pid).socket.assigns.desk_row_tags
    assert Enum.all?(tags_before_reclamp.base_tags[["groups"]], &is_binary/1)

    # Transition from one restricted role ("reader") to another ("auditor"),
    # triggering EditorHost.clamp_for_viewer/2 on already-clamped assigns.
    {:ok, _} =
      Membership
      |> Repo.get!(c.seat.id)
      |> Ecto.Changeset.change(role: "auditor")
      |> Repo.update()

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    after_reclamp = :sys.get_state(view.pid).socket.assigns
    assert %CallerContext{roles: ["auditor"], is_admin: false} = after_reclamp.desk_viewer
    assert after_reclamp.desk_row_tags == tags_before_reclamp

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil

    assert restored.editor_form["groups"] == [
             dup_group,
             %{
               "_key" => "g1",
               "_type" => "group",
               "name" => "Group 1 Renamed",
               "secret_parent" => "Parent Secret Orig",
               "entries" => [entry_three, entry_one]
             }
           ]
  end

  test "P2 #38b: superseded already-queued :desk_refresh tick is drained safely", c do
    # 1. Direct LiveRefresh.refresh/1 check: an expired timer's already-queued
    # `:desk_refresh` is drained from the process mailbox when cancel_timer returns false.
    unit_expired = Process.send_after(self(), :desk_refresh, 0)
    assert eventually(fn -> Process.read_timer(unit_expired) == false end)

    unit_socket = %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        stale: MapSet.new(),
        desk_panes: [],
        active: nil,
        refresh_timer: unit_expired,
        viewer_recheck_pending: false
      }
    }

    refreshed = BarkparkWeb.Studio.Desk.LiveRefresh.refresh(unit_socket)
    assert refreshed.assigns.refresh_timer == nil
    refute_receive :desk_refresh, 0

    # 2. LiveView mailbox check: when a forced :desk_refresh runs after a prior
    # timer already expired and queued its own :desk_refresh behind a newer
    # :document_changed, the superseded tick is drained and does not flush the
    # newer stale entry prematurely.
    n = System.unique_integer([:positive])
    type = "dhr_p2_stale_tick_#{n}"
    doc_id = "dhr-p2-stale-tick-#{n}"
    other_doc_id = "dhr-p2-stale-tick-other-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Stale Tick #{n}",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset,
        c.scope
      )

    {:ok, _} =
      Content.create_document(
        type,
        %{"doc_id" => doc_id, "title" => "Stale Tick Doc", "content" => %{}},
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    :sys.suspend(view.pid)

    try do
      # Queue order in mailbox while suspended:
      #   1) forced early :desk_refresh
      #   2) subsequent :document_changed for other_doc_id
      #   3) superseded :desk_refresh from an expired timer
      send(view.pid, :desk_refresh)

      send(view.pid, {
        :document_changed,
        %{
          type: type,
          doc_id: other_doc_id,
          workspace_id: c.ws.id,
          project_id: c.scope[:project_id]
        }
      })

      expired_timer = Process.send_after(view.pid, :desk_refresh, 0)
      assert eventually(fn -> Process.read_timer(expired_timer) == false end)

      :sys.replace_state(view.pid, fn state ->
        socket =
          Phoenix.Component.assign(state.socket,
            stale: MapSet.new([{type, doc_id}]),
            refresh_timer: expired_timer,
            # Keep the newly scheduled timer after the refresh long enough
            # (~1.92 s via storm backoff) that it does not expire before render/1.
            refresh_gap: 1_920
          )

        %{state | socket: socket}
      end)
    after
      :sys.resume(view.pid)
    end

    _ = render(view)

    after_assigns = :sys.get_state(view.pid).socket.assigns
    assert MapSet.member?(after_assigns.stale, {type, other_doc_id})
    refute MapSet.member?(after_assigns.stale, {type, doc_id})
    assert is_reference(after_assigns.refresh_timer)
    assert is_integer(Process.read_timer(after_assigns.refresh_timer))
    Process.cancel_timer(after_assigns.refresh_timer)
  end

  test "P2 #39: stricter viewer re-clamp hiding an owner_only child field preserves parent row identity across remote reorder and promotion",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_strict_reclamp_#{n}"
    doc_id = "dhr-p2-strict-reclamp-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Strict Reclamp #{n}",
          "visibility" => "public",
          "owner_scoped" => true,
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
                    %{"name" => "label", "type" => "string"},
                    %{"name" => "secret", "type" => "string", "private" => true},
                    %{
                      "name" => "entries",
                      "type" => "array",
                      "of" => [
                        %{
                          "type" => "object",
                          "fields" => [
                            %{"name" => "public", "type" => "string"},
                            %{
                              "name" => "owner_note",
                              "type" => "string",
                              "visibility" => "owner_only"
                            }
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

    row_a = %{
      "label" => "Same",
      "secret" => "Secret A",
      "entries" => [%{"public" => "Child", "owner_note" => "Owner A"}]
    }

    row_b = %{
      "label" => "Same",
      "secret" => "Secret B",
      "entries" => [%{"public" => "Child", "owner_note" => "Owner B"}]
    }

    owner_ctx = CallerContext.from_user(c.user.id, roles: ["admin"], load_grants: false)
    owner_scope = Keyword.merge(c.scope, caller_context: owner_ctx, user_id: c.user.id)

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Strict Reclamp",
          "content" => %{"items" => [row_a, row_b]}
        },
        @dataset,
        owner_scope
      )

    {:ok, _} = Content.publish_document(doc_id, type, @dataset, owner_scope)

    {:ok, draft_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Strict Reclamp",
          "content" => %{"items" => [row_a, row_b]}
        },
        @dataset,
        owner_scope
      )

    import Ecto.Query

    {_, _} =
      from(d in Barkpark.Content.Document,
        where: d.type == ^type and d.doc_id in [^doc_id, ^Content.draft_id(doc_id)]
      )
      |> Repo.update_all(set: [owner_id: c.user.id])

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    :sys.replace_state(view.pid, fn state ->
      edited_b = Map.put(row_b, "label", "Edited B")

      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: Map.put(state.socket.assigns.editor_form, "items", [row_a, edited_b]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["items"])
        )

      %{state | socket: socket}
    end)

    # First demotion: owner reader — hides `secret`, keeps `owner_note` visible.
    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    after_first = :sys.get_state(view.pid).socket.assigns
    assert inspect(after_first.editor_form) =~ "Owner A"
    assert inspect(after_first.editor_form) =~ "Owner B"
    refute inspect(after_first.editor_form) =~ "Secret"

    # Stricter transition: anonymous/non-owner viewer — now hides `owner_note`
    # child field too so both parent rows look visibly identical.
    stricter_viewer = CallerContext.anonymous()

    :sys.replace_state(view.pid, fn state ->
      socket =
        state.socket
        |> Phoenix.Component.assign(:desk_viewer, stricter_viewer)
        |> EditorHost.clamp_for_viewer(stricter_viewer)

      %{state | socket: socket}
    end)

    after_strict = :sys.get_state(view.pid).socket.assigns
    assert is_map(after_strict.desk_row_tags)
    refute inspect(after_strict.editor_form) =~ "Owner"
    refute inspect(after_strict.editor_form) =~ "Secret"

    # Remote reorder swaps [row_a, row_b] -> [row_b, row_a] in the store
    # without a live `:doc_updated` frame arriving before promotion.
    {1, _} =
      from(d in Barkpark.Content.Document, where: d.id == ^draft_doc.id)
      |> Repo.update_all(set: [content: %{"items" => [row_b, row_a]}])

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
             Map.put(row_b, "label", "Edited B"),
             row_a
           ]
  end

  test "P2 #40: stricter viewer re-clamp preserves identity for unkeyed parent rows differing only in nested private child fields",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_nested_strict_reclamp_#{n}"
    doc_id = "dhr-p2-nested-strict-reclamp-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Nested Strict Reclamp #{n}",
          "visibility" => "public",
          "owner_scoped" => true,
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
                    %{"name" => "label", "type" => "string"},
                    %{
                      "name" => "entries",
                      "type" => "array",
                      "of" => [
                        %{
                          "type" => "object",
                          "fields" => [
                            %{"name" => "public", "type" => "string"},
                            %{"name" => "secret", "type" => "string", "private" => true},
                            %{
                              "name" => "owner_note",
                              "type" => "string",
                              "visibility" => "owner_only"
                            }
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

    # Parent rows have identical own fields ("label" => "Same") and differ ONLY
    # inside nested child rows' restricted fields (`secret` + `owner_note`).
    row_a = %{
      "label" => "Same",
      "entries" => [%{"public" => "Child", "secret" => "Secret A", "owner_note" => "Owner A"}]
    }

    row_b = %{
      "label" => "Same",
      "entries" => [%{"public" => "Child", "secret" => "Secret B", "owner_note" => "Owner B"}]
    }

    owner_ctx = CallerContext.from_user(c.user.id, roles: ["admin"], load_grants: false)
    owner_scope = Keyword.merge(c.scope, caller_context: owner_ctx, user_id: c.user.id)

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Nested Strict Reclamp",
          "content" => %{"items" => [row_a, row_b]}
        },
        @dataset,
        owner_scope
      )

    {:ok, _} = Content.publish_document(doc_id, type, @dataset, owner_scope)

    {:ok, draft_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Nested Strict Reclamp",
          "content" => %{"items" => [row_a, row_b]}
        },
        @dataset,
        owner_scope
      )

    import Ecto.Query

    {_, _} =
      from(d in Barkpark.Content.Document,
        where: d.type == ^type and d.doc_id in [^doc_id, ^Content.draft_id(doc_id)]
      )
      |> Repo.update_all(set: [owner_id: c.user.id])

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    :sys.replace_state(view.pid, fn state ->
      edited_b = Map.put(row_b, "label", "Edited B")

      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: Map.put(state.socket.assigns.editor_form, "items", [row_a, edited_b]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["items"])
        )

      %{state | socket: socket}
    end)

    # First demotion: owner reader — hides child `secret`, keeps child `owner_note`.
    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    after_first = :sys.get_state(view.pid).socket.assigns
    assert inspect(after_first.editor_form) =~ "Owner A"
    assert inspect(after_first.editor_form) =~ "Owner B"
    refute inspect(after_first.editor_form) =~ "Secret"

    # Stricter transition: anonymous/non-owner viewer — now hides child
    # `owner_note` as well so both parent rows and their visible children match.
    stricter_viewer = CallerContext.anonymous()

    :sys.replace_state(view.pid, fn state ->
      socket =
        state.socket
        |> Phoenix.Component.assign(:desk_viewer, stricter_viewer)
        |> EditorHost.clamp_for_viewer(stricter_viewer)

      %{state | socket: socket}
    end)

    after_strict = :sys.get_state(view.pid).socket.assigns
    assert is_map(after_strict.desk_row_tags)
    refute inspect(after_strict.editor_form) =~ "Owner"
    refute inspect(after_strict.editor_form) =~ "Secret"
    refute inspect(after_strict.desk_row_tags) =~ "Owner"
    refute inspect(after_strict.desk_row_tags) =~ "Secret"

    # Remote reorder swaps [row_a, row_b] -> [row_b, row_a] in the store.
    {1, _} =
      from(d in Barkpark.Content.Document, where: d.id == ^draft_doc.id)
      |> Repo.update_all(set: [content: %{"items" => [row_b, row_a]}])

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
             Map.put(row_b, "label", "Edited B"),
             row_a
           ]
  end

  test "P2 #41: public keyed parent with unkeyed child array is not marked :new when remote update duplicates its _key",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_pub_dup_key_#{n}"
    doc_id = "dhr-p2-pub-dup-key-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Public Dup Key #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "groups",
              "title" => "Groups",
              "type" => "arrayOf",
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
                          "fields" => [%{"name" => "public", "type" => "string"}]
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

    base_group = %{
      "_key" => "g1",
      "_type" => "group",
      "name" => "Group 1",
      "entries" => [%{"public" => "Child 1"}]
    }

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Public Dup Key",
          "content" => %{"groups" => [base_group]}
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
          "title" => "Public Dup Key",
          "content" => %{"groups" => [base_group]}
        },
        @dataset,
        c.scope
      )

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)
    initial_doc = :sys.get_state(view.pid).socket.assigns.editor_doc

    renamed_group = Map.put(base_group, "name", "Group 1 Renamed")

    :sys.replace_state(view.pid, fn state ->
      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: Map.put(state.socket.assigns.editor_form, "groups", [renamed_group]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["groups"])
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

    # Remote update appends an exact copy carrying the same `_key`.
    {:ok, rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Public Dup Key",
          "content" => %{"groups" => [base_group, base_group]}
        },
        @dataset,
        c.scope
      )

    other_sender = spawn(fn -> :ok end)

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev2_doc,
        rev: rev2_doc.rev,
        event_id: (Map.get(initial_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    _ = render(view)

    after_remote = :sys.get_state(view.pid).socket.assigns
    assert after_remote.desk_row_tags.local_base_indices[["groups"]] == [0]

    promote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    restored = :sys.get_state(view.pid).socket.assigns
    assert restored.desk_viewer == nil
    assert restored.editor_form["groups"] == [renamed_group, base_group]
  end

  test "P2 #42: stricter viewer re-clamp preserves nested-private parent identity even when remote update edits child public field during swap",
       c do
    n = System.unique_integer([:positive])
    type = "dhr_p2_nested_pub_edit_#{n}"
    doc_id = "dhr-p2-nested-pub-edit-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Nested Pub Edit #{n}",
          "visibility" => "public",
          "owner_scoped" => true,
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
                    %{"name" => "label", "type" => "string"},
                    %{
                      "name" => "entries",
                      "type" => "array",
                      "of" => [
                        %{
                          "type" => "object",
                          "fields" => [
                            %{"name" => "public", "type" => "string"},
                            %{"name" => "secret", "type" => "string", "private" => true},
                            %{
                              "name" => "owner_note",
                              "type" => "string",
                              "visibility" => "owner_only"
                            }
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

    row_a = %{
      "label" => "Same",
      "entries" => [%{"public" => "Child", "secret" => "Secret A", "owner_note" => "Owner A"}]
    }

    row_b = %{
      "label" => "Same",
      "entries" => [%{"public" => "Child", "secret" => "Secret B", "owner_note" => "Owner B"}]
    }

    owner_ctx = CallerContext.from_user(c.user.id, roles: ["admin"], load_grants: false)
    owner_scope = Keyword.merge(c.scope, caller_context: owner_ctx, user_id: c.user.id)

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Nested Pub Edit",
          "content" => %{"items" => [row_a, row_b]}
        },
        @dataset,
        owner_scope
      )

    {:ok, _} = Content.publish_document(doc_id, type, @dataset, owner_scope)

    {:ok, _draft_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Nested Pub Edit",
          "content" => %{"items" => [row_a, row_b]}
        },
        @dataset,
        owner_scope
      )

    import Ecto.Query

    {_, _} =
      from(d in Barkpark.Content.Document,
        where: d.type == ^type and d.doc_id in [^doc_id, ^Content.draft_id(doc_id)]
      )
      |> Repo.update_all(set: [owner_id: c.user.id])

    {:ok, view, _} = live(c.conn, "#{c.base}/#{type};#{doc_id}")
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)
    initial_doc = :sys.get_state(view.pid).socket.assigns.editor_doc

    :sys.replace_state(view.pid, fn state ->
      edited_b = Map.put(row_b, "label", "Edited B")

      socket =
        Phoenix.Component.assign(state.socket,
          editor_form: Map.put(state.socket.assigns.editor_form, "items", [row_a, edited_b]),
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["items"])
        )

      %{state | socket: socket}
    end)

    # First demotion: owner reader — hides child `secret`, keeps child `owner_note`.
    demote!(c)

    send(view.pid, {
      :document_changed,
      %{type: type, doc_id: doc_id, workspace_id: c.ws.id, project_id: c.scope[:project_id]}
    })

    send(view.pid, :desk_refresh)
    _ = render(view)

    # Stricter transition: anonymous viewer — hides child `owner_note` too.
    stricter_viewer = CallerContext.anonymous()

    :sys.replace_state(view.pid, fn state ->
      socket =
        state.socket
        |> Phoenix.Component.assign(:desk_viewer, stricter_viewer)
        |> EditorHost.clamp_for_viewer(stricter_viewer)

      %{state | socket: socket}
    end)

    after_strict = :sys.get_state(view.pid).socket.assigns
    assert is_map(after_strict.desk_row_tags)
    refute inspect(after_strict.desk_row_tags) =~ "Owner"
    refute inspect(after_strict.desk_row_tags) =~ "Secret"

    # Remote update swaps [row_a, row_b] -> [row_b_pub_changed, row_a] AND
    # edits row_b's child's PUBLIC field while leaving both hidden fields intact.
    row_b_pub_changed = %{
      "label" => "Same",
      "entries" => [
        %{"public" => "Child Updated", "secret" => "Secret B", "owner_note" => "Owner B"}
      ]
    }

    # 1. Direct promotion merge (no intervening :doc_updated) keeps remote order,
    # remote child public edit, local rename, and both hidden child fields.
    clamped_rev2 =
      Barkpark.Content.Envelope.redact(
        %{"items" => [row_b_pub_changed, row_a]},
        after_strict.editor_schema,
        stricter_viewer,
        c.user.id
      )["items"]

    direct_base =
      Content.doc_to_form(
        after_strict.editor_store_doc || after_strict.editor_doc,
        after_strict.editor_schema
      )["items"]

    direct_merged =
      BarkparkWeb.Studio.Desk.ViewerRestore.ListMerge.merge_list(
        [row_b_pub_changed, row_a],
        clamped_rev2,
        after_strict.editor_form["items"],
        direct_base,
        ["items"],
        after_strict.desk_row_tags
      )

    assert direct_merged == [Map.put(row_b_pub_changed, "label", "Edited B"), row_a]

    # 2. Live :doc_updated rebase while still under the stricter viewer maps the
    # edited parent to its swapped base index (0, not :new) and promotes cleanly
    # to 2 rows with both nested hidden fields intact.
    {:ok, rev2_doc} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(doc_id),
          "title" => "Nested Pub Edit",
          "content" => %{"items" => [row_b_pub_changed, row_a]}
        },
        @dataset,
        owner_scope
      )

    other_sender = spawn(fn -> :ok end)

    send(view.pid, {
      :doc_updated,
      %{
        sender: other_sender,
        doc: rev2_doc,
        rev: rev2_doc.rev,
        event_id: (Map.get(initial_doc, :event_id) || 0) + 10,
        project_id: c.scope[:project_id]
      }
    })

    _ = render(view)

    after_remote = :sys.get_state(view.pid).socket.assigns
    assert after_remote.desk_row_tags.local_base_indices[["items"]] == [1, 0]
    refute inspect(after_remote.desk_row_tags) =~ "Owner"
    refute inspect(after_remote.desk_row_tags) =~ "Secret"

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
             row_a,
             Map.put(row_b, "label", "Edited B")
           ]
  end
end
