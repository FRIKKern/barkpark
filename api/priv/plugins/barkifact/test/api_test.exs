defmodule Barkpark.Plugins.Barkifact.ApiTest do
  use BarkparkWeb.ConnCase, async: false

  # Plugins-off: these requests exercise Barkifact's registered routes.
  @moduletag :requires_plugins

  # @impacted-by lib/barkpark/auth/publish_permission.ex
  # @impacted-by lib/barkpark/content/live_write_gate.ex

  # Every Barkifact write changes a published page, so a token needs `publish`
  # beside `write` (Barkpark.Auth.PublishPermission).
  @publisher ["read", "write", "publish"]

  alias Barkpark.{Accounts, Auth, Content, Repo, Tenancy}

  alias Barkpark.Content.{
    Document,
    DocumentAccess,
    Edge,
    EventLog,
    Graph,
    MutationEvent,
    Revision,
    Validation
  }

  alias Barkpark.Plugins.{Bootstrap, Registry}
  alias Barkpark.Sync.{DeadLetter, PushConflict}
  alias Barkpark.Tenancy.WorkspaceBundle
  alias Barkpark.Tenancy.WorkspaceBundle.Archive
  alias BarkparkWeb.Studio.PaneBuilder
  alias Barkpark.Plugins.Barkifact
  alias Barkpark.Tenancy.{Role, RolePermission}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  import Ecto.Query
  import Barkpark.Plugins.Barkifact.WebHelpers, only: [confirm_delete: 2, read_file_response: 1]

  import Barkpark.TenancyFixtures,
    only: [create_workspace!: 0, create_project!: 1, ensure_default_scope!: 0]

  setup do
    workspace = create_workspace!()
    project = create_project!(workspace)
    {:ok, dataset} = Tenancy.create_dataset(project, %{slug: "production", name: "Production"})
    token = token!(workspace, ["read", "write", "admin"])

    %{
      workspace: workspace,
      project: project,
      dataset: dataset,
      token: token,
      root: root(workspace, project)
    }
  end

  test "every route returns the same 404 when the workspace has the default setting", ctx do
    id = String.duplicate("a", 22)

    requests = [
      {:post, ctx.root},
      {:get, ctx.root},
      {:get, ctx.root <> "/" <> id},
      {:put, ctx.root <> "/" <> id},
      {:delete, ctx.root <> "/" <> id},
      {:post, ctx.root <> "/" <> id <> "/rollback"},
      {:get, ctx.root <> "/" <> id <> "/versions"},
      {:get, ctx.root <> "/" <> id <> "/files"}
    ]

    bodies =
      for {method, path} <- requests, token <- [ctx.token, nil] do
        request(method, path, token) |> json_response(404)
      end

    assert [_] = Enum.uniq(bodies)
  end

  describe "with Barkifact enabled" do
    setup %{workspace: workspace} do
      set_enabled!(workspace, true)
      :ok
    end

    test "publishes a document directly and returns the first title and file metadata", ctx do
      entry = "<TiTle> First title </TiTle><title>Second title</title>"
      file = file("notes/hello.txt", "blå")

      receipt =
        publish(ctx, %{
          "entry" => entry,
          "description" => "A short note",
          "icon" => "star",
          "files" => [file],
          "capabilities" => %{"db" => %{"read" => ["post"]}},
          "contract" => %{"version" => "2.1.0"},
          "typeRef" => "example"
        })

      assert receipt["id"] =~ ~r/\A[A-Za-z0-9_-]{22}\z/
      assert receipt["title"] == "First title"
      assert receipt["description"] == "A short note"
      assert receipt["icon"] == "star"
      assert receipt["visibility"] == "private"
      assert {:ok, _, _} = DateTime.from_iso8601(receipt["createdAt"])
      assert {:ok, _, _} = DateTime.from_iso8601(receipt["updatedAt"])

      assert receipt["files"] == [
               %{
                 "path" => "index.html",
                 "contentType" => "text/html",
                 "size" => byte_size(entry)
               },
               Map.delete(file, "text")
             ]

      doc = Repo.get_by!(Document, doc_id: receipt["id"], dataset_id: ctx.dataset.id)
      assert doc.type == "barkifact"
      assert doc.status == "published"
      assert doc.plugin_managed
      assert Repo.get_by!(Revision, document_id: doc.id).plugin_managed

      assert Repo.get_by!(MutationEvent, doc_id: doc.doc_id, dataset_id: ctx.dataset.id).plugin_managed

      assert doc.rev == receipt["rev"]
      assert doc.workspace_id == ctx.workspace.id
      assert doc.project_id == ctx.project.id
      refute Repo.get_by(Document, doc_id: "drafts." <> doc.doc_id, dataset_id: ctx.dataset.id)

      read = request(:get, item(ctx, receipt), ctx.token) |> json_response(200)
      assert read["entry"] == entry
      assert read["files"] == [file]
      assert read["capabilities"] == %{"db" => %{"read" => ["post"]}}
      assert read["contract"] == %{"version" => "2.1.0"}
      assert read["typeRef"] == "example"
      assert read["rev"] == doc.rev
      assert read["visibility"] == "private"

      [version] = versions(ctx, receipt)
      assert version["rev"] == doc.rev
      assert version["action"] == "publish"
      assert version["title"] == receipt["title"]
      assert version["actor"]["kind"] == "api_token"
      assert {:ok, _, _} = DateTime.from_iso8601(version["inserted_at"])
    end

    test "requires dotted string contract versions on create and update", ctx do
      ensure_default_scope!()
      assert {:ok, 1} = Bootstrap.install_by_name("barkifact")

      entry = "<title>Contract version</title>"
      receipt = publish(ctx, %{"entry" => entry, "contract" => %{"version" => "2.1.0"}})
      path = item(ctx, receipt)

      for contract <- [
            %{"version" => 1},
            %{"version" => "1.0"},
            %{"version" => "1.0.0\n"},
            %{},
            []
          ] do
        request(:post, ctx.root, ctx.token, %{"entry" => entry, "contract" => contract})
        |> json_response(422)

        request(:put, path, ctx.token, %{"ifRev" => receipt["rev"], "contract" => contract})
        |> json_response(422)
      end

      assert {:ok, schema} =
               Content.get_schema("barkifact", ctx.dataset.slug,
                 workspace_id: ctx.workspace.id,
                 project_id: ctx.project.id
               )

      doc = Repo.get_by!(Document, doc_id: receipt["id"], dataset_id: ctx.dataset.id)
      assert doc.rev == receipt["rev"]
      assert doc.content["contract"] == %{"version" => "2.1.0"}

      request(:put, path, ctx.token, %{"ifRev" => doc.rev, "contract" => %{"version" => "3.0.1"}})
      |> json_response(200)

      defaulted = publish(ctx, %{"entry" => entry, "contract" => nil})
      rows = Repo.all(from(d in Document, where: d.dataset_id == ^ctx.dataset.id))

      assert Map.new(rows, &{&1.doc_id, &1.content["contract"]["version"]}) ==
               %{receipt["id"] => "3.0.1", defaulted["id"] => "1.0.0"}

      for row <- rows do
        assert {:ok, _} = Validation.validate(row.content, row.title, schema)
      end
    end

    test "keeps an inherited legacy contract when editing the title", ctx do
      receipt = publish(ctx, %{"entry" => "<title>Before</title>"})
      doc = Repo.get_by!(Document, doc_id: receipt["id"], dataset_id: ctx.dataset.id)
      legacy = %{"version" => 1}

      doc
      |> Ecto.Changeset.change(content: Map.put(doc.content, "contract", legacy))
      |> Repo.update!()

      path = item(ctx, receipt)

      updated =
        request(:put, path, ctx.token, %{"ifRev" => receipt["rev"], "title" => "After"})
        |> json_response(200)

      assert updated["title"] == "After"
      assert Repo.reload!(doc).content["contract"] == legacy

      request(:put, path, ctx.token, %{"ifRev" => updated["rev"], "contract" => legacy})
      |> json_response(422)
    end

    test "normalises parameterised inline file MIME types to the stored schema", ctx do
      inline = file("note.txt", "hello", "text/plain; charset=utf-8")
      receipt = publish(ctx, %{"entry" => "<title>Files</title>", "files" => [inline]})
      doc = Repo.get_by!(Document, doc_id: receipt["id"], dataset_id: ctx.dataset.id)
      [schema] = Barkifact.register_schemas(dataset: ctx.dataset.slug)

      assert {:ok, _} = Validation.validate(doc.content, doc.title, schema)
      index = file("index.html", "<title>Files</title>", "text/html")
      assert doc.content["files"] == [index, %{inline | "contentType" => "text/plain"}]
      assert List.last(receipt["files"])["contentType"] == "text/plain"
    end

    test "publishes entry-only HTML that validates against the installed schema", ctx do
      entry = "<main>Hällo</main>"
      title = "Entry-only artifact"
      receipt = publish(ctx, %{"entry" => entry, "title" => title})
      doc = Repo.get_by!(Document, doc_id: receipt["id"], dataset_id: ctx.dataset.id)
      [schema] = Barkifact.register_schemas(dataset: ctx.dataset.slug)

      assert {:ok, _} = Validation.validate(doc.content, doc.title, schema)
      assert doc.content["files"] == [file("index.html", entry, "text/html")]
      assert doc.content["contract"] == %{"version" => "1.0.0"}

      path = item(ctx, receipt)
      detail = request(:get, path, ctx.token) |> json_response(200)
      assert detail["entry"] == entry
      assert detail["files"] == []

      metadata = %{
        "path" => "index.html",
        "contentType" => "text/html",
        "size" => byte_size(entry)
      }

      assert receipt["files"] == [metadata]

      assert %{"untrusted" => true, "barkifacts" => [listed]} =
               request(:get, ctx.root, ctx.token) |> json_response(200)

      assert listed == Map.drop(receipt, ~w(untrusted notice))

      edited = "<main>Updated</main>"

      updated =
        request(:put, path, ctx.token, %{"entry" => edited, "ifRev" => receipt["rev"]})
        |> json_response(200)

      assert updated["title"] == title
      assert updated["files"] == [%{metadata | "size" => byte_size(edited)}]
      doc = Repo.reload!(doc)
      assert {:ok, _} = Validation.validate(doc.content, doc.title, schema)
      assert doc.content["files"] == [file("index.html", edited, "text/html")]
    end

    test "version history uses the same snapshot as the visibility check", ctx do
      view_token = token!(ctx.workspace, ["read"], "member")

      receipt =
        publish(ctx, %{"entry" => "<title>Shared revision</title>", "visibility" => "workspace"})

      path = item(ctx, receipt)
      handler = {__MODULE__, make_ref()}
      test_pid = self()

      # Republish after the document query completes, before any following history query.
      :ok =
        :telemetry.attach(
          handler,
          [:barkpark, :repo, :query],
          fn _, _, metadata, _ ->
            case metadata do
              %{source: "documents", params: params, query: "SELECT " <> _, result: {:ok, _}}
              when self() == test_pid ->
                if receipt["id"] in params do
                  :telemetry.detach(handler)

                  updated =
                    request(:put, path, ctx.token, %{
                      "ifRev" => receipt["rev"],
                      "title" => "Private revision",
                      "visibility" => "private"
                    })
                    |> json_response(200)

                  send(test_pid, {:private_revision, updated["rev"]})
                end

              _ ->
                :ok
            end
          end,
          nil
        )

      on_exit(fn -> :telemetry.detach(handler) end)

      history = request(:get, path <> "/versions", view_token) |> json_response(200)
      assert_received {:private_revision, private_rev}
      assert [%{"rev" => ^private_rev}, _] = versions(ctx, receipt)
      assert Enum.map(history["versions"], & &1["title"]) == ["Shared revision"]
      request(:get, path <> "/versions", view_token) |> json_response(404)
    end

    test "the ownership migration protects legacy documents and history with an empty policy registry",
         ctx do
      receipt = publish(ctx, %{"entry" => "<title>Legacy page</title>"})
      deleted = publish(ctx, %{"entry" => "<title>Deleted legacy page</title>"})
      confirm_delete(ctx, deleted) |> html_response(200)

      doc = Repo.get_by!(Document, doc_id: receipt["id"], dataset_id: ctx.dataset.id)
      revision = Repo.get_by!(Revision, document_id: doc.id)
      event = Repo.get_by!(MutationEvent, doc_id: doc.doc_id, dataset_id: ctx.dataset.id)
      deleted_revision = Repo.get_by!(Revision, doc_id: deleted["id"], action: "publish")
      deleted_event = Repo.get_by!(MutationEvent, doc_id: deleted["id"], mutation: "delete")

      visible_docs =
        for slug <- ["migration-before", "migration-after"] do
          Repo.insert!(%Document{
            doc_id: slug,
            type: "post",
            dataset: doc.dataset,
            dataset_id: doc.dataset_id,
            project_id: doc.project_id,
            workspace_id: doc.workspace_id,
            title: slug,
            rev: Ecto.UUID.generate()
          })
        end

      [outgoing, incoming] = visible_docs

      for {from, to} <- [{outgoing, doc}, {doc, incoming}, {outgoing, incoming}] do
        Repo.insert!(%Edge{from_id: from.id, to_id: to.id, kind: "references"})
      end

      Repo.query!("SET CONSTRAINTS ALL IMMEDIATE")

      for table <- ~w(documents revisions mutation_events) do
        Repo.query!("ALTER TABLE #{table} DROP COLUMN plugin_managed")
      end

      without_managed_type_registry()
      migration = Barkpark.Repo.Migrations.AddPluginManagedToContent

      unless Code.ensure_loaded?(migration) do
        Code.require_file("priv/repo/migrations/20261208090000_add_plugin_managed_to_content.exs")
      end

      Ecto.Migration.Runner.run(
        Repo,
        Repo.config(),
        20_261_208_090_000,
        migration,
        :forward,
        :up,
        :up,
        log: false
      )

      assert Repo.reload!(doc).plugin_managed
      assert Repo.reload!(revision).plugin_managed
      assert Repo.reload!(event).plugin_managed
      assert Repo.reload!(deleted_revision).plugin_managed
      assert Repo.reload!(deleted_event).plugin_managed

      refute Repo.exists?(from(e in Edge, where: e.from_id == ^doc.id or e.to_id == ^doc.id))
      assert Repo.get_by!(Edge, from_id: outgoing.id, to_id: incoming.id)

      assert_hidden_from_generic_reads(ctx, receipt, ctx.token)

      base = "/w/#{ctx.workspace.slug}/p/#{ctx.project.slug}/v1/data"

      for snapshot <- [revision, deleted_revision] do
        assert %{"revisions" => []} =
                 request(
                   :get,
                   base <> "/history/production/barkifact/" <> snapshot.doc_id,
                   ctx.token
                 )
                 |> json_response(200)

        request(:get, base <> "/revision/production/" <> snapshot.id, ctx.token)
        |> json_response(404)
      end

      assert EventLog.replay_since("production", 0, ctx.workspace.id) |> Enum.to_list() == []
    end

    test "a pre-ownership bundle restores managed documents and orphaned snapshots privately",
         ctx do
      receipt = publish(ctx, %{"entry" => "<title>Restored legacy payload</title>"})
      deleted = publish(ctx, %{"entry" => "<title>Deleted legacy payload</title>"})
      confirm_delete(ctx, deleted) |> html_response(200)

      assert {:ok, bundle} = WorkspaceBundle.export(ctx.workspace.id, profile: :full)
      legacy = bundle_without_ownership(bundle)

      assert {:ok, _} = Tenancy.delete_workspace(ctx.workspace)
      without_managed_type_registry()
      assert {:ok, _} = WorkspaceBundle.import_bundle(legacy, mode: :merge)

      assert Repo.get_by!(Document, workspace_id: ctx.workspace.id, doc_id: receipt["id"]).plugin_managed

      for doc_id <- [receipt["id"], deleted["id"]], schema <- [Revision, MutationEvent] do
        rows =
          Repo.all(
            from r in schema, where: r.doc_id == ^doc_id and r.workspace_id == ^ctx.workspace.id
          )

        assert rows != []
        assert Enum.all?(rows, & &1.plugin_managed)
      end

      assert_hidden_from_generic_reads(ctx, receipt, ctx.token)
      assert EventLog.replay_since("production", 0, ctx.workspace.id) |> Enum.to_list() == []

      base = "/w/#{ctx.workspace.slug}/p/#{ctx.project.slug}/v1/data"

      assert %{"revisions" => []} =
               request(:get, base <> "/history/production/barkifact/" <> deleted["id"], ctx.token)
               |> json_response(200)
    end

    for state <- [:disabled, :unloaded], table <- ~w(sync_push_conflicts sync_dead_letters) do
      test "full export omits managed snapshots from #{table} when the plugin is #{state}", ctx do
        receipt = publish(ctx, %{"entry" => "<title>managed-sync-snapshot</title>"})
        event = Repo.get_by!(MutationEvent, workspace_id: ctx.workspace.id, doc_id: receipt["id"])

        for {id, type, doc_id, payload} <- [
              {event.id, event.type, event.doc_id, event.document},
              {event.id + 1, event.type, "deleted",
               %{"_type" => event.type, "title" => "orphaned-sync-snapshot"}},
              {event.id + 2, "post", "public",
               %{"_type" => "post", "title" => "public-sync-snapshot"}}
            ] do
          assert :ok =
                   PushConflict.record(ctx.workspace.id, "remote", "production", id, %{
                     doc_id: doc_id,
                     type: type,
                     local_document: payload,
                     kind: "rev_mismatch"
                   })

          assert 1 =
                   DeadLetter.record_failure(
                     ctx.workspace.id,
                     "remote",
                     "production",
                     id,
                     %{"type" => type, "document" => payload},
                     :invalid
                   )
        end

        case unquote(state) do
          :disabled -> set_enabled!(ctx.workspace, false)
          :unloaded -> without_managed_type_registry()
        end

        assert {:ok, bundle} = WorkspaceBundle.export(ctx.workspace.id, profile: :full)
        {_manifest, dumps} = Archive.unpack(bundle)

        dump = dumps[unquote(table)]
        assert dump =~ "public-sync-snapshot"
        refute dump =~ "managed-sync-snapshot"
        refute dump =~ "orphaned-sync-snapshot"
      end
    end

    test "Studio graph lookup resolves a managed document like a missing id", ctx do
      receipt = publish(ctx, %{"entry" => "<title>Hidden graph root</title>"})
      scope = [workspace_id: ctx.workspace.id, project_id: ctx.project.id]

      without_managed_type_registry()

      assert Graph.resolve_doc(receipt["id"], "production", scope) == nil

      assert PaneBuilder.walk_path(["graph", receipt["id"]], 0, nil, [], nil, "production", scope) ==
               {[], nil}
    end

    test "published graph traversal returns no root or nodes for a managed document UUID", ctx do
      receipt = publish(ctx, %{"entry" => "<title>Hidden traversal root</title>"})
      doc = Repo.get_by!(Document, doc_id: receipt["id"], dataset_id: ctx.dataset.id)
      opts = [dataset: "production", workspace_id: ctx.workspace.id, project_id: ctx.project.id]

      assert %{root: nil, nodes: [], edges: [], dependents: []} = Graph.traverse(doc.id, opts)
    end

    for state <- [:disabled, :unloaded], profile <- ["", "?profile=full"] do
      test "workspace export #{inspect(profile)} omits documents and snapshots when #{state}",
           ctx do
        marker = "private-bundle-payload"
        receipt = publish(ctx, %{"entry" => "<title>#{marker}</title>"})
        deleted = publish(ctx, %{"entry" => "<title>#{marker}-deleted</title>"})
        confirm_delete(ctx, deleted) |> html_response(200)

        case unquote(state) do
          :disabled -> set_enabled!(ctx.workspace, false)
          :unloaded -> without_managed_type_registry()
        end

        path = "/api/workspaces/#{ctx.workspace.slug}/export" <> unquote(profile)
        conn = scoped_conn() |> authenticate(ctx.token) |> get(path)
        {_manifest, dumps} = conn |> response(200) |> Archive.unpack()

        for table <- ~w(documents revisions mutation_events) do
          refute dumps[table] =~ marker
          refute dumps[table] =~ receipt["id"]
          refute dumps[table] =~ deleted["id"]
        end
      end
    end

    for {method, suffix, spec_suffix} <- [
          {:post, "", ""},
          {:put, "/" <> String.duplicate("a", 22), "/{id}"}
        ] do
      test "malformed JSON on #{method} returns the documented 400", ctx do
        conn =
          scoped_conn()
          |> authenticate(ctx.token)
          |> put_req_header("content-type", "application/json")
          |> dispatch(BarkparkWeb.Endpoint, unquote(method), ctx.root <> unquote(suffix), "{")

        assert %{"error" => %{"code" => code, "message" => "invalid request body"}} =
                 json_response(conn, 400)

        operation = "/w/{workspace_slug}/p/{project_slug}/v1/barkifacts" <> unquote(spec_suffix)

        schema =
          get_in(Barkpark.Api.OpenApi.spec(), [
            "paths",
            operation,
            unquote(Atom.to_string(method)),
            "responses",
            "400",
            "content",
            "application/json",
            "schema"
          ])

        assert get_in(schema, ["properties", "error", "properties", "code", "const"]) == code
      end
    end

    test "generic query and get hide private payloads from workspace viewers", ctx do
      owner = token!(ctx.workspace, @publisher, "member")
      role = Repo.insert!(%Role{name: "viewer", workspace_id: ctx.workspace.id})
      Repo.insert!(%RolePermission{role_id: role.id, action: "read"})
      viewer = token!(ctx.workspace, ["read"], "viewer")
      entry = "<title>Private</title><p>Owner HTML</p>"
      inline_file = file("private.txt", "Owner file")
      receipt = publish(%{ctx | token: owner}, %{"entry" => entry, "files" => [inline_file]})

      # Rows created before the policy migration have no per-row marker.
      doc = Repo.get_by!(Document, doc_id: receipt["id"], dataset_id: ctx.dataset.id)
      doc |> Ecto.Changeset.change(plugin_managed: false) |> Repo.update!()

      for enabled <- [true, false] do
        set_enabled!(ctx.workspace, enabled)
        assert_hidden_from_generic_reads(ctx, receipt, viewer)
      end

      set_enabled!(ctx.workspace, true)

      for credential <- [owner, ctx.token] do
        details = request(:get, item(ctx, receipt), credential) |> json_response(200)
        assert details["entry"] == entry
        assert details["files"] == [inline_file]
      end
    end

    test "generic patch cannot change another owner's document", ctx do
      assert_generic_write_denied(ctx, fn id ->
        %{"patch" => %{"id" => id, "type" => "barkifact", "set" => %{"entry" => "changed"}}}
      end)
    end

    test "generic delete cannot remove another owner's document", ctx do
      assert_generic_write_denied(ctx, fn id ->
        %{"delete" => %{"id" => id, "type" => "barkifact"}}
      end)
    end

    test "disabling the workspace hides existing documents even from owners and admins", ctx do
      owner = token!(ctx.workspace, @publisher, "member")

      receipt =
        publish(%{ctx | token: owner}, %{
          "entry" => "<title>Workspace page</title>",
          "visibility" => "workspace"
        })

      set_enabled!(ctx.workspace, false)

      for credential <- [owner, ctx.token] do
        assert_hidden_from_generic_reads(ctx, receipt, credential)
        request(:get, ctx.root, credential) |> json_response(404)
        request(:get, item(ctx, receipt), credential) |> json_response(404)

        generic_mutation(ctx, credential, %{"delete" => %{"id" => receipt["id"]}})
        |> json_response(404)

        request(:delete, item(ctx, receipt), credential) |> json_response(404)
      end

      set_enabled!(ctx.workspace, true)

      updated =
        request(:put, item(ctx, receipt), owner, %{
          "ifRev" => receipt["rev"],
          "title" => "Updated"
        })
        |> json_response(200)

      assert updated["title"] == "Updated"
      confirm_delete(ctx, updated) |> html_response(200)
    end

    test "publishes both declared capability shapes and stores schema-valid content", ctx do
      [schema] = Barkifact.register_schemas(dataset: "production")

      for capabilities <- [%{"capabilities" => ["db"], "db" => %{"read" => ["post"]}}, ["db"]] do
        receipt =
          publish(ctx, %{
            "entry" => "<title>Capabilities</title>",
            "capabilities" => capabilities,
            "contract" => %{"version" => "1.0.0"},
            "files" => [file("readme.txt", "text")]
          })

        doc = Repo.get_by!(Document, doc_id: receipt["id"], dataset_id: ctx.dataset.id)
        assert doc.content["capabilities"] == capabilities
        assert {:ok, _} = Validation.validate(doc.content, doc.title, schema)
      end
    end

    test "rejects undeclared or malformed capabilities on publish and update", ctx do
      entry = "<title>Capabilities</title>"
      receipt = publish(ctx, %{"entry" => entry})

      for invalid <- [
            ["unknown"],
            ["db", "db"],
            [42],
            "db",
            %{"unknown" => true},
            %{"capabilities" => ["unknown"]},
            %{"db" => %{"read" => [" "]}},
            %{"db" => %{"delete" => ["post"]}}
          ] do
        request(:post, ctx.root, ctx.token, %{"entry" => entry, "capabilities" => invalid})
        |> json_response(422)

        request(:put, item(ctx, receipt), ctx.token, %{
          "ifRev" => receipt["rev"],
          "capabilities" => invalid
        })
        |> json_response(422)
      end
    end

    test "preserves stored legacy capabilities on an entry-only update", ctx do
      receipt = publish(ctx, %{"entry" => "<title>Legacy capabilities</title>"})
      doc = Repo.get_by!(Document, doc_id: receipt["id"], dataset_id: ctx.dataset.id)
      legacy = %{"network" => true, "capabilities" => ["network", "db"]}

      doc
      |> Ecto.Changeset.change(content: Map.put(doc.content, "capabilities", legacy))
      |> Repo.update!()

      path = item(ctx, receipt)

      updated =
        request(:put, path, ctx.token, %{
          "ifRev" => receipt["rev"],
          "entry" => "<title>Edited</title>"
        })
        |> json_response(200)

      assert updated["title"] == "Edited"
      assert Repo.reload!(doc).content["capabilities"] == legacy

      assert request(:get, path, ctx.token) |> json_response(200) |> Map.fetch!("capabilities") ==
               legacy

      request(:put, path, ctx.token, %{"ifRev" => updated["rev"], "capabilities" => legacy})
      |> json_response(422)

      request(:put, path, ctx.token, %{"ifRev" => updated["rev"], "capabilities" => ["db"]})
      |> json_response(200)

      assert Repo.reload!(doc).content["capabilities"] == ["db"]
    end

    test "stores the explicit title when the entry also has a title", ctx do
      receipt =
        publish(ctx, %{"entry" => "<title>HTML title</title>", "title" => " Caller title "})

      doc = Repo.get_by!(Document, doc_id: receipt["id"], dataset_id: ctx.dataset.id)

      assert receipt["title"] == "Caller title"
      assert doc.title == "Caller title"
    end

    test "publishes with an explicit title when the HTML title exceeds 255 characters", ctx do
      entry = "<title>" <> String.duplicate("x", 256) <> "</title>"

      request(:post, ctx.root, ctx.token, %{"entry" => entry}) |> json_response(422)
      assert publish(ctx, %{"entry" => entry, "title" => "Short title"})["title"] == "Short title"
    end

    test "uses the first nonblank HTML title within 8192 bytes when title is omitted", ctx do
      entry = "<title>  </title><title>First</title><title>Second</title>"
      assert publish(ctx, %{"entry" => entry})["title"] == "First"

      for entry <- [
            "<title>  </title>",
            String.duplicate("å", 4096) <> "<title>Too late</title>",
            String.duplicate(" ", 8190) <> "<title>Cut off</title>"
          ] do
        assert publish(ctx, %{"entry" => entry, "title" => "Fallback"})["title"] == "Fallback"
        request(:post, ctx.root, ctx.token, %{"entry" => entry}) |> json_response(422)
      end

      assert publish(ctx, %{"entry" => String.duplicate(" ", 8173) <> "<title>Here</title>"})[
               "title"
             ] == "Here"

      for attrs <- [
            %{"entry" => "<main>Hello</main>"},
            %{"entry" => "<title> </title>", "title" => " "}
          ] do
        request(:post, ctx.root, ctx.token, attrs) |> json_response(422)
      end
    end

    test "ignores unfinished title end tags within the scan window", ctx do
      unfinished = ~s(<title>Candidate</title data-x=">)

      for entry <- [unfinished, unfinished <> String.duplicate("x", 8192) <> ~s(">)] do
        assert publish(ctx, %{"entry" => entry, "title" => "Fallback"})["title"] == "Fallback"
        request(:post, ctx.root, ctx.token, %{"entry" => entry}) |> json_response(422)
      end

      complete = unfinished <> ~s(">)
      assert publish(ctx, %{"entry" => complete, "title" => "Fallback"})["title"] == "Fallback"
      assert publish(ctx, %{"entry" => complete, "title" => " "})["title"] == "Candidate"
    end

    test "ignores HTML comments when extracting a title", ctx do
      commented = "<!-- <title>Fake</title> -->"
      assert publish(ctx, %{"entry" => commented <> "<title>Real</title>"})["title"] == "Real"

      assert publish(ctx, %{"entry" => commented, "title" => "Fallback"})["title"] == "Fallback"

      for entry <- [commented, "<!-- <title>Unclosed</title>"] do
        response = request(:post, ctx.root, ctx.token, %{"entry" => entry})
        assert %{"error" => %{"message" => "title is required"}} = json_response(response, 422)
      end

      padding = "<!--" <> String.duplicate(" ", 8192) <> "-->"

      for entry <- [
            padding <> "<title>Outside the scan</title>",
            "<title>" <> String.duplicate("x", 8178) <> "</title>"
          ] do
        response = request(:post, ctx.root, ctx.token, %{"entry" => entry})
        assert %{"error" => %{"message" => "title is required"}} = json_response(response, 422)
      end
    end

    test "ignores titles inside scripts, styles and nested templates", ctx do
      fragments = [
        ~s(<SCRIPT data-value=">">const example = "<title>Script</title>";</SCRIPT>),
        ~s(<style>.example::after { content: "<title>Style</title>" }</style>),
        "<template><template><title>Inner</title></template><title>Outer</title></template>"
      ]

      for fragment <- fragments do
        assert publish(ctx, %{"entry" => fragment <> "<title>Real</title>"})["title"] == "Real"
        request(:post, ctx.root, ctx.token, %{"entry" => fragment}) |> json_response(422)
      end

      for tag <- ["script", "style", "template"] do
        entry = "<#{tag}><title>Unclosed</title>"
        request(:post, ctx.root, ctx.token, %{"entry" => entry}) |> json_response(422)
      end
    end

    test "ignores template end tags inside raw text and RCDATA", ctx do
      for tag <- ~w(textarea title script style xmp iframe noframes) ++ ["no" <> "embed"] do
        entry =
          "<template><#{tag}></template><title>Hidden</title></#{tag}></template><title>Real</title>"

        assert publish(ctx, %{"entry" => entry})["title"] == "Real", "inside <#{tag}>"
      end

      entry =
        "<template><plaintext></template><title>Hidden</title></plaintext><title>Real</title>"

      request(:post, ctx.root, ctx.token, %{"entry" => entry}) |> json_response(422)
    end

    test "accepts seated account sessions and enforces membership, write roles and CSRF", ctx do
      member_session = session!(ctx.workspace, "member")
      member = {:session, member_session}
      admin = {:session, session!(ctx.workspace, "admin")}
      viewer_role = Repo.insert!(%Role{name: "viewer", workspace_id: ctx.workspace.id})
      Repo.insert!(%RolePermission{role_id: viewer_role.id, action: "read"})
      viewer = {:session, session!(ctx.workspace, "viewer")}
      outsider = {:session, session!(create_workspace!(), "owner")}
      entry = %{"entry" => "<title>Session publish</title>"}

      assert %{"error" => %{"code" => "csrf_required"}} =
               request(:post, ctx.root, {:cookie, member_session}, entry) |> json_response(403)

      receipt = request(:post, ctx.root, member, entry) |> json_response(201)
      path = item(ctx, receipt)

      assert request(:get, path, member) |> json_response(200)
      assert request(:get, path, admin) |> json_response(200)
      request(:get, path, viewer) |> json_response(404)
      request(:get, ctx.root, outsider) |> json_response(403)

      assert [%{"actor" => %{"kind" => "user"}}] =
               request(:get, path <> "/versions", member)
               |> json_response(200)
               |> Map.fetch!("versions")

      update = %{"ifRev" => receipt["rev"], "visibility" => "workspace"}
      request(:put, path, member_session, update) |> json_response(200)
      request(:get, path, viewer) |> json_response(200)
      request(:post, ctx.root, viewer, entry) |> json_response(403)
      request(:put, path, viewer, update) |> json_response(403)
      request(:delete, path, viewer) |> json_response(403)

      other_project = create_project!(create_workspace!())
      request(:get, root(ctx.workspace, other_project), member) |> json_response(404)
      request(:delete, path, admin) |> json_response(202)

      set_enabled!(ctx.workspace, false)
      request(:get, ctx.root, member) |> json_response(404)
    end

    test "routes unbound tokens and sessions by query dataset and keeps bound tokens pinned",
         ctx do
      {:ok, staging} = Tenancy.create_dataset(ctx.project, %{slug: "staging", name: "Staging"})
      member = {:session, session!(ctx.workspace, "member")}
      bound = token!(ctx.workspace, @publisher, "member", dataset: "staging")
      staging_root = ctx.root <> "?dataset=staging"
      entry = %{"entry" => "<title>Staging</title>", "visibility" => "workspace"}

      for credential <- [ctx.token, member, bound] do
        receipt = request(:post, staging_root, credential, entry) |> json_response(201)
        assert Repo.get_by!(Document, doc_id: receipt["id"]).dataset_id == staging.id
        path = item(ctx, receipt)

        for reader <- [ctx.token, member, bound] do
          assert request(:get, path <> "?dataset=staging", reader) |> json_response(200)
        end

        assert request(:get, path, bound) |> json_response(200)
        request(:get, path, ctx.token) |> json_response(404)
        request(:get, path, member) |> json_response(404)
        request(:get, path <> "?dataset=production", bound) |> json_response(403)
      end

      request(
        :post,
        ctx.root <> "?dataset=production",
        bound,
        Map.put(entry, "dataset", "staging")
      )
      |> json_response(403)

      request(:get, ctx.root <> "?dataset[]=staging", bound) |> json_response(403)
      request(:get, ctx.root <> "?dataset[]=staging", member) |> json_response(404)
      request(:get, ctx.root <> "?dataset=missing", ctx.token) |> json_response(404)
    end

    test "lists the most recent changes first and continues from the cursor", ctx do
      first = publish(ctx, %{"entry" => "<title>First</title>"})
      second = publish(ctx, %{"entry" => "<title>Second</title>"})
      third = publish(ctx, %{"entry" => "<title>Third</title>"})

      page = request(:get, ctx.root <> "?limit=2", ctx.token) |> json_response(200)
      assert Enum.map(page["barkifacts"], & &1["id"]) == [third["id"], second["id"]]
      assert is_binary(page["nextCursor"])

      path = ctx.root <> "?" <> URI.encode_query(%{"limit" => 2, "cursor" => page["nextCursor"]})
      page = request(:get, path, ctx.token) |> json_response(200)
      assert Enum.map(page["barkifacts"], & &1["id"]) == [first["id"]]
      assert page["nextCursor"] == nil

      request(:get, ctx.root <> "?cursor=invalid", ctx.token) |> json_response(422)
      request(:get, ctx.root <> "?limit=101", ctx.token) |> json_response(422)
    end

    test "list projects receipts in SQL without returning HTML or inline file text", ctx do
      entry = "<title>Payload</title>" <> String.duplicate("html å ", 10_000)
      inline_file = file("large.txt", String.duplicate("file ø ", 7_000))

      receipt =
        publish(ctx, %{
          "entry" => entry,
          "description" => "Receipt description",
          "icon" => "star",
          "files" => [inline_file]
        })

      handler = {__MODULE__, make_ref()}

      :ok =
        :telemetry.attach(handler, [:barkpark, :repo, :query], &__MODULE__.list_query/4, self())

      on_exit(fn -> :telemetry.detach(handler) end)

      assert %{"untrusted" => true, "barkifacts" => [listed], "nextCursor" => nil} =
               request(:get, ctx.root, ctx.token) |> json_response(200)

      assert listed == Map.drop(receipt, ~w(untrusted notice))

      assert_received {:list_query, %Postgrex.Result{columns: columns, rows: [row]}}
      refute "content" in columns
      assert :erlang.external_size(row) < 2048
    end

    test "reads a file and lists metadata, and returns 404 for invalid paths", ctx do
      entry = "<title>Files</title>"
      file = file("src/app.js", "let x = 1;", "text/javascript")
      receipt = publish(ctx, %{"entry" => entry, "files" => [file]})
      path = item(ctx, receipt)

      assert read_path(ctx, path, "index.html") |> read_file_response() ==
               %{
                 "path" => "index.html",
                 "contentType" => "text/html",
                 "size" => byte_size(entry),
                 "text" => entry
               }

      assert read_path(ctx, path, file["path"]) |> read_file_response() == file

      assert %{"untrusted" => true, "files" => files} =
               request(:get, path <> "/files", ctx.token) |> json_response(200)

      assert files == receipt["files"]

      for invalid <- [
            "",
            "/index.html",
            "../index.html",
            "src/../index.html",
            "src\\app.js",
            "x\0",
            "missing.txt"
          ] do
        read_path(ctx, path, invalid) |> json_response(404)
      end

      request(:get, path <> "?path[]=index.html", ctx.token) |> json_response(404)
    end

    test "refuses invalid, duplicate, and reserved file paths or a wrong byte size", ctx do
      for files <- [
            [file("../secret", "")],
            [file("/root.txt", "")],
            [file("a\0.txt", "")],
            [file("a//b", "")],
            [file("a\\b", "")],
            [file("a.txt", ""), file("a.txt", "again")],
            [file("index.html", "")],
            [%{file("a.txt", "å") | "size" => 1}]
          ] do
        request(:post, ctx.root, ctx.token, %{"entry" => "<title>Files</title>", "files" => files})
        |> json_response(422)
      end
    end

    test "updates the matching revision, keeps omitted files and removes null files", ctx do
      keep = file("keep.txt", "keep")
      remove = file("remove.txt", "remove")
      remove_later = file("remove-later.txt", "remove later")
      replace = file("replace.txt", "old")

      receipt =
        publish(ctx, %{
          "entry" => "<title>One</title>",
          "files" => [keep, remove, remove_later, replace]
        })

      path = item(ctx, receipt)

      updated =
        request(:put, path, ctx.token, %{
          "ifRev" => receipt["rev"],
          "entry" => "<title>Two</title>",
          "capabilities" => ["db"],
          "files" => [%{"path" => "remove.txt", "text" => nil}, file("replace.txt", "new")]
        })
        |> json_response(200)

      assert updated["title"] == "Two"
      refute updated["rev"] == receipt["rev"]

      stale =
        request(:put, path, ctx.token, %{
          "ifRev" => receipt["rev"],
          "entry" => "<title>Lost</title>"
        })
        |> json_response(409)

      assert stale["rev"] == updated["rev"]
      assert stale["title"] == "Two"
      request(:put, path, ctx.token, %{"title" => "Missing revision"}) |> json_response(422)

      current = request(:get, path, ctx.token) |> json_response(200)
      assert current["entry"] == "<title>Two</title>"
      assert current["capabilities"] == ["db"]
      assert current["files"] == [keep, remove_later, file("replace.txt", "new")]

      final =
        request(:put, path, ctx.token, %{
          "ifRev" => updated["rev"],
          "description" => "Kept the files"
        })
        |> json_response(200)

      assert final["files"] == updated["files"]

      removed =
        request(:put, path, ctx.token, %{
          "ifRev" => final["rev"],
          "files" => %{"remove-later.txt" => nil}
        })
        |> json_response(200)

      refute Enum.any?(removed["files"], &(&1["path"] == "remove-later.txt"))

      assert Enum.map(versions(ctx, removed), & &1["rev"]) == [
               removed["rev"],
               final["rev"],
               updated["rev"],
               receipt["rev"]
             ]
    end

    test "refuses reads after deletion is confirmed in Studio", ctx do
      receipt = publish(ctx, %{"entry" => "<title>Delete me</title>"})
      path = item(ctx, receipt)

      assert confirm_delete(ctx, receipt) |> html_response(200) =~ "Barkifact deleted"

      for suffix <- ["", "/files", "/versions"] do
        request(:get, path <> suffix, ctx.token) |> json_response(404)
      end
    end

    test "refuses anonymous callers and viewers, and reserves deletion for owner or admin", ctx do
      writer = token!(ctx.workspace, @publisher, "member")
      role = Repo.insert!(%Role{name: "viewer", workspace_id: ctx.workspace.id})
      Repo.insert!(%RolePermission{role_id: role.id, action: "read"})
      viewer = token!(ctx.workspace, @publisher, "viewer")

      receipt =
        publish(%{ctx | token: writer}, %{
          "entry" => "<title>Shared</title>",
          "visibility" => "workspace"
        })

      path = item(ctx, receipt)

      for {method, url} <- [
            {:post, ctx.root},
            {:get, ctx.root},
            {:get, path},
            {:put, path},
            {:delete, path},
            {:get, path <> "/files"},
            {:get, path <> "/versions"}
          ] do
        request(method, url, nil) |> json_response(401)
      end

      assert request(:get, path, viewer) |> json_response(200)

      request(:post, ctx.root, viewer, %{"entry" => "<title>Denied</title>"})
      |> json_response(403)

      request(:put, path, viewer, %{"ifRev" => receipt["rev"]}) |> json_response(403)
      request(:delete, path, viewer) |> json_response(403)

      other_writer = token!(ctx.workspace, @publisher, "member")
      request(:delete, path, other_writer) |> json_response(403)

      private = publish(%{ctx | token: writer}, %{"entry" => "<title>Private</title>"})
      request(:get, item(ctx, private), other_writer) |> json_response(404)
      page = request(:get, ctx.root, other_writer) |> json_response(200)
      assert Enum.map(page["barkifacts"], & &1["id"]) == [receipt["id"]]

      request(:delete, item(ctx, private), writer) |> json_response(202)
      request(:delete, path, ctx.token) |> json_response(202)
    end

    test "a token with read and write but not publish is refused and changes nothing", ctx do
      receipt = publish(ctx, %{"entry" => "<title>Live</title>", "visibility" => "workspace"})
      update = publish_update(ctx, receipt, "<title>Second</title>")
      path = item(ctx, receipt)
      draft_only = token!(ctx.workspace, ["read", "write"], "member")
      change = %{"ifRev" => update["rev"], "title" => "Changed"}
      stored = stored_barkifacts(ctx)

      for {method, url, attrs} <- [
            {:post, ctx.root, %{"entry" => "<title>New</title>"}},
            {:post, ctx.root, Map.put(change, "id", receipt["id"])},
            {:put, path, change},
            {:post, path <> "/rollback", %{"toRev" => receipt["rev"], "ifRev" => update["rev"]}},
            {:delete, path, %{}}
          ] do
        error = request(method, url, draft_only, attrs) |> json_response(403) |> Map.get("error")
        assert error["code"] == "forbidden"
        assert error["reason"] == "publish_not_permitted"
        assert error["message"] == "this token or seat can write drafts but cannot publish"
        assert stored_barkifacts(ctx) == stored
      end

      # Reading is untouched, and the same seat with `publish` gets through.
      assert request(:get, path, draft_only) |> json_response(200)
      publisher = token!(ctx.workspace, @publisher, "member")

      request(:post, ctx.root, publisher, %{"entry" => "<title>New</title>"})
      |> json_response(201)
    end

    test "keeps reads and writes within the workspace and project from the URL", ctx do
      receipt = publish(ctx, %{"entry" => "<title>Scoped</title>", "visibility" => "workspace"})
      other_workspace = create_workspace!()
      set_enabled!(other_workspace, true)

      for {workspace, token} <- [
            {ctx.workspace, ctx.token},
            {other_workspace, token!(other_workspace, ["read", "write", "admin"])}
          ] do
        project = create_project!(workspace)
        {:ok, _} = Tenancy.create_dataset(project, %{slug: "production", name: "Production"})
        root = root(workspace, project)
        path = root <> "/" <> receipt["id"]

        assert %{"untrusted" => true, "barkifacts" => [], "nextCursor" => nil} =
                 request(:get, root, token) |> json_response(200)

        for suffix <- ["", "/files", "/versions"] do
          request(:get, path <> suffix, token) |> json_response(404)
        end

        request(:put, path, token, %{"ifRev" => receipt["rev"], "title" => "Wrong project"})
        |> json_response(404)

        request(:delete, path, token) |> json_response(404)
      end

      foreign_token = token!(other_workspace, ["read", "write", "admin"])
      request(:get, item(ctx, receipt), foreign_token) |> json_response(403)

      assert (request(:get, item(ctx, receipt), ctx.token) |> json_response(200))["rev"] ==
               receipt["rev"]

      set_enabled!(ctx.workspace, false)
      request(:get, item(ctx, receipt), ctx.token) |> json_response(404)
    end
  end

  @doc false
  def list_query(_event, _measurements, metadata, test_pid) do
    case metadata do
      %{source: "documents", query: sql, result: {:ok, %Postgrex.Result{} = result}}
      when self() == test_pid ->
        if String.contains?(sql, "ORDER BY"), do: send(test_pid, {:list_query, result})

      _ ->
        :ok
    end
  end

  defp assert_hidden_from_generic_reads(ctx, receipt, credential) do
    base = "/w/#{ctx.workspace.slug}/p/#{ctx.project.slug}/v1/data"

    assert request(:get, base <> "/query/production/barkifact", credential)
           |> json_response(200)
           |> get_in(["result", "documents"]) == []

    request(:get, base <> "/doc/production/barkifact/" <> receipt["id"], credential)
    |> json_response(404)
  end

  defp assert_generic_write_denied(ctx, mutation) do
    owner = token!(ctx.workspace, @publisher, "member")
    writer = token!(ctx.workspace, @publisher, "member")
    entry = "<title>Owner's page</title>"

    for enabled <- [true, false] do
      set_enabled!(ctx.workspace, true)
      receipt = publish(%{ctx | token: owner}, %{"entry" => entry})
      set_enabled!(ctx.workspace, enabled)
      generic_mutation(ctx, writer, mutation.(receipt["id"])) |> json_response(404)
      doc = Repo.get_by!(Document, doc_id: receipt["id"], dataset_id: ctx.dataset.id)
      assert doc.rev == receipt["rev"]
      assert hd(doc.content["files"])["text"] == entry
      refute Repo.get_by(Document, doc_id: "drafts." <> doc.doc_id, dataset_id: ctx.dataset.id)
    end
  end

  defp generic_mutation(ctx, credential, mutation) do
    path = "/w/#{ctx.workspace.slug}/p/#{ctx.project.slug}/v1/data/mutate/production"
    request(:post, path, credential, %{"mutations" => [mutation]})
  end

  defp root(workspace, project), do: "/w/#{workspace.slug}/p/#{project.slug}/v1/barkifacts"

  defp item(ctx, receipt), do: ctx.root <> "/" <> receipt["id"]

  defp bundle_without_ownership(bundle) do
    {manifest, dumps} = Archive.unpack(bundle)

    {tables, dumps} =
      Enum.map_reduce(manifest["tables"], dumps, fn entry, bodies ->
        if index = Enum.find_index(entry["columns"], &(&1 == "plugin_managed")) do
          dump =
            bodies[entry["name"]]
            |> String.split("\n")
            |> Enum.map_join("\n", fn row ->
              row |> String.split("\t") |> List.delete_at(index) |> Enum.join("\t")
            end)

          entry =
            entry
            |> Map.update!("columns", &List.delete_at(&1, index))
            |> Map.put("md5", Base.encode16(:crypto.hash(:md5, dump), case: :lower))

          {entry, Map.put(bodies, entry["name"], dump)}
        else
          {entry, bodies}
        end
      end)

    dir = Archive.spill_dir()

    files =
      Map.new(dumps, fn {table, dump} ->
        path = Archive.spill_path(dir, table)
        File.write!(path, dump)
        {table, path}
      end)

    archive = Archive.pack(%{manifest | "tables" => tables}, files, dir: dir)

    try do
      File.read!(archive)
    after
      File.rm!(archive)
    end
  end

  defp without_managed_type_registry do
    on_exit(fn -> Registry.reset() end)
    DocumentAccess.publish(%{})
    assert :ok = DocumentAccess.check_generic_write("barkifact")
  end

  defp set_enabled!(workspace, enabled) do
    {:ok, _} =
      Tenancy.set_workspace_plugin_settings(workspace.id, %{
        "barkifact" => %{"enabled" => enabled}
      })
  end

  defp token!(workspace, permissions, role \\ "owner", opts \\ []) do
    raw = "barkifact-api-" <> Ecto.UUID.generate()
    dataset = Keyword.get(opts, :dataset, "production")

    {:ok, token} =
      Auth.create_token(raw, "Barkifact API test", dataset, permissions, nil,
        dataset_bound: Keyword.has_key?(opts, :dataset)
      )

    {:ok, _} = TenancyAuth.create_membership(workspace.id, token.id, role, "api_token")
    raw
  end

  defp session!(workspace, role) do
    user =
      Barkpark.AccountsFixtures.register_user("barkifact-#{Ecto.UUID.generate()}@example.com")

    {:ok, _} = TenancyAuth.create_membership(workspace.id, user.id, role, "user")
    {:ok, raw} = Accounts.create_user_session_token(user)
    raw
  end

  defp request(method, path, token, attrs \\ %{}) do
    conn = scoped_conn() |> put_req_header("accept", "application/json") |> authenticate(token)

    if method in [:post, :put] do
      conn
      |> put_req_header("content-type", "application/json")
      |> dispatch(BarkparkWeb.Endpoint, method, path, Jason.encode!(attrs))
    else
      dispatch(conn, BarkparkWeb.Endpoint, method, path)
    end
  end

  defp authenticate(conn, {:session, raw}) do
    conn
    |> authenticate({:cookie, raw})
    |> put_req_header("x-requested-with", "bp-studio")
  end

  defp authenticate(conn, {:cookie, raw}), do: init_test_session(conn, %{"user_session" => raw})

  defp authenticate(conn, raw) when is_binary(raw),
    do: put_req_header(conn, "authorization", "Bearer " <> raw)

  defp authenticate(conn, nil), do: conn

  defp publish(ctx, attrs), do: request(:post, ctx.root, ctx.token, attrs) |> json_response(201)

  defp publish_update(ctx, receipt, entry) do
    request(:put, item(ctx, receipt), ctx.token, %{"ifRev" => receipt["rev"], "entry" => entry})
    |> json_response(200)
  end

  # Everything a write could touch: each document's row and its revisions.
  defp stored_barkifacts(ctx) do
    docs =
      Repo.all(
        from d in Document,
          where: d.dataset_id == ^ctx.dataset.id,
          order_by: d.doc_id,
          select: {d.id, d.doc_id, d.rev, d.status, d.title, d.content}
      )

    revisions =
      Repo.all(
        from r in Revision,
          where: r.dataset_id == ^ctx.dataset.id,
          order_by: r.id,
          select: {r.id, r.document_id, r.rev, r.action}
      )

    {docs, revisions}
  end

  defp versions(ctx, receipt) do
    request(:get, item(ctx, receipt) <> "/versions", ctx.token)
    |> json_response(200)
    |> Map.fetch!("versions")
  end

  defp file(path, text, content_type \\ "text/plain") do
    %{"path" => path, "contentType" => content_type, "size" => byte_size(text), "text" => text}
  end

  defp read_path(ctx, path, file) do
    request(:get, path <> "?" <> URI.encode_query(%{"path" => file}), ctx.token)
  end
end
