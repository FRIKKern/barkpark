defmodule BarkparkWeb.SessionOpsDraftBaseTest do
  @moduledoc """
  Which row a session op builds on (`BlockOps.DraftBase`): the draft the op
  before it wrote, while the published session is the one that draft was made
  from. A changed published session is a 409 `conflict` and nothing is written.
  Added events and conversations are the exception: `SessionOpsLogMergeTest`.
  """
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Content, Repo}

  @token "barkpark-test-ingest-token"
  @path "/v1/plugins/bulldocs/sessions"

  defp send_json(path, body) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> @token)
    |> put_req_header("content-type", "application/json")
    |> post(path, Jason.encode!(body))
  end

  defp para(id),
    do: %{
      "id" => id,
      "type" => "paragraph",
      "content" => [%{"type" => "text", "value" => "Prose #{id}."}]
    }

  defp append(id), do: %{"op" => "append-block", "block" => para(id)}

  defp upsert!(slug, attrs) do
    body = Map.merge(%{"slug" => slug, "title" => "S", "status" => "open"}, attrs)
    assert @path |> send_json(body) |> json_response(200)
  end

  defp seed(attrs \\ %{}) do
    slug = "session-draft-base-#{System.unique_integer([:positive])}"
    upsert!(slug, Map.merge(%{"blocks" => [para("a")]}, attrs))
    slug
  end

  defp op(slug, op), do: send_json("#{@path}/#{slug}/ops", op)

  defp op!(slug, op) do
    receipt = slug |> op(op) |> json_response(200)
    assert receipt["ok"] == true
    receipt
  end

  defp row(id) do
    case Content.get_document(id, "session", "production") do
      {:ok, doc} -> doc
      {:error, :not_found} -> nil
    end
  end

  defp ids(id), do: Enum.map(row(id).content["blocks"], & &1["id"])

  # The refusal names the draft, and neither row has moved.
  defp assert_refused(slug, op) do
    draft_id = "drafts." <> slug
    before = {row(draft_id).rev, row(slug).rev}

    error = slug |> op(op) |> json_response(409) |> Map.fetch!("error")
    assert error["code"] == "conflict"
    assert error["draft_id"] == draft_id
    assert error["message"] =~ "nothing was written"

    assert {row(draft_id).rev, row(slug).rev} == before
  end

  test "three ops in a row build on each other and leave the published session alone" do
    slug = seed()
    published = row(slug)

    for id <- ~w(b c d), do: op!(slug, append(id))

    assert ids("drafts." <> slug) == ~w(a b c d)
    assert row(slug).rev == published.rev
    assert ids(slug) == ["a"]
  end

  test "an op can address a block the op before it added" do
    slug = seed()
    op!(slug, append("b"))
    changed = Map.put(para("b"), "content", [%{"type" => "text", "value" => "Changed."}])
    op!(slug, %{"op" => "replace-block", "id" => "b", "block" => changed})

    # The added block is there, and so is the change to it.
    assert ids("drafts." <> slug) == ~w(a b)
    [_, stored] = row("drafts." <> slug).content["blocks"]
    assert [%{"value" => "Changed."}] = stored["content"]
  end

  test "an op that writes a bound field does not count as a published change" do
    slug = seed(%{"machine" => "m0"})

    bound = %{"id" => "m", "type" => "field-string", "fieldName" => "machine", "value" => "m1"}
    op!(slug, %{"op" => "append-block", "block" => bound})
    # The field really moved on the draft, so its stamp differs from the published one.
    assert row("drafts." <> slug).content["machine"] == "m1"
    assert row(slug).content["machine"] == "m0"

    op!(slug, append("b"))
    assert ids("drafts." <> slug) == ~w(a m b)
  end

  test "a session with only a draft is a 404" do
    slug = seed()
    op!(slug, append("b"))
    slug |> row() |> Repo.delete!()

    assert (slug |> op(append("c")) |> json_response(404))["error"]["code"] == "not_found"
    assert ids("drafts." <> slug) == ~w(a b)
  end

  test "after the draft is published the next op starts from the published session" do
    slug = seed()
    op!(slug, append("b"))
    assert {:ok, _} = Content.publish_document(slug, "session", "production")
    assert row("drafts." <> slug) == nil
    assert ids(slug) == ~w(a b)

    op!(slug, append("c"))
    op!(slug, append("d"))
    assert ids("drafts." <> slug) == ~w(a b c d)
  end

  describe "the published session changed after the draft was made" do
    test "new blocks were upserted" do
      slug = seed()
      op!(slug, append("b"))
      upsert!(slug, %{"blocks" => [para("a"), para("x")]})

      assert_refused(slug, append("c"))
      assert ids("drafts." <> slug) == ~w(a b)
      assert ids(slug) == ~w(a x)
    end

    test "the same blocks were upserted again" do
      slug = seed()
      op!(slug, append("b"))
      upsert!(slug, %{"blocks" => [para("a")]})
      assert_refused(slug, append("c"))
    end

    test "only metadata was upserted" do
      slug = seed()
      op!(slug, append("b"))
      upsert!(slug, %{"status" => "closed"})
      assert_refused(slug, append("c"))
    end

    test "both ways on from the refusal work" do
      slug = seed()
      op!(slug, append("b"))
      upsert!(slug, %{"blocks" => [para("a"), para("x")]})
      assert_refused(slug, append("c"))

      # Name the draft: go on with it.
      op!("drafts." <> slug, append("c"))
      assert ids("drafts." <> slug) == ~w(a b c)

      # Discard it: start from the published session.
      assert {:ok, _} = Content.discard_draft(slug, "session", "production")
      op!(slug, append("d"))
      assert ids("drafts." <> slug) == ~w(a x d)
    end
  end
end
