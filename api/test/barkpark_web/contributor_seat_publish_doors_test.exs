defmodule BarkparkWeb.ContributorSeatPublishDoorsTest do
  @moduledoc """
  A `contributor` seat writes drafts and cannot publish (owner decision
  2026-10-10, task-348a4fbe24feede6).

  Each publish-side door is tried twice: once with a contributor seat, which
  must be refused and leave the published side unchanged, and once with a
  `member` seat holding the SAME token permissions, which must succeed. The
  member run is the control: it proves the refusal comes from the seat role
  and not from the fixture.

  Doors: the HTTP mutate batch (`publish`, `unpublish`, `delete` of a published
  document; the bp CLI's `doc publish`/`unpublish`/`delete` send exactly these
  ops), a PAT whose owner holds the contributor seat, the Studio Publish
  button, and `GET /v1/auth/token`'s `seat.can.publish`.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, Repo, TenancyFixtures}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.Membership
  alias BarkparkWeb.EditorPost

  @dataset "production"
  @type_name "notice"

  setup do
    ws_id = TenancyFixtures.default_workspace_id!()

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Notice",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "link", "type" => "reference", "to" => [%{"type" => @type_name}]}
          ]
        },
        @dataset
      )

    %{ws_id: ws_id}
  end

  # A write token whose seat in the Default workspace holds `role`.
  defp seated_token(ws_id, role) do
    raw = "contrib-#{role}-#{System.unique_integer([:positive])}"
    {:ok, token} = Auth.create_token(raw, "seat #{role}", @dataset, ~w(read write publish), ws_id)
    set_role!(token.id, "api_token", ws_id, role)
    {raw, token}
  end

  defp set_role!(principal_id, type, ws_id, role) do
    Membership
    |> Repo.get_by!(principal_id: principal_id, principal_type: type, workspace_id: ws_id)
    |> Ecto.Changeset.change(role: role)
    |> Repo.update!()
  end

  defp mutate(raw, mutations) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> raw)
    |> put_req_header("content-type", "application/json")
    |> post("/v1/data/mutate/#{@dataset}", Jason.encode!(%{"mutations" => mutations}))
  end

  defp new_id, do: "contrib-doc-#{System.unique_integer([:positive])}"

  defp create_draft!(id) do
    {:ok, _} =
      Content.create_document(@type_name, %{"doc_id" => id, "title" => "Draft"}, @dataset)
  end

  defp create_published!(id) do
    create_draft!(id)
    {:ok, _} = Content.publish_document(id, @type_name, @dataset)
  end

  defp referrer!(id) do
    {:ok, referrer} =
      Content.create_document(
        @type_name,
        %{
          "doc_id" => new_id(),
          "title" => "Referrer",
          "content" => %{"link" => %{"_type" => "reference", "_ref" => id}}
        },
        @dataset
      )

    {:ok, stored} = Content.get_document(referrer.doc_id, @type_name, @dataset)
    stored
  end

  defp published?(id), do: match?({:ok, _}, Content.get_document(id, @type_name, @dataset))

  defp assert_refused(conn) do
    body = json_response(conn, 403)
    assert body["error"]["code"] == "forbidden"
    assert body["error"]["reason"] == "publish_not_permitted"
  end

  describe "HTTP mutate batch" do
    test "a contributor creates and edits a draft", %{ws_id: ws_id} do
      {raw, _} = seated_token(ws_id, "contributor")
      id = new_id()

      conn =
        mutate(raw, [
          %{"create" => %{"_id" => id, "_type" => @type_name, "title" => "One"}},
          %{"patch" => %{"id" => id, "type" => @type_name, "set" => %{"title" => "Two"}}}
        ])

      assert json_response(conn, 200)
      assert {:ok, draft} = Content.get_document("drafts." <> id, @type_name, @dataset)
      assert draft.title == "Two"
      refute published?(id)
    end

    test "publish: refused for a contributor, allowed for a member", %{ws_id: ws_id} do
      {contrib, _} = seated_token(ws_id, "contributor")
      {member, _} = seated_token(ws_id, "member")
      id = new_id()
      create_draft!(id)

      op = [%{"publish" => %{"id" => id, "type" => @type_name}}]

      assert_refused(mutate(contrib, op))
      refute published?(id)
      assert {:ok, _} = Content.get_document("drafts." <> id, @type_name, @dataset)

      assert json_response(
               mutate(member, [
                 %{
                   "publish" =>
                     BarkparkWeb.PublishReviewTestHelpers.approve_token(
                       member,
                       @dataset,
                       id,
                       @type_name
                     )
                 }
               ]),
               200
             )

      assert published?(id)
    end

    # task-0d5ac677450d4c8c: the direct publish (createOrReplace + publish:
    # true) is a publish too. It skipped the seat gate, so a contributor
    # changed the published row through it.
    test "direct publish: refused for a contributor, the published row unchanged", %{
      ws_id: ws_id
    } do
      {contrib, _} = seated_token(ws_id, "contributor")
      [live, fresh] = [new_id(), new_id()]
      create_published!(live)

      for id <- [live, fresh] do
        op = [
          %{
            "createOrReplace" => %{"_id" => id, "_type" => @type_name, "title" => "Direct"},
            "publish" => true
          }
        ]

        assert_refused(mutate(contrib, op))
      end

      assert {:ok, %{title: "Draft"}} = Content.get_document(live, @type_name, @dataset)
      refute published?(fresh)
    end

    test "direct publish: allowed for owner, admin and member seats", %{ws_id: ws_id} do
      for role <- ~w(owner admin member) do
        {raw, _} = seated_token(ws_id, role)
        id = new_id()

        op = [
          %{
            "createOrReplace" => %{"_id" => id, "_type" => @type_name, "title" => role},
            "publish" => true
          }
        ]

        assert json_response(mutate(raw, op), 200), role
        assert {:ok, %{title: ^role}} = Content.get_document(id, @type_name, @dataset)
      end
    end

    test "direct publish: a read-only token is refused; a contributor's draft write still lands",
         %{
           ws_id: ws_id
         } do
      ro = "contrib-ro-#{System.unique_integer([:positive])}"
      {:ok, _} = Auth.create_token(ro, "seat ro", @dataset, ["read"], ws_id)
      id = new_id()
      doc = %{"_id" => id, "_type" => @type_name, "title" => "T"}

      assert mutate(ro, [%{"createOrReplace" => doc, "publish" => true}]).status == 403
      refute published?(id)

      {contrib, _} = seated_token(ws_id, "contributor")
      assert json_response(mutate(contrib, [%{"createOrReplace" => doc}]), 200)
      assert {:ok, _} = Content.get_document("drafts." <> id, @type_name, @dataset)
      refute published?(id)
    end

    test "a publish op inside a batch with draft writes rolls the whole batch back",
         %{ws_id: ws_id} do
      {contrib, _} = seated_token(ws_id, "contributor")
      id = new_id()

      conn =
        mutate(contrib, [
          %{"create" => %{"_id" => id, "_type" => @type_name, "title" => "One"}},
          %{"publish" => %{"id" => id, "type" => @type_name}}
        ])

      assert_refused(conn)
      refute published?(id)
    end

    test "unpublish: refused for a contributor, allowed for a member", %{ws_id: ws_id} do
      {contrib, _} = seated_token(ws_id, "contributor")
      {member, _} = seated_token(ws_id, "member")
      id = new_id()
      create_published!(id)

      op = [%{"unpublish" => %{"id" => id, "type" => @type_name}}]

      assert_refused(mutate(contrib, op))
      assert published?(id)

      assert json_response(mutate(member, op), 200)
      refute published?(id)
    end

    test "delete of a published document: refused for a contributor, allowed for a member",
         %{ws_id: ws_id} do
      {contrib, _} = seated_token(ws_id, "contributor")
      {member, _} = seated_token(ws_id, "member")
      id = new_id()
      create_published!(id)

      op = [%{"delete" => %{"id" => id, "type" => @type_name}}]

      assert_refused(mutate(contrib, op))
      assert published?(id)

      assert json_response(mutate(member, op), 200)
      refute published?(id)
    end

    test "delete of a draft-only document is allowed for a contributor", %{ws_id: ws_id} do
      {contrib, _} = seated_token(ws_id, "contributor")
      id = new_id()
      create_draft!(id)

      assert json_response(
               mutate(contrib, [%{"delete" => %{"id" => id, "type" => @type_name}}]),
               200
             )

      assert {:error, :not_found} = Content.get_document("drafts." <> id, @type_name, @dataset)
    end

    test "a PAT whose owner holds a contributor seat cannot publish", %{ws_id: ws_id} do
      user =
        Barkpark.AccountsFixtures.register_user(
          "contrib-#{System.unique_integer([:positive])}@example.com"
        )

      {:ok, _} = TenancyAuth.create_membership(ws_id, user.id, "contributor", "user")

      raw = "contrib-pat-#{System.unique_integer([:positive])}"
      {:ok, token} = Auth.create_token(raw, "pat", @dataset, ~w(read write publish), ws_id)

      token
      |> Ecto.Changeset.change(owner_user_id: user.id)
      |> Repo.update!()

      id = new_id()
      create_draft!(id)

      assert_refused(mutate(raw, [%{"publish" => %{"id" => id, "type" => @type_name}}]))
      refute published?(id)
    end
  end

  describe "Studio" do
    test "a contributor cannot see or push Publish", %{conn: conn, ws_id: ws_id} do
      {raw, _} = seated_token(ws_id, "contributor")
      id = new_id()
      create_draft!(id)

      conn = init_test_session(conn, %{"api_token" => raw})
      {:ok, view, _} = live(conn, scoped_studio("/d/#{@dataset}/studio/#{@type_name}/#{id}"))

      html = BarkparkWeb.EditorPost.press(view, "publish")

      assert html =~ "cannot publish"
      refute published?(id)
      refute has_element?(view, ~s(button[phx-click="publish"]))
    end

    test "the LiveView gate refuses publish and unpublish before any handler runs",
         %{conn: conn, ws_id: ws_id} do
      {raw, _} = seated_token(ws_id, "contributor")
      id = new_id()
      create_published!(id)

      conn = init_test_session(conn, %{"api_token" => raw})
      {:ok, view, _} = live(conn, scoped_studio("/d/#{@dataset}/studio/#{@type_name}/#{id}"))

      assert BarkparkWeb.Studio.Caps.classify("confirm-unpublish") == :publish
      html = BarkparkWeb.EditorPost.press(view, "confirm-unpublish")
      assert html =~ "cannot publish"
      assert published?(id)
      refute has_element?(view, ~s(button[phx-click="unpublish"]))
      refute has_element?(view, ~s(button[phx-click="delete-doc"]))

      referrer = referrer!(id)
      assert {:ok, published} = Content.get_document(id, @type_name, @dataset)

      params = Map.put(EditorPost.mark(view), "disconnect", "true")
      assert render_hook(view, "confirm-delete", params) =~ "cannot publish"
      assert {:ok, ^published} = Content.get_document(id, @type_name, @dataset)
      assert {:ok, ^referrer} = Content.get_document(referrer.doc_id, @type_name, @dataset)
    end

    test "a publish between the gate and delete leaves the referrer unchanged",
         %{conn: conn, ws_id: ws_id} do
      {raw, _} = seated_token(ws_id, "contributor")
      id = new_id()
      create_draft!(id)
      referrer = referrer!(id)

      conn = init_test_session(conn, %{"api_token" => raw})
      {:ok, view, _} = live(conn, scoped_studio("/d/#{@dataset}/studio/#{@type_name}/#{id}"))
      test_pid = self()

      # Place the other writer's publish after the Caps preflight and before
      # the delete handler, so the interleaving doesn't depend on timing.
      :sys.replace_state(view.pid, fn state ->
        socket =
          Phoenix.LiveView.attach_hook(state.socket, :publish_before_delete, :handle_event, fn
            "confirm-delete", _, socket ->
              {:ok, published} = Content.publish_document(id, @type_name, @dataset)
              send(test_pid, {:published, published})
              {:cont, socket}

            _, _, socket ->
              {:cont, socket}
          end)

        %{state | socket: socket}
      end)

      render_hook(view, "confirm-delete", Map.put(EditorPost.mark(view), "disconnect", "true"))

      assert_received {:published, published}
      assert {:ok, ^referrer} = Content.get_document(referrer.doc_id, @type_name, @dataset)
      assert {:ok, %{rev: rev, content: content}} = Content.get_document(id, @type_name, @dataset)
      assert {rev, content} == {published.rev, published.content}

      assert {:error, :not_found} =
               Content.get_document(Content.draft_id(id), @type_name, @dataset)
    end

    for event <- ~w(discard-draft confirm-discard) do
      test "a contributor cannot #{event} on a published document",
           %{conn: conn, ws_id: ws_id} do
        {raw, _} = seated_token(ws_id, "contributor")
        id = new_id()
        create_published!(id)
        {:ok, _} = create_draft!(id)
        {:ok, draft} = Content.get_document(Content.draft_id(id), @type_name, @dataset)
        {:ok, published} = Content.get_document(id, @type_name, @dataset)

        conn = init_test_session(conn, %{"api_token" => raw})

        {:ok, view, _} =
          live(conn, scoped_studio("/d/#{@dataset}/studio/#{@type_name}/#{draft.doc_id}"))

        html = render_hook(view, unquote(event), EditorPost.mark(view))

        assert {:ok, ^draft} = Content.get_document(draft.doc_id, @type_name, @dataset)
        assert {:ok, ^published} = Content.get_document(id, @type_name, @dataset)
        refute html =~ ~s(data-test-id="discard-draft-modal")
        assert html =~ "cannot publish"
      end
    end

    test "a contributor can remove their own never-published draft",
         %{conn: conn, ws_id: ws_id} do
      {raw, token} = seated_token(ws_id, "contributor")
      id = new_id()

      {:ok, draft} =
        Content.create_document(@type_name, %{"doc_id" => id, "title" => "Draft"}, @dataset,
          workspace_id: ws_id,
          caller_context: Content.CallerContext.from_token(token)
        )

      conn = init_test_session(conn, %{"api_token" => raw})
      {:ok, view, _} = live(conn, scoped_studio("/d/#{@dataset}/studio/#{@type_name}/#{id}"))

      referrer = referrer!(id)
      EditorPost.press(view, "delete-doc")
      render_hook(view, "confirm-delete", Map.put(EditorPost.mark(view), "disconnect", "true"))
      assert {:ok, disconnected} = Content.get_document(referrer.doc_id, @type_name, @dataset)
      assert disconnected.content == Map.delete(referrer.content, "link")

      assert {:error, :not_found} = Content.get_document(draft.doc_id, @type_name, @dataset)
      assert {:error, :not_found} = Content.get_document(id, @type_name, @dataset)
    end

    test "the gate's own question: Caps.publish_refused?/1 on the socket assigns",
         %{ws_id: ws_id} do
      {_, contributor} = seated_token(ws_id, "contributor")
      {_, member} = seated_token(ws_id, "member")
      ws = %{id: ws_id}

      assert BarkparkWeb.Studio.Caps.publish_refused?(%{
               current_workspace: ws,
               api_token: contributor
             })

      refute BarkparkWeb.Studio.Caps.publish_refused?(%{current_workspace: ws, api_token: member})
    end

    test "a contributor still edits the draft in Studio", %{conn: conn, ws_id: ws_id} do
      {raw, _} = seated_token(ws_id, "contributor")
      id = new_id()
      create_draft!(id)

      conn = init_test_session(conn, %{"api_token" => raw})
      {:ok, view, _} = live(conn, scoped_studio("/d/#{@dataset}/studio/#{@type_name}/#{id}"))

      BarkparkWeb.EditorPost.change(view, %{"doc" => %{"title" => "Edited"}})

      assert {:ok, draft} = Content.get_document("drafts." <> id, @type_name, @dataset)
      assert draft.title == "Edited"
    end

    for role <- ~w(owner admin member) do
      test "the Publish button works for a #{role}", %{conn: conn, ws_id: ws_id} do
        {raw, _} = seated_token(ws_id, unquote(role))
        id = new_id()
        create_draft!(id)

        conn = init_test_session(conn, %{"api_token" => raw})
        {:ok, view, _} = live(conn, scoped_studio("/d/#{@dataset}/studio/#{@type_name}/#{id}"))

        assert has_element?(view, ~s(button[phx-click="publish"]))
        BarkparkWeb.PublishReviewTestHelpers.publish(view)
        assert published?(id)
      end
    end
  end

  describe "GET /v1/auth/token" do
    test "reports seat.can.publish false for a contributor, true for a member",
         %{ws_id: ws_id} do
      for {role, can_publish} <- [{"contributor", false}, {"member", true}] do
        {raw, _} = seated_token(ws_id, role)

        body =
          scoped_conn()
          |> put_req_header("authorization", "Bearer " <> raw)
          |> get("/v1/auth/token")
          |> json_response(200)

        assert body["seat"]["role"] == role
        assert body["seat"]["can"]["write"] == true
        assert body["seat"]["can"]["publish"] == can_publish
      end
    end
  end
end
