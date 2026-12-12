defmodule BarkparkWeb.PublishPermissionTest do
  @moduledoc """
  `publish` is its own token permission (gh-36046, task-4f082ff5816ec558).

  A token holding `write` without `publish` writes drafts and is refused every
  change to the published row with the normal 403 `publish_not_permitted`. A
  token with `publish`, or with `admin`, publishes. Tokens minted before the
  cutover (`config :barkpark, :publish_permission_cutover`) keep publishing
  until it passes, and each such publish carries a
  `publish_permission_deprecated` warning.

  Each door is tried with a draft-only token (refused, nothing published) and
  with the same token shape plus `publish` (the control: the write lands). The
  route census at the bottom makes every publish-shaped write route say which
  door refuses it, so a new one cannot land unclassified.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures

  alias Barkpark.{Auth, Content, LabelFixtures, Repo}
  alias Barkpark.Auth.{ApiToken, PublishPermission}
  alias Barkpark.Content.{CallerContext, ScheduledPublishes}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "production"
  @type_name "pp_notice"
  @warning "publish_permission_deprecated"

  setup do
    previous = Application.get_env(:barkpark, :publish_permission_cutover)
    on_exit(fn -> Application.put_env(:barkpark, :publish_permission_cutover, previous) end)

    # Past the cutover unless a test says otherwise: a `write` token is
    # draft-only.
    cutover!(DateTime.add(DateTime.utc_now(), -3600, :second))

    ws_id = default_workspace_id!()

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Notice",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    %{ws_id: ws_id, loaded_cutover: previous}
  end

  defp cutover!(at), do: Application.put_env(:barkpark, :publish_permission_cutover, at)

  defp token!(ws_id, perms, opts \\ []) do
    raw = "pp-#{System.unique_integer([:positive])}"
    {:ok, token} = Auth.create_token(raw, "pp", @dataset, perms, ws_id)

    token =
      case Keyword.get(opts, :minted_at) do
        nil ->
          token

        at ->
          token |> Ecto.Changeset.change(inserted_at: at) |> Repo.update!()
      end

    {raw, token}
  end

  defp req(raw) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> raw)
    |> put_req_header("content-type", "application/json")
  end

  defp mutate(raw, mutations),
    do: post(req(raw), "/v1/data/mutate/#{@dataset}", Jason.encode!(%{"mutations" => mutations}))

  defp new_id, do: "pp-doc-#{System.unique_integer([:positive])}"

  defp draft!(id) do
    {:ok, _} =
      Content.create_document(@type_name, %{"doc_id" => id, "title" => "Draft"}, @dataset)
  end

  defp published!(id) do
    draft!(id)
    {:ok, _} = Content.publish_document(id, @type_name, @dataset)
  end

  defp published?(id), do: match?({:ok, _}, Content.get_document(id, @type_name, @dataset))

  defp assert_refused(conn) do
    body = json_response(conn, 403)

    assert body["error"]["code"] == "forbidden",
           "expected the normal forbidden envelope, got: #{inspect(body)}"

    assert body["error"]["reason"] == "publish_not_permitted",
           "expected reason publish_not_permitted, got: #{inspect(body)}"
  end

  defp warning_codes(body), do: Enum.map(body["warnings"] || [], & &1["code"])

  describe "a token without `publish` (criterion 1)" do
    test "publishing is 403 with the normal refusal; the draft stays", %{ws_id: ws_id} do
      {raw, _} = token!(ws_id, ["read", "write"])
      id = new_id()
      draft!(id)

      assert_refused(mutate(raw, [%{"publish" => %{"id" => id, "type" => @type_name}}]))
      refute published?(id), "a draft-only token published #{id}"

      assert match?({:ok, _}, Content.get_document("drafts." <> id, @type_name, @dataset)),
             "the refused publish lost the draft"
    end

    test "draft writes still land", %{ws_id: ws_id} do
      {raw, _} = token!(ws_id, ["read", "write"])
      id = new_id()

      conn =
        mutate(raw, [
          %{"create" => %{"_id" => id, "_type" => @type_name, "title" => "One"}},
          %{"patch" => %{"id" => id, "type" => @type_name, "set" => %{"title" => "Two"}}}
        ])

      assert json_response(conn, 200)
      assert {:ok, draft} = Content.get_document("drafts." <> id, @type_name, @dataset)
      assert draft.title == "Two", "the draft patch did not land: #{inspect(draft.title)}"
      refute published?(id)
    end

    test "unpublish and delete of a published document are 403", %{ws_id: ws_id} do
      {raw, _} = token!(ws_id, ["read", "write"])

      for verb <- ~w(unpublish delete) do
        id = new_id()
        published!(id)
        assert_refused(mutate(raw, [%{verb => %{"id" => id, "type" => @type_name}}]))
        assert published?(id), "#{verb} by a draft-only token removed the published row"
      end
    end

    test "the direct publish (createOrReplace + publish: true) is 403", %{ws_id: ws_id} do
      {raw, _} = token!(ws_id, ["read", "write"])
      id = new_id()

      op = %{
        "createOrReplace" => %{"_id" => id, "_type" => @type_name, "title" => "Direct"},
        "publish" => true
      }

      assert_refused(mutate(raw, [op]))
      refute published?(id)
    end

    test "Sanity actions: document.publish is 403", %{ws_id: ws_id} do
      {raw, _} = token!(ws_id, ["read", "write"])
      ws = Repo.get!(Barkpark.Tenancy.Workspace, ws_id)
      id = new_id()
      draft!(id)

      action = %{
        "actionType" => "sanity.action.document.publish",
        "draftId" => "drafts." <> id,
        "publishedId" => id
      }

      conn =
        post(
          req(raw),
          "/w/#{ws.slug}/p/default/v2025-02-19/data/actions/#{@dataset}",
          Jason.encode!(%{"actions" => [action]})
        )

      assert_refused(conn)
      refute published?(id)
    end

    test "scheduling a publish is 403 at schedule time", %{ws_id: ws_id} do
      {raw, _} = token!(ws_id, ["read", "write"])
      id = new_id()
      draft!(id)
      at = DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.to_iso8601()

      conn =
        post(
          req(raw),
          "/v1/data/schedules/#{@dataset}",
          Jason.encode!(%{"type" => @type_name, "id" => id, "publishAt" => at})
        )

      assert_refused(conn)
    end

    test "a schedule made before the cutover is refused when it runs after", %{ws_id: ws_id} do
      {_raw, token} = token!(ws_id, ["read", "write"], minted_at: ~U[2026-11-01 00:00:00.000000Z])
      id = new_id()
      draft!(id)
      scope = [caller_context: CallerContext.from_token(token), workspace_id: ws_id]

      cutover!(DateTime.add(DateTime.utc_now(), 30 * 86_400, :second))
      at = DateTime.add(DateTime.utc_now(), 3600, :second)

      assert {:ok, row} = ScheduledPublishes.schedule(@type_name, id, @dataset, at, scope)

      cutover!(DateTime.add(DateTime.utc_now(), -60, :second))
      assert {:ok, %{status: "refused"}} = ScheduledPublishes.run(row.id)
      refute published?(id)
    end

    test "GET /v1/auth/token reports seat.can.publish false", %{ws_id: ws_id} do
      for {perms, can_publish} <- [
            {["read", "write"], false},
            {["read", "write", "publish"], true}
          ] do
        {raw, _} = token!(ws_id, perms)
        body = req(raw) |> get("/v1/auth/token") |> json_response(200)

        assert body["seat"]["can"]["write"] == true, "write lost for #{inspect(perms)}"

        assert body["seat"]["can"]["publish"] == can_publish,
               "seat.can.publish for #{inspect(perms)}: #{inspect(body["seat"])}"
      end
    end

    test "the Studio's question (Caps.publish_refused?/1) says no", %{ws_id: ws_id} do
      {_, draft_only} = token!(ws_id, ["read", "write"])
      {_, publisher} = token!(ws_id, ["read", "write", "publish"])
      ws = %{id: ws_id}

      assert BarkparkWeb.Studio.Caps.publish_refused?(%{
               current_workspace: ws,
               api_token: draft_only
             })

      refute BarkparkWeb.Studio.Caps.publish_refused?(%{
               current_workspace: ws,
               api_token: publisher
             })
    end
  end

  describe "a paper's block ops (a live row with no draft layer)" do
    setup do
      ws = create_workspace!("pp-#{System.unique_integer([:positive])}")
      project = create_project!(ws)
      slug = "pp-paper-#{System.unique_integer([:positive])}"

      {:ok, paper} =
        Content.upsert_paper(
          LabelFixtures.paper_attrs(%{
            slug: slug,
            blocks: [
              %{
                "id" => "t",
                "type" => "heading",
                "level" => 1,
                "role" => "title",
                "locked" => true,
                "text" => "T"
              },
              %{"id" => "lead", "type" => "paragraph", "text" => "Lead"}
            ],
            workspace_id: ws.id,
            project_id: project.id
          })
        )

      %{ws: ws, project: project, slug: slug, rev: get_in(paper.content, ["rev"])}
    end

    defp seated!(ws, perms) do
      raw = "pp-seat-#{System.unique_integer([:positive])}"
      {:ok, token} = Auth.create_token(raw, "pp", @dataset, perms)
      {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, "member", "api_token")
      raw
    end

    defp op_body(rev),
      do: %{
        "ifRev" => rev,
        "requestId" => Ecto.UUID.generate(),
        "ops" => [
          %{
            "op" => "append-block",
            "block" => %{"id" => "new", "type" => "paragraph", "text" => "x"}
          }
        ]
      }

    defp block_ids(ws, slug) do
      {:ok, doc} = Content.get_document(slug, "paper", @dataset, workspace_id: ws.id)
      Enum.map(get_in(doc.content, ["blocks"]) || [], & &1["id"])
    end

    test "refused without `publish`, applied with it", %{ws: ws, project: p, slug: slug, rev: rev} do
      path = "/w/#{ws.slug}/p/#{p.slug}/v1/papers/#{slug}/ops"

      assert_refused(post(req(seated!(ws, ["read", "write"])), path, op_body(rev)))
      refute "new" in block_ids(ws, slug), "a draft-only token changed the live paper"

      assert json_response(
               post(req(seated!(ws, ["read", "write", "publish"])), path, op_body(rev)),
               200
             )

      assert "new" in block_ids(ws, slug), "the publish token's block op did not land"
    end
  end

  describe "a token with `publish` or `admin` (criterion 1, the control)" do
    test "publishes, unpublishes and direct-publishes, with no deprecation warning",
         %{ws_id: ws_id} do
      for perms <- [["read", "write", "publish"], ["read", "write", "admin"]] do
        {raw, _} = token!(ws_id, perms)

        id = new_id()
        draft!(id)

        body =
          json_response(mutate(raw, [%{"publish" => %{"id" => id, "type" => @type_name}}]), 200)

        assert published?(id), "#{inspect(perms)} could not publish"
        refute @warning in warning_codes(body), "#{inspect(perms)} got the deprecation warning"

        assert json_response(
                 mutate(raw, [%{"unpublish" => %{"id" => id, "type" => @type_name}}]),
                 200
               )

        refute published?(id), "#{inspect(perms)} could not unpublish"

        direct = new_id()

        op = %{
          "createOrReplace" => %{"_id" => direct, "_type" => @type_name, "title" => "D"},
          "publish" => true
        }

        assert json_response(mutate(raw, [op]), 200)
        assert published?(direct), "#{inspect(perms)} could not direct-publish"
      end
    end
  end

  describe "the cutover (criterion 2)" do
    test "a write token minted before the cutover publishes, with a deprecation warning",
         %{ws_id: ws_id} do
      cutover = DateTime.add(DateTime.utc_now(), 30 * 86_400, :second)
      cutover!(cutover)
      {raw, _} = token!(ws_id, ["read", "write"], minted_at: ~U[2026-11-01 00:00:00.000000Z])
      id = new_id()
      draft!(id)

      body =
        json_response(mutate(raw, [%{"publish" => %{"id" => id, "type" => @type_name}}]), 200)

      assert published?(id), "the pre-cutover token could not publish during the grace"

      deprecations = Enum.filter(body["warnings"] || [], &(&1["code"] == @warning))

      assert length(deprecations) == 1,
             "expected one #{@warning} warning, got: #{inspect(body["warnings"])}"

      [warning] = deprecations
      assert warning["severity"] == "warning"

      assert warning["message"] =~ DateTime.to_iso8601(cutover),
             "the warning does not name the cutover: #{warning["message"]}"
    end

    test "after the date the same token gets 403", %{ws_id: ws_id} do
      cutover!(DateTime.add(DateTime.utc_now(), 30 * 86_400, :second))
      {raw, _} = token!(ws_id, ["read", "write"], minted_at: ~U[2026-11-01 00:00:00.000000Z])
      [before, later] = [new_id(), new_id()]
      draft!(before)
      draft!(later)

      assert json_response(
               mutate(raw, [%{"publish" => %{"id" => before, "type" => @type_name}}]),
               200
             )

      cutover!(DateTime.add(DateTime.utc_now(), -60, :second))
      assert_refused(mutate(raw, [%{"publish" => %{"id" => later, "type" => @type_name}}]))
      refute published?(later), "the token still published after the cutover"
    end

    test "a token minted after the cutover date gets no grace" do
      cutover = DateTime.add(DateTime.utc_now(), 30 * 86_400, :second)
      cutover!(cutover)
      minted_after = DateTime.add(cutover, 60, :second)

      assert PublishPermission.verdict(["read", "write"], minted_after) == :refused
      assert PublishPermission.verdict(["read", "write"], DateTime.utc_now()) == :grace
    end

    test "the verdict table" do
      cutover!(DateTime.add(DateTime.utc_now(), -60, :second))
      now = DateTime.utc_now()

      for {perms, want} <- [
            {["read", "write", "publish"], :granted},
            {["read", "write", "admin"], :granted},
            {["admin"], :granted},
            {["read", "write"], :refused},
            {["read"], :unchanged},
            {["tasks"], :unchanged},
            {["read", "write", "chat"], :refused},
            {nil, :unchanged}
          ] do
        assert PublishPermission.verdict(perms, now) == want,
               "#{inspect(perms)} should be #{want}"
      end
    end

    test "no cutover configured means no grace" do
      Application.delete_env(:barkpark, :publish_permission_cutover)
      assert PublishPermission.cutover() == nil
      assert PublishPermission.verdict(["read", "write"], ~U[2020-01-01 00:00:00Z]) == :refused
    end

    test "the test env pins the cutover far out", %{loaded_cutover: at} do
      assert match?(%DateTime{}, at), "no :publish_permission_cutover is configured"

      assert DateTime.compare(at, ~U[2900-01-01 00:00:00Z]) == :gt,
             "the test env cutover is #{inspect(at)}; the suite would turn red on that day"
    end

    test "config.exs ships 2027-01-11T00:00:00Z; runtime.exs reads the env override" do
      config = File.read!(Path.expand("../../config/config.exs", __DIR__))
      runtime = File.read!(Path.expand("../../config/runtime.exs", __DIR__))

      assert config =~ "config :barkpark, :publish_permission_cutover, ~U[2027-01-11 00:00:00Z]",
             "the documented default cutover moved; update the PR, docs and this test together"

      assert runtime =~ ~s({"BARKPARK_PUBLISH_PERMISSION_CUTOVER", :publish_permission_cutover}),
             "runtime.exs no longer maps BARKPARK_PUBLISH_PERMISSION_CUTOVER"
    end

    test "the env override parses a date or a datetime; garbage means no grace" do
      for {raw, want} <- [
            {"2027-02-01", ~U[2027-02-01 00:00:00Z]},
            {"2027-02-01T12:30:00Z", ~U[2027-02-01 12:30:00Z]},
            {" 2027-02-01 ", ~U[2027-02-01 00:00:00Z]},
            {"next tuesday", nil}
          ] do
        cutover!(raw)
        assert PublishPermission.cutover() == want, "#{inspect(raw)} parsed wrong"
      end

      assert PublishPermission.verdict(["read", "write"], ~U[2020-01-01 00:00:00Z]) == :refused
    end
  end

  describe "mint paths can grant `publish`; `admin` keeps it" do
    test "the admin-to-admin mint hands on `publish`", %{ws_id: ws_id} do
      {_, admin} = token!(ws_id, ["read", "write", "admin"])

      assert {:ok, {_raw, minted}} =
               Auth.mint_delegated_token(admin, ws_id,
                 label: "pp-delegated",
                 permissions: ["read", "write", "publish"]
               )

      assert minted.permissions == ["read", "write", "publish"]
    end

    test "a `write`-only minter cannot hand on `publish`", %{ws_id: ws_id} do
      {_, writer} = token!(ws_id, ["read", "write"])
      refute Auth.MintCap.holds?(writer, "publish")

      {_, admin} = token!(ws_id, ["admin"])
      assert Auth.MintCap.holds?(admin, "publish")
    end

    test "an owner or admin seat's PAT may carry `publish`; a member's may not" do
      assert "publish" in Auth.max_pat_permissions_for_role("owner")
      assert "publish" in Auth.max_pat_permissions_for_role("admin")
      refute "publish" in Auth.max_pat_permissions_for_role("member")
    end

    test "`publish` is a delegable permission" do
      assert "publish" in Auth.delegable_permissions()
    end

    test "the minted token's struct reads `publish` from the row", %{ws_id: ws_id} do
      {_, token} = token!(ws_id, ["read", "write", "publish"])
      assert %ApiToken{permissions: ["read", "write", "publish"]} = Repo.get!(ApiToken, token.id)
    end
  end

  # ── Route census ───────────────────────────────────────────────────────────
  #
  # Every write route whose path or controller looks like a publish is named
  # here with the door that refuses a draft-only token, or the reason it is not
  # a publish. A NEW route of that shape reds the first test until it is
  # classified; a `:gated` door that stops calling the gate reds the third.

  @publish_controllers [
    BarkparkWeb.MutateController,
    BarkparkWeb.SanityActionsController,
    BarkparkWeb.DocumentOpsController,
    BarkparkWeb.PaperOpsController,
    BarkparkWeb.PaperMastersController,
    BarkparkWeb.ScheduleController
  ]

  @publish_shape ~r/publish|schedul|\/mutate\/|\/actions\/|\/ops$|masters|\/share|restore|disconnect/

  @lifecycle "barkpark/content/lifecycle.ex"
  @block_ops "barkpark/content/papers/block_ops.ex"
  @admin_only "the pipeline requires the `admin` permission, which implies `publish`"
  @ingest "RequireIngestToken admits the ingest secret or an `admin` token only"

  @classified %{
    {:post, "/v1/data/mutate/:dataset"} => {:gated, @lifecycle},
    {:post, "/w/:workspace_slug/p/:project_slug/v1/data/mutate/:dataset"} => {:gated, @lifecycle},
    {:post, "/w/:workspace_slug/p/:project_slug/v:api_version/data/mutate/:dataset"} =>
      {:gated, @lifecycle},
    {:post, "/w/:workspace_slug/p/:project_slug/v:api_version/data/actions/:dataset"} =>
      {:gated, @lifecycle},
    {:post, "/v1/data/doc/:dataset/:type/:doc_id/ops"} => {:gated, @block_ops},
    {:post, "/v1/data/doc/:dataset/:type/:doc_id/fields/:field/ops"} => {:gated, @block_ops},
    {:post, "/w/:workspace_slug/p/:project_slug/v1/data/doc/:dataset/:type/:doc_id/ops"} =>
      {:gated, @block_ops},
    {:post,
     "/w/:workspace_slug/p/:project_slug/v1/data/doc/:dataset/:type/:doc_id/fields/:field/ops"} =>
      {:gated, @block_ops},
    {:post, "/w/:workspace_slug/p/:project_slug/v1/papers/:slug/ops"} => {:gated, @block_ops},
    {:post, "/v1/data/disconnect/:dataset/:doc_id"} => {:gated, "barkpark/content/edges.ex"},
    {:post, "/w/:workspace_slug/p/:project_slug/v1/data/disconnect/:dataset/:doc_id"} =>
      {:gated, "barkpark/content/edges.ex"},
    {:post, "/v1/data/schedules/:dataset"} => {:gated, "barkpark/content/scheduled_publishes.ex"},
    {:post, "/w/:workspace_slug/p/:project_slug/v1/data/schedules/:dataset"} =>
      {:gated, "barkpark/content/scheduled_publishes.ex"},
    {:post, "/w/:workspace_slug/p/:project_slug/v1/papers/:slug/masters"} =>
      {:gated, "barkpark/plugins/bulldocs/masters.ex"},
    {:post, "/w/:workspace_slug/p/:project_slug/v1/papers/:slug/masters/:master_id/insert"} =>
      {:gated, @block_ops},
    {:post, "/w/:workspace_slug/p/:project_slug/v1/papers/:slug/masters/blocks/:block_id/pin"} =>
      {:gated, @block_ops},
    {:post, "/w/:workspace_slug/p/:project_slug/v1/papers/:slug/masters/blocks/:block_id/detach"} =>
      {:gated, @block_ops},
    {:post, "/v1/media/:dataset/collections/:id/share"} =>
      {:gated, "barkpark/media/storage/share.ex"},
    {:delete, "/v1/media/:dataset/collections/:id/share"} =>
      {:gated, "barkpark/media/storage/share.ex"},
    {:post, "/w/:workspace_slug/p/:project_slug/v1/media/:dataset/collections/:id/share"} =>
      {:gated, "barkpark/media/storage/share.ex"},
    {:delete, "/w/:workspace_slug/p/:project_slug/v1/media/:dataset/collections/:id/share"} =>
      {:gated, "barkpark/media/storage/share.ex"},
    # The run publishes AS the scheduler through Lifecycle, gated then.
    {:delete, "/v1/data/schedules/:dataset/:schedule_id"} => {:not_publish, "cancels a schedule"},
    {:post, "/v1/data/schedules/:dataset/:schedule_id/pause"} =>
      {:not_publish, "pauses a schedule"},
    {:post, "/v1/data/schedules/:dataset/:schedule_id/resume"} =>
      {:not_publish, "re-arms a schedule; its run is gated as the scheduler"},
    {:delete, "/w/:workspace_slug/p/:project_slug/v1/data/schedules/:dataset/:schedule_id"} =>
      {:not_publish, "cancels a schedule"},
    {:post, "/w/:workspace_slug/p/:project_slug/v1/data/schedules/:dataset/:schedule_id/pause"} =>
      {:not_publish, "pauses a schedule"},
    {:post, "/w/:workspace_slug/p/:project_slug/v1/data/schedules/:dataset/:schedule_id/resume"} =>
      {:not_publish, "re-arms a schedule; its run is gated as the scheduler"},
    {:post, "/v1/data/revision/:dataset/:id/restore"} =>
      {:not_publish, "restores into the draft (Content.draft_id/1)"},
    {:post, "/w/:workspace_slug/p/:project_slug/v1/data/revision/:dataset/:id/restore"} =>
      {:not_publish, "restores into the draft (Content.draft_id/1)"},
    {:post, "/w/:workspace_slug/p/:project_slug/v1/data/doc/:dataset/:type/:doc_id/actions/:name"} =>
      {:not_publish,
       "a plugin's document action; the built-in publish is 404 unknown_action, and an action that publishes calls Content.publish_document/4"},
    {:post, "/v1/paperflow/papers/:slug/ops"} => {:admin_only, @ingest},
    {:post, "/v1/plugins/bulldocs/papers/:slug/ops"} => {:admin_only, @ingest},
    {:post, "/v1/plugins/bulldocs/sessions/:slug/ops"} => {:admin_only, @ingest},
    {:post, "/v1/plugins/sheets/:slug/ops"} => {:admin_only, @ingest},
    {:post, "/v1/shares"} => {:admin_only, @admin_only},
    {:delete, "/v1/shares"} => {:admin_only, @admin_only},
    {:post, "/v1/shares/media"} => {:admin_only, @admin_only},
    {:post, "/v1/shares/tokens"} => {:admin_only, @admin_only},
    {:delete, "/v1/shares/tokens/:token_id"} => {:admin_only, @admin_only},
    {:post, "/v1/admin/tokens/:id/seats/restore"} => {:admin_only, @admin_only},
    {:post, "/v1/shares/links"} =>
      {:not_publish, "mints a read link to a document; workspace-admin seat"},
    {:delete, "/v1/shares/links/:id"} => {:not_publish, "revokes a read link"},
    {:post, "/v1/shares/preview-links"} =>
      {:not_publish, "mints a draft preview link; workspace-admin seat"},
    {:delete, "/v1/shares/preview-links/:id"} => {:not_publish, "revokes a preview link"},
    {:post, "/api/workspaces/:workspace_slug/restore"} =>
      {:not_publish, "restores an archived workspace"}
  }

  defp publish_shaped_routes do
    BarkparkWeb.Router
    |> Phoenix.Router.routes()
    |> Enum.reject(&(&1.verb in [:get, :head, :options]))
    |> Enum.filter(&(&1.plug in @publish_controllers or Regex.match?(@publish_shape, &1.path)))
    |> Enum.map(&{&1.verb, &1.path})
    |> Enum.uniq()
  end

  test "census: every publish-shaped write route is classified" do
    routes = publish_shaped_routes()
    assert length(routes) > 10, "the census selected #{length(routes)} routes; the selector broke"

    unclassified = Enum.reject(routes, &Map.has_key?(@classified, &1))

    assert unclassified == [],
           "these write routes look like publishes but are not in @classified: " <>
             "#{inspect(unclassified)}. Name the door that refuses a token without " <>
             "`publish` (it must call Barkpark.Content.LiveWriteGate or Lifecycle's " <>
             "ensure_may_publish/1), or say why the route is not a publish."
  end

  test "census: every classified route still exists" do
    assert Map.keys(@classified) -- publish_shaped_routes() == []
  end

  test "census: every :gated door calls the gate" do
    lib = Path.expand("../../lib", __DIR__)

    for {route, {:gated, path}} <- @classified do
      source = File.read!(Path.join(lib, path))

      assert source =~ "LiveWriteGate." or source =~ "ensure_may_publish(",
             "#{inspect(route)} is :gated by #{path}, which no longer calls LiveWriteGate"
    end
  end

  test "the gate's predicate is the one Lifecycle and LiveWriteGate ask" do
    {:ok, token} =
      Auth.create_token("pp-ctx-#{System.unique_integer([:positive])}", "pp", @dataset, [
        "read",
        "write"
      ])

    ctx = CallerContext.from_token(token)

    assert TenancyAuth.publish_refused?(ctx, nil)

    assert Content.LiveWriteGate.check_seat(caller_context: ctx) ==
             {:error, :publish_not_permitted}

    assert Content.LiveWriteGate.check("drafts.x", caller_context: ctx) == :ok
  end
end
