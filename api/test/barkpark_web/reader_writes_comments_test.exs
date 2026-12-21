defmodule BarkparkWeb.ReaderWritesCommentsTest do
  @moduledoc """
  Read seats may add and resolve comments (task-97702b326b8bfd6d; owner
  decision 2026-10-10, lead ruling "A, narrowed").

  A type opts in with `readerWrites`. A read seat may create it, patch the
  listed fields on anyone's document, patch everything only on a document the
  server recorded it as creating, and publish only what it just wrote. The
  negative tests prove the rest stays forbidden: another viewer's comment
  body, an unflagged type, delete, unpublish, a bare publish, and every other
  write route.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, Repo, TenancyFixtures}
  alias BarkparkWeb.{EditorPost, PageSeen}

  @dataset "production"
  @comment "studioComment"

  setup do
    ws_id = TenancyFixtures.default_workspace_id!()

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @comment,
          "title" => "Studio comment",
          "visibility" => "private",
          "readerWrites" => %{
            "create" => true,
            "patchFields" => ["state", "resolvedAt", "resolvedBy"]
          },
          "fields" => [
            %{"name" => "message", "type" => "text"},
            %{"name" => "state", "type" => "string"},
            %{"name" => "resolvedAt", "type" => "string"},
            %{"name" => "resolvedBy", "type" => "string"}
          ]
        },
        @dataset
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "post",
          "title" => "Post",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "type" => "string"}]
        },
        @dataset
      )

    %{
      ws_id: ws_id,
      viewer1: token!(ws_id, ["read"]),
      viewer2: token!(ws_id, ["read"]),
      writer: token!(ws_id, ~w(read write publish))
    }
  end

  defp token!(ws_id, perms) do
    raw = "rw-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(raw, "rw", @dataset, perms, ws_id)
    raw
  end

  defp mutate(raw, mutations) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> raw)
    |> put_req_header("content-type", "application/json")
    |> post("/v1/data/mutate/#{@dataset}", Jason.encode!(%{"mutations" => mutations}))
  end

  defp new_id, do: "rw-comment-#{System.unique_integer([:positive])}"

  defp add_comment(raw, id, message) do
    mutate(raw, [
      %{
        "create" => %{
          "_id" => id,
          "_type" => @comment,
          "message" => message,
          "state" => "open"
        }
      },
      %{"publish" => %{"id" => id, "type" => @comment}}
    ])
  end

  defp published(id, type \\ @comment) do
    {:ok, doc} = Content.get_document(id, type, @dataset)
    doc
  end

  defp assert_refused(conn) do
    body = json_response(conn, 403)
    assert body["error"]["code"] == "forbidden"
    assert body["error"]["reason"] == "reader_write_not_permitted"
    body
  end

  test "a viewer adds a comment (create + publish)", %{viewer1: v1} do
    id = new_id()
    assert json_response(add_comment(v1, id, "hello"), 200)
    assert published(id).content["message"] == "hello"
  end

  test "another viewer resolves it (listed fields only)", %{viewer1: v1, viewer2: v2} do
    id = new_id()
    assert json_response(add_comment(v1, id, "hello"), 200)

    patch = %{"patch" => %{"id" => id, "type" => @comment, "set" => %{"state" => "resolved"}}}
    publish = %{"publish" => %{"id" => id, "type" => @comment}}

    assert json_response(mutate(v2, [patch, publish]), 428)["error"]["code"] ==
             "publish_approval_required"

    assert {:error, :not_found} = draft(id)
    assert json_response(mutate(v2, [patch]), 200)
    studio(v2, @comment, id) |> BarkparkWeb.PublishReviewTestHelpers.publish()
    assert published(id).content["state"] == "resolved"
  end

  test "NEGATIVE: a viewer cannot edit another viewer's comment body", %{viewer1: v1, viewer2: v2} do
    id = new_id()
    assert json_response(add_comment(v1, id, "original"), 200)

    body =
      mutate(v2, [
        %{"patch" => %{"id" => id, "type" => @comment, "set" => %{"message" => "rewritten"}}},
        %{"publish" => %{"id" => id, "type" => @comment}}
      ])
      |> assert_refused()

    assert body["error"]["message"] =~ "message"
    assert published(id).content["message"] == "original"
    assert {:error, :not_found} = Content.get_document("drafts." <> id, @comment, @dataset)

    # Mixing an allowed field in does not smuggle the body through.
    mutate(v2, [
      %{
        "patch" => %{
          "id" => id,
          "type" => @comment,
          "set" => %{"state" => "resolved", "message" => "rewritten"}
        }
      }
    ])
    |> assert_refused()

    # Nor does unset.
    mutate(v2, [%{"patch" => %{"id" => id, "type" => @comment, "unset" => ["message"]}}])
    |> assert_refused()
  end

  # task-6e14a9d3a1a815ab: a read seat's create over an EXISTING id minted a
  # draft of someone else's comment, and its publish replaced the comment.
  test "NEGATIVE: a viewer cannot create over another viewer's comment", %{
    viewer1: v1,
    viewer2: v2
  } do
    id = new_id()
    assert json_response(add_comment(v1, id, "mine"), 200)

    assert_refused(add_comment(v2, id, "taken over"))
    assert published(id).content["message"] == "mine"

    for kind <- ["create", "createIfNotExists"] do
      conn =
        mutate(v2, [
          %{kind => %{"_id" => id, "_type" => @comment, "message" => "x", "state" => "open"}}
        ])

      assert_refused(conn)
    end

    # A draft-only id is taken too.
    draft_id = new_id()

    assert json_response(
             mutate(v1, [
               %{"create" => %{"_id" => draft_id, "_type" => @comment, "message" => "d"}}
             ]),
             200
           )

    assert_refused(add_comment(v2, draft_id, "taken over"))
    assert published(id).content["message"] == "mine"
  end

  test "the creator may edit its own comment body", %{viewer1: v1} do
    id = new_id()
    assert json_response(add_comment(v1, id, "draft one"), 200)

    patch = %{"patch" => %{"id" => id, "type" => @comment, "set" => %{"message" => "edited"}}}
    publish = %{"publish" => %{"id" => id, "type" => @comment}}

    assert json_response(mutate(v1, [patch, publish]), 428)["error"]["code"] ==
             "publish_approval_required"

    assert {:error, :not_found} = draft(id)
    assert json_response(mutate(v1, [patch]), 200)
    studio(v1, @comment, id) |> BarkparkWeb.PublishReviewTestHelpers.publish()
    assert published(id).content["message"] == "edited"
  end

  test "control: a write seat edits any comment", %{viewer1: v1, writer: w} do
    id = new_id()
    assert json_response(add_comment(v1, id, "original"), 200)

    patch = %{"patch" => %{"id" => id, "type" => @comment, "set" => %{"message" => "by writer"}}}
    publish = %{"publish" => %{"id" => id, "type" => @comment}}

    assert json_response(mutate(w, [patch, publish]), 428)["error"]["code"] ==
             "publish_approval_required"

    assert {:error, :not_found} = draft(id)
    assert json_response(mutate(w, [patch]), 200)
    op = BarkparkWeb.PublishReviewTestHelpers.approve_token(w, @dataset, id, @comment)
    assert json_response(mutate(w, [%{"publish" => op}]), 200)
    assert published(id).content["message"] == "by writer"
  end

  # task-1226ac306d786211: under Option B a patch + publish needs a signed
  # review, and the review door refused every read seat, so a viewer could
  # not publish an edit of its own comment over the API. The door now admits
  # a read seat on a readerWrites type, judged as the Studio judges it.
  describe "Option B: a viewer publishes through publish-review" do
    defp review(raw, type, id) do
      scoped_conn()
      |> put_req_header("authorization", "Bearer " <> raw)
      |> put_req_header("content-type", "application/json")
      |> post("/v1/data/publish-review/#{@dataset}", Jason.encode!(%{"id" => id, "type" => type}))
    end

    defp approved(raw, type, id) do
      %{"review" => token} = json_response(review(raw, type, id), 200)

      %{
        "publish" => %{
          "id" => id,
          "type" => type,
          "publishApproval" => %{"confirm" => true, "review" => token}
        }
      }
    end

    test "the creator reviews and publishes an edit of its own comment", %{viewer1: v1} do
      id = new_id()
      assert json_response(add_comment(v1, id, "draft one"), 200)
      patch = %{"patch" => %{"id" => id, "type" => @comment, "set" => %{"message" => "edited"}}}
      assert json_response(mutate(v1, [patch]), 200)

      assert json_response(mutate(v1, [approved(v1, @comment, id)]), 200)
      assert published(id).content["message"] == "edited"
    end

    test "another viewer reviews and publishes a resolve", %{viewer1: v1, viewer2: v2} do
      id = new_id()
      assert json_response(add_comment(v1, id, "hello"), 200)
      patch = %{"patch" => %{"id" => id, "type" => @comment, "set" => %{"state" => "resolved"}}}
      assert json_response(mutate(v2, [patch]), 200)

      assert json_response(mutate(v2, [approved(v2, @comment, id)]), 200)
      assert published(id).content["state"] == "resolved"
      assert published(id).content["message"] == "hello"
    end

    test "NEGATIVE: a viewer may not review or publish a non-comment", %{
      viewer1: v1,
      writer: w
    } do
      post_id = "rw-post-#{System.unique_integer([:positive])}"

      assert json_response(
               mutate(w, [%{"create" => %{"_id" => post_id, "_type" => "post", "title" => "x"}}]),
               200
             )

      review(v1, "post", post_id) |> assert_refused()
      mutate(v1, [approved(w, "post", post_id)]) |> assert_refused()
      assert {:error, :not_found} = Content.get_document(post_id, "post", @dataset)
    end

    test "NEGATIVE: a viewer may not publish another viewer's body edit", %{
      viewer1: v1,
      viewer2: v2
    } do
      id = new_id()
      assert json_response(add_comment(v1, id, "original"), 200)
      patch = %{"patch" => %{"id" => id, "type" => @comment, "set" => %{"message" => "unsent"}}}
      assert json_response(mutate(v1, [patch]), 200)

      review(v2, @comment, id) |> assert_refused()
      mutate(v2, [approved(v1, @comment, id)]) |> assert_refused()
      assert published(id).content["message"] == "original"
      assert {:ok, %{content: %{"message" => "unsent"}}} = draft(id)
    end
  end

  describe "NEGATIVE: everything else stays forbidden to a viewer" do
    test "an unflagged type: create, patch, publish", %{viewer1: v1, writer: w} do
      post_id = "rw-post-#{System.unique_integer([:positive])}"

      mutate(v1, [%{"create" => %{"_id" => post_id, "_type" => "post", "title" => "x"}}])
      |> assert_refused()

      assert json_response(
               mutate(w, [%{"create" => %{"_id" => post_id, "_type" => "post", "title" => "x"}}]),
               200
             )

      op = BarkparkWeb.PublishReviewTestHelpers.approve_token(w, @dataset, post_id, "post")
      assert json_response(mutate(w, [%{"publish" => op}]), 200)

      mutate(v1, [%{"patch" => %{"id" => post_id, "type" => "post", "set" => %{"title" => "y"}}}])
      |> assert_refused()

      assert published(post_id, "post").title == "x"
    end

    test "delete, unpublish, discardDraft and createOrReplace on a comment", %{viewer1: v1} do
      id = new_id()
      assert json_response(add_comment(v1, id, "mine"), 200)

      for op <- [
            %{"delete" => %{"id" => id, "type" => @comment}},
            %{"unpublish" => %{"id" => id, "type" => @comment}},
            %{"discardDraft" => %{"id" => id, "type" => @comment}},
            %{"createOrReplace" => %{"_id" => id, "_type" => @comment, "message" => "x"}}
          ] do
        mutate(v1, [op]) |> assert_refused()
      end

      assert published(id).content["message"] == "mine"
    end

    test "a bare publish of a draft it did not write in the batch", %{viewer1: v1, writer: w} do
      id = new_id()

      assert json_response(
               mutate(w, [%{"create" => %{"_id" => id, "_type" => @comment, "message" => "w"}}]),
               200
             )

      mutate(v1, [%{"publish" => %{"id" => id, "type" => @comment}}]) |> assert_refused()
      assert {:error, :not_found} = Content.get_document(id, @comment, @dataset)
    end

    test "an empty batch is refused, not a silent 200", %{viewer1: v1} do
      mutate(v1, []) |> assert_refused()
    end

    test "other write routes keep their 403", %{viewer1: v1} do
      conn =
        scoped_conn()
        |> put_req_header("authorization", "Bearer " <> v1)
        |> put_req_header("content-type", "application/json")
        |> post(
          "/v1/data/revision/#{@dataset}/#{Ecto.UUID.generate()}/restore?type=#{@comment}",
          "{}"
        )

      body = json_response(conn, 403)
      refute body["error"]["reason"] == "reader_write_not_permitted"
    end
  end

  test "the schema refuses a malformed readerWrites" do
    assert {:error, %Ecto.Changeset{} = cs} =
             Content.upsert_schema(
               %{
                 "name" => "rwBad",
                 "title" => "Bad",
                 "readerWrites" => %{"create" => "yes", "deleteAll" => true}
               },
               @dataset
             )

    assert Keyword.has_key?(cs.errors, :reader_writes)
  end

  describe "LiveView Studio agrees with the API (Caps gate)" do
    defp studio(raw, type, id) do
      conn = Plug.Test.init_test_session(scoped_conn(), %{"api_token" => raw})
      {:ok, view, _} = live(conn, scoped_studio("/d/#{@dataset}/studio/#{type}/#{id}"))
      view
    end

    defp draft(id), do: Content.get_document("drafts." <> id, @comment, @dataset)

    test "another viewer resolves in Studio, cannot rewrite the body", %{viewer1: v1, viewer2: v2} do
      id = new_id()
      assert json_response(add_comment(v1, id, "original"), 200)
      view = studio(v2, @comment, id)

      BarkparkWeb.EditorPost.change(view, %{"doc" => %{"message" => "rewritten"}})
      assert {:error, :not_found} = draft(id)

      BarkparkWeb.EditorPost.change(view, %{"doc" => %{"state" => "resolved"}})
      assert {:ok, d} = draft(id)
      assert d.content["state"] == "resolved"
      assert d.content["message"] == "original"

      BarkparkWeb.PublishReviewTestHelpers.publish(view)
      assert published(id).content["state"] == "resolved"
      assert published(id).content["message"] == "original"
    end

    test "the creator edits its own body in Studio", %{viewer1: v1} do
      id = new_id()
      assert json_response(add_comment(v1, id, "mine"), 200)
      view = studio(v1, @comment, id)

      BarkparkWeb.EditorPost.change(view, %{"doc" => %{"message" => "edited"}})
      assert {:ok, d} = draft(id)
      assert d.content["message"] == "edited"
    end

    test "a named Classic save writes the allowed field on its own", %{viewer1: v1, viewer2: v2} do
      id = new_id()
      assert json_response(add_comment(v1, id, "original"), 200)
      original = published(id)
      view = studio(v2, @comment, id)

      seen = accept_initial_fields(view)

      EditorPost.hook(view, "save", %{
        "_bp_seen" => seen,
        "doc" => %{"state" => "resolved"}
      })

      assert {:ok, saved} = draft(id)
      assert saved.content == Map.put(original.content, "state", "resolved")
      assert published(id) == original
    end

    for event <- ~w(autosave save publish) do
      test "Classic #{event} refuses a readerWrites token that expired after mount",
           %{viewer1: v1, viewer2: v2} do
        id = new_id()
        assert json_response(add_comment(v1, id, "original"), 200)
        original = published(id)
        view = studio(v2, @comment, id)
        seen = accept_initial_fields(view)

        EditorPost.hook(view, "autosave", %{"_bp_seen" => seen, "doc" => %{"state" => "resolved"}})

        assert {:ok, saved} = draft(id)
        assert saved.content["state"] == "resolved"

        Auth.ApiToken
        |> Repo.get_by!(token_hash: Auth.ApiToken.hash_token(v2))
        |> Ecto.Changeset.change(
          expires_at: DateTime.utc_now() |> DateTime.add(-60) |> DateTime.truncate(:second)
        )
        |> Repo.update!()

        render_hook(
          view,
          unquote(event),
          EditorPost.named(view, %{"doc" => %{"state" => "triaged"}})
        )

        assert published(id) == original
        assert draft(id) == {:ok, saved}
      end
    end

    defp accept_initial_fields(view) do
      assert_push_event(view, "bp:form-born", %{seqs: seqs, oks: oks})

      view
      |> PageSeen.seen()
      |> Map.merge(seqs)
      |> Map.put("v", 2)
      |> PageSeen.take(oks)
      |> Jason.encode!()
    end

    test "a viewer still cannot edit an unflagged type in Studio", %{viewer1: v1, writer: w} do
      post_id = "rw-post-#{System.unique_integer([:positive])}"

      assert json_response(
               mutate(w, [%{"create" => %{"_id" => post_id, "_type" => "post", "title" => "x"}}]),
               200
             )

      view = studio(v1, "post", post_id)
      BarkparkWeb.EditorPost.change(view, %{"doc" => %{"title" => "y"}})
      assert {:ok, d} = Content.get_document("drafts." <> post_id, "post", @dataset)
      assert d.title == "x"
    end

    test "Caps.classify keeps delete refused for a viewer on a comment", %{viewer1: v1} do
      id = new_id()
      assert json_response(add_comment(v1, id, "mine"), 200)
      view = studio(v1, @comment, id)

      BarkparkWeb.EditorPost.press(view, "confirm-delete")
      assert published(id).content["message"] == "mine"
    end
  end
end
