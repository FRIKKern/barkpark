defmodule BarkparkWeb.ReaderReviewSnapshotTest do
  @moduledoc """
  A read seat's publish-review is judged on the SAME draft and published rows
  the review then diffs and signs (task-1226ac306d786211, review P1).

  Before, the door judged one read of the draft and the review made a second:
  an edit landing between them rode a resolve-only judgment into the returned
  diff and the signed token. These tests land that edit right after the
  judgment and prove it never reaches the review, and that a refused or
  missing draft returns the refusal alone.
  """
  # @impacted-by lib/barkpark/content/reader_writes.ex
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, TenancyFixtures}
  alias Barkpark.Content.{CallerContext, PublishApproval, ReaderWrites}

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
          "readerWrites" => %{"create" => true, "patchFields" => ["state"]},
          "fields" => [
            %{"name" => "message", "type" => "text"},
            %{"name" => "state", "type" => "string"}
          ]
        },
        @dataset
      )

    %{ws_id: ws_id, viewer1: token!(ws_id), viewer2: token!(ws_id)}
  end

  defp token!(ws_id) do
    raw = "rws-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(raw, "rws", @dataset, ["read"], ws_id)
    raw
  end

  defp mutate(raw, mutations) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> raw)
    |> put_req_header("content-type", "application/json")
    |> post("/v1/data/mutate/#{@dataset}", Jason.encode!(%{"mutations" => mutations}))
  end

  defp set(raw, id, fields),
    do: mutate(raw, [%{"patch" => %{"id" => id, "type" => @comment, "set" => fields}}])

  defp new_comment(raw, fields \\ %{}) do
    id = "rws-#{System.unique_integer([:positive])}"

    comment = %{"_id" => id, "_type" => @comment, "message" => "hello", "state" => "open"}

    assert json_response(
             mutate(raw, [
               %{"create" => Map.merge(comment, fields)},
               %{"publish" => %{"id" => id, "type" => @comment}}
             ]),
             200
           )

    id
  end

  # The reader gate the controller passes, wrapped to record what it judged
  # and to run `after_judgment` (a concurrent edit) the moment it has ruled.
  defp review(raw, ws_id, id, type \\ @comment, after_judgment \\ fn -> :ok end) do
    {:ok, token} = Auth.verify_token(raw)
    opts = [workspace_id: ws_id, caller_context: CallerContext.from_token(token)]
    test = self()

    gate = fn draft, published ->
      verdict = ReaderWrites.check_review(type, draft, published, @dataset, opts)
      send(test, {:judged, draft, verdict})
      after_judgment.()
      verdict
    end

    PublishApproval.review(id, type, @dataset, [source: :api, authorize_review: gate] ++ opts)
  end

  defp published_message(id) do
    {:ok, doc} = Content.get_document(id, @comment, @dataset)
    doc.content["message"]
  end

  test "a state-only reader cannot publish another author's added null", %{
    viewer1: author,
    viewer2: reader
  } do
    id = new_comment(author)
    {:ok, original} = Content.get_document(id, @comment, @dataset)
    refute Map.has_key?(original.content, "extra")
    assert json_response(set(author, id, %{"state" => "resolved", "extra" => nil}), 200)

    assert {:ok, %{content: %{"extra" => nil}}} =
             Content.get_document("drafts." <> id, @comment, @dataset)

    review =
      scoped_conn()
      |> put_req_header("authorization", "Bearer " <> reader)
      |> post("/v1/data/publish-review/#{@dataset}", %{"id" => id, "type" => @comment})

    if review.status == 200 do
      approval = %{"confirm" => true, "review" => json_response(review, 200)["review"]}
      op = %{"id" => id, "type" => @comment, "publishApproval" => approval}
      assert json_response(mutate(reader, [%{"publish" => op}]), 200)
    end

    {:ok, live} = Content.get_document(id, @comment, @dataset)
    assert {review.status, Map.fetch(live.content, "extra")} == {403, :error}
  end

  test "a state-only reader cannot publish removal of another author's null", %{
    ws_id: ws,
    viewer1: author,
    viewer2: reader
  } do
    id = new_comment(author, %{"extra" => nil})
    assert {:ok, %{content: %{"extra" => nil}}} = Content.get_document(id, @comment, @dataset)

    patch = %{
      "id" => id,
      "type" => @comment,
      "unset" => ["extra"],
      "set" => %{"state" => "resolved"}
    }

    assert json_response(mutate(author, [%{"patch" => patch}]), 200)
    assert {:ok, draft} = Content.get_document("drafts." <> id, @comment, @dataset)
    refute Map.has_key?(draft.content, "extra")
    assert {:error, {:reader_write_refused, _}} = review(reader, ws, id)
  end

  test "an edit after the judgment never enters the diff or the signed review", %{
    ws_id: ws,
    viewer1: v1,
    viewer2: v2
  } do
    id = new_comment(v1)
    assert json_response(set(v2, id, %{"state" => "resolved"}), 200)

    # The creator rewrites the body right after viewer2's resolve was judged.
    hijack = fn -> assert json_response(set(v1, id, %{"message" => "rewritten"}), 200) end

    assert {:ok, review} = review(v2, ws, id, @comment, hijack)
    assert_received {:judged, judged, :ok}

    assert review.draftRevision == judged.rev
    assert review.result.content["message"] == "hello"
    assert review.result.content["state"] == "resolved"

    # The token names the judged revision, so it cannot publish the rewrite.
    publish = %{
      "publish" => %{
        "id" => id,
        "type" => @comment,
        "publishApproval" => %{"confirm" => true, "review" => review.review}
      }
    }

    refute mutate(v2, [publish]).status == 200
    assert published_message(id) == "hello"
  end

  test "a refused snapshot returns the refusal alone: no diff, no token", %{
    ws_id: ws,
    viewer1: v1,
    viewer2: v2
  } do
    id = new_comment(v1)
    assert json_response(set(v1, id, %{"message" => "rewritten"}), 200)

    assert {:error, {:reader_write_refused, _}} = review(v2, ws, id)
    assert_received {:judged, %{content: %{"message" => "rewritten"}}, {:error, _}}
  end

  test "a missing draft is refused like a forbidden one, on any type", %{
    ws_id: ws,
    viewer2: v2
  } do
    assert {:error, {:reader_write_refused, msg}} = review(v2, ws, "rws-missing")
    assert msg =~ "may publish only its own"
    assert_received {:judged, nil, _}

    assert {:error, {:reader_write_refused, msg}} = review(v2, ws, "rws-missing", "post")
    assert msg =~ "does not allow writes from a read seat"
  end
end
