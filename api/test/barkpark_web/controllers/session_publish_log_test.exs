defmodule BarkparkWeb.SessionPublishLogTest do
  @moduledoc """
  Publishing a session's draft combines both logs: the published session has the
  events and conversations of both rows, each once, beside the draft's blocks. A
  checkpoint's blocks and the draft's blocks cannot both be the session's text, so
  a publish may be refused there, and both are kept.

  Controls: a publish with nothing new on the published session, and a document of
  another type, whose draft is the new published content.
  """
  # @impacted-by lib/barkpark/content/lifecycle.ex
  # @impacted-by lib/barkpark/content/sessions.ex
  # @impacted-by lib/barkpark/content/papers/block_ops.ex
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Auth, Content, TenancyFixtures}

  @ingest_token "barkpark-test-ingest-token"
  @dataset "production"
  @path "/v1/plugins/bulldocs/sessions"

  setup do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    admin = "session-publish-log-admin-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(admin, "w", @dataset, ~w(read write publish admin), ws.id)
    {:ok, admin: admin, scope: [workspace_id: ws.id, project_id: project.id]}
  end

  defp send_json(token, path, body) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("content-type", "application/json")
    |> post(path, Jason.encode!(body))
  end

  defp ingest!(path, body), do: @ingest_token |> send_json(path, body) |> json_response(200)

  defp para(id),
    do: %{
      "id" => id,
      "type" => "paragraph",
      "content" => [%{"type" => "text", "value" => "Prose #{id}."}]
    }

  defp checkpoint!(slug, block_id) do
    ingest!(@path, %{
      "slug" => slug,
      "title" => "S",
      "status" => "open",
      "blocks" => [para(block_id)]
    })
  end

  defp log!(slug, note),
    do: ingest!("#{@path}/#{slug}/events", %{"kind" => "note", "note" => note})

  defp touch!(slug, id), do: ingest!("#{@path}/#{slug}/conversations", %{"conversation" => id})

  # A published session with one block, one event and one conversation, and a
  # draft made from it by an op that appends the block "b".
  defp seed do
    slug = "session-publish-log-#{System.unique_integer([:positive])}"
    checkpoint!(slug, "a")
    log!(slug, "before")
    touch!(slug, "conv-before")
    ingest!("#{@path}/#{slug}/ops", %{"op" => "append-block", "block" => para("b")})
    assert ids(row("drafts." <> slug)) == ~w(a b)
    slug
  end

  # What `bp doc publish` sends: ask for the review, then confirm it. A refusal at
  # either step is the answer.
  defp publish(slug, admin) do
    op = %{"id" => slug, "type" => "session"}
    review = send_json(admin, "/v1/data/publish-review/#{@dataset}", op)

    if review.status == 200 do
      approval = %{"confirm" => true, "review" => json_response(review, 200)["review"]}
      op = Map.put(op, "publishApproval", approval)
      send_json(admin, "/v1/data/mutate/#{@dataset}", %{"mutations" => [%{"publish" => op}]})
    else
      review
    end
  end

  defp publish!(:reviewed, slug, ctx) do
    resp = publish(slug, ctx.admin)
    assert resp.status == 200, resp.resp_body
  end

  # The server's own call, which asks for no review.
  defp publish!(:server, slug, ctx),
    do: assert({:ok, _} = Content.publish_document(slug, "session", @dataset, ctx.scope))

  defp row(id) do
    case Content.get_document(id, "session", @dataset) do
      {:ok, doc} -> doc
      {:error, :not_found} -> nil
    end
  end

  defp ids(nil), do: []
  defp ids(doc), do: Enum.map(doc.content["blocks"], & &1["id"])
  defp notes(doc), do: Enum.map(doc.content["events"], & &1["note"])

  for door <- [:reviewed, :server] do
    @tag door: door
    test "the published session has the events and conversations of both (#{door})", ctx do
      slug = seed()
      log!(slug, "after")
      touch!(slug, "conv-after")
      touch!(slug, "conv-before")
      logged = row(slug)
      assert notes(logged) == ~w(before after)

      publish!(ctx.door, slug, ctx)

      # The draft was published, and the log is the one read above.
      published = row(slug)
      assert ids(published) == ~w(a b)
      refute row("drafts." <> slug)

      assert published.content["events"] == logged.content["events"]
      assert published.content["conversations"] == logged.content["conversations"]
    end
  end

  test "a checkpoint and a draft", ctx do
    slug = seed()
    checkpoint!(slug, "checkpoint")
    log!(slug, "after")

    resp = publish(slug, ctx.admin)
    assert resp.status in [200, 409], resp.resp_body

    published = row(slug)
    assert "checkpoint" in ids(published)
    assert notes(published) == ~w(before after)
    assert "b" in (ids(published) ++ ids(row("drafts." <> slug)))
  end

  # Control: both rows have the same log.
  test "a publish with nothing new on the published session stores the draft", ctx do
    slug = seed()
    draft = row("drafts." <> slug)

    publish!(:reviewed, slug, ctx)

    kept = ~w(blocks events conversations status rev title)
    published = row(slug)
    assert Map.take(published.content, kept) == Map.take(draft.content, kept)
    assert ids(published) == ~w(a b)
    assert notes(published) == ~w(before)
    refute row("drafts." <> slug)
  end

  # Control: the field has the same name on purpose; only a session's `events` is
  # a log the server keeps.
  test "a document of another type publishes its draft whole", %{scope: scope} do
    n = System.unique_integer([:positive])
    {type, id} = {"publish_log_page_#{n}", "page-#{n}"}

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Page",
          "visibility" => "public",
          "fields" => [%{"name" => "body", "title" => "Body", "type" => "text"}]
        },
        @dataset,
        scope
      )

    content = %{"body" => "one", "events" => [%{"note" => "before"}]}
    attrs = %{"doc_id" => id, "title" => "Page", "content" => content}
    {:ok, _} = Content.create_document(type, attrs, @dataset, scope)
    {:ok, _} = Content.publish_document(id, type, @dataset, scope)

    edited = %{
      "doc_id" => "drafts." <> id,
      "title" => "Page",
      "content" => %{content | "body" => "two"}
    }

    {:ok, _} = Content.upsert_document(type, edited, @dataset, scope)

    assert {:ok, again} = Content.publish_document(id, type, @dataset, scope)
    assert again.content["body"] == "two"
    assert again.content["events"] == [%{"note" => "before"}]
  end
end
