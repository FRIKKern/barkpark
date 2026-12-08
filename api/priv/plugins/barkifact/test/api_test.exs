defmodule Barkpark.Plugins.Barkifact.ApiTest do
  use BarkparkWeb.ConnCase, async: false

  # Plugins-off: these requests exercise Barkifact's registered routes.
  @moduletag :requires_plugins

  alias Barkpark.{Accounts, Auth, Repo, Tenancy}
  alias Barkpark.Content.Document
  alias Barkpark.Tenancy.{Role, RolePermission}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  import Barkpark.TenancyFixtures, only: [create_workspace!: 0, create_project!: 1]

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
          "title" => "Fallback",
          "description" => "A short note",
          "icon" => "star",
          "files" => [file],
          "capabilities" => %{"example" => true},
          "contract" => %{"version" => 1},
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
      assert doc.rev == receipt["rev"]
      assert doc.workspace_id == ctx.workspace.id
      assert doc.project_id == ctx.project.id
      refute Repo.get_by(Document, doc_id: "drafts." <> doc.doc_id, dataset_id: ctx.dataset.id)

      read = request(:get, item(ctx, receipt), ctx.token) |> json_response(200)
      assert read["entry"] == entry
      assert read["files"] == [file]
      assert read["capabilities"] == %{"example" => true}
      assert read["contract"] == %{"version" => 1}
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

    test "uses the explicit title when the first title is blank or beyond 8 KB", ctx do
      for entry <- [
            "<title>  </title><title>Ignored</title>",
            String.duplicate("å", 4096) <> "<title>Too late</title>",
            String.duplicate(" ", 8190) <> "<title>Cut off</title>"
          ] do
        assert publish(ctx, %{"entry" => entry, "title" => "Fallback"})["title"] == "Fallback"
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

    test "ignores HTML comments when extracting a title", ctx do
      commented = "<!-- <title>Fake</title> -->"
      assert publish(ctx, %{"entry" => commented <> "<title>Real</title>"})["title"] == "Real"

      assert publish(ctx, %{"entry" => commented, "title" => "Fallback"})["title"] == "Fallback"

      for entry <- [commented, "<!-- <title>Unclosed</title>"] do
        response = request(:post, ctx.root, ctx.token, %{"entry" => entry})
        assert %{"error" => %{"message" => "title is required"}} = json_response(response, 422)
      end

      padding = "<!--" <> String.duplicate(" ", 8192) <> "-->"
      entry = padding <> "<title>Outside the scan</title>"
      assert publish(ctx, %{"entry" => entry, "title" => "Fallback"})["title"] == "Fallback"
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
      request(:delete, path, admin) |> json_response(200)

      set_enabled!(ctx.workspace, false)
      request(:get, ctx.root, member) |> json_response(404)
    end

    test "routes unbound tokens and sessions by query dataset and keeps bound tokens pinned",
         ctx do
      {:ok, staging} = Tenancy.create_dataset(ctx.project, %{slug: "staging", name: "Staging"})
      member = {:session, session!(ctx.workspace, "member")}
      bound = token!(ctx.workspace, ["read", "write"], "member", dataset: "staging")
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
    end

    test "reads a file and lists metadata, and returns 404 for invalid paths", ctx do
      entry = "<title>Files</title>"
      file = file("src/app.js", "let x = 1;", "text/javascript")
      receipt = publish(ctx, %{"entry" => entry, "files" => [file]})
      path = item(ctx, receipt)

      assert read_path(ctx, path, "index.html") |> json_response(200) ==
               %{
                 "path" => "index.html",
                 "contentType" => "text/html",
                 "size" => byte_size(entry),
                 "text" => entry
               }

      assert read_path(ctx, path, file["path"]) |> json_response(200) == file

      assert request(:get, path <> "/files", ctx.token) |> json_response(200) ==
               %{"files" => receipt["files"]}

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
          "capabilities" => ["example"],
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
      assert current["capabilities"] == ["example"]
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

    test "deletes with a receipt and then refuses reads of the deleted document", ctx do
      receipt = publish(ctx, %{"entry" => "<title>Delete me</title>"})
      path = item(ctx, receipt)

      assert request(:delete, path, ctx.token) |> json_response(200) == %{
               "id" => receipt["id"],
               "rev" => receipt["rev"],
               "deleted" => true
             }

      for suffix <- ["", "/files", "/versions"] do
        request(:get, path <> suffix, ctx.token) |> json_response(404)
      end
    end

    test "refuses anonymous callers and viewers, and reserves deletion for owner or admin", ctx do
      writer = token!(ctx.workspace, ["read", "write"], "member")
      role = Repo.insert!(%Role{name: "viewer", workspace_id: ctx.workspace.id})
      Repo.insert!(%RolePermission{role_id: role.id, action: "read"})
      viewer = token!(ctx.workspace, ["read", "write"], "viewer")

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

      other_writer = token!(ctx.workspace, ["read", "write"], "member")
      request(:delete, path, other_writer) |> json_response(403)

      private = publish(%{ctx | token: writer}, %{"entry" => "<title>Private</title>"})
      request(:get, item(ctx, private), other_writer) |> json_response(404)
      page = request(:get, ctx.root, other_writer) |> json_response(200)
      assert Enum.map(page["barkifacts"], & &1["id"]) == [receipt["id"]]

      request(:delete, item(ctx, private), writer) |> json_response(200)
      request(:delete, path, ctx.token) |> json_response(200)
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

        assert request(:get, root, token) |> json_response(200) == %{
                 "barkifacts" => [],
                 "nextCursor" => nil
               }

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

  defp root(workspace, project), do: "/w/#{workspace.slug}/p/#{project.slug}/v1/barkifacts"

  defp item(ctx, receipt), do: ctx.root <> "/" <> receipt["id"]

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
