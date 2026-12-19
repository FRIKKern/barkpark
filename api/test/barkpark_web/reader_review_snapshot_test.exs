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

  defp new_comment(raw) do
    id = "rws-#{System.unique_integer([:positive])}"

    assert json_response(
             mutate(raw, [
               %{
                 "create" => %{
                   "_id" => id,
                   "_type" => @comment,
                   "message" => "hello",
                   "state" => "open"
                 }
               },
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
