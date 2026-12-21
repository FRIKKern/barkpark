defmodule BarkparkWeb.MutateUnpublishKeepsDraftTest do
  # Unpublish keeps an existing draft (orchestrator ruling on
  # task-02e8a5799d4f35e8: draft wins, as in Sanity). It used to overwrite
  # `drafts.<id>` with the published content, so unpublishing a document with
  # unpublished draft edits silently destroyed them.
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Auth, Content, Repo, TenancyFixtures}
  alias Barkpark.Audit.Event

  import Ecto.Query

  @dataset "test"
  @token "unpublish-keeps-draft-token"

  setup do
    {ws, proj} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: proj.id]
    Auth.create_token(@token, "w", @dataset, ~w(read write publish), ws.id)

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "post",
          "title" => "Post",
          "visibility" => "public",
          "fields" => [
            %{"name" => "body", "title" => "Body", "type" => "text"},
            %{
              "name" => "related",
              "title" => "Related",
              "type" => "reference",
              "refType" => "post"
            }
          ]
        },
        @dataset,
        scope
      )

    {:ok, scope: scope, prefix: "/w/#{ws.slug}/p/#{proj.slug}"}
  end

  defp draft!(scope, content) do
    id = "unpub-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.create_document(
        "post",
        %{"doc_id" => id, "title" => "Published title", "content" => content},
        @dataset,
        scope
      )

    id
  end

  defp published!(scope, content) do
    id = draft!(scope, content)
    {:ok, _} = Content.publish_document(id, "post", @dataset, scope)
    id
  end

  defp op(verb, id, opts \\ %{}), do: %{verb => Map.merge(%{"id" => id, "type" => "post"}, opts)}

  defp unpublish(id), do: mutate([op("unpublish", id)])

  defp mutate(mutations, prefix \\ "/v1") do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{@token}")
    |> put_req_header("content-type", "application/json")
    |> post(
      "#{prefix}/data/mutate/#{@dataset}",
      Jason.encode!(%{"mutations" => mutations})
    )
  end

  defp conflict(response),
    do: response |> json_response(409) |> Map.fetch!("error") |> Map.delete("request_id")

  test "an existing draft keeps its edits and only the published row goes", %{scope: scope} do
    id = published!(scope, %{"body" => "published body"})

    {:ok, draft} =
      Content.upsert_document(
        "post",
        %{
          "doc_id" => "drafts." <> id,
          "title" => "Draft title",
          "content" => %{"body" => "unpublished edit"}
        },
        @dataset,
        scope
      )

    resp = unpublish(id)
    assert resp.status == 200, resp.resp_body

    assert {:error, :not_found} = Content.get_document(id, "post", @dataset, scope)
    {:ok, kept} = Content.get_document("drafts." <> id, "post", @dataset, scope)
    assert kept.content["body"] == "unpublished edit"
    assert kept.title == "Draft title"
    assert kept.rev == draft.rev

    [result] = Jason.decode!(resp.resp_body)["results"]
    assert result["id"] == "drafts." <> id
    assert result["operation"] == "unpublish"
  end

  test "with no draft, unpublish creates one from the published content", %{scope: scope} do
    id = published!(scope, %{"body" => "published body"})
    assert {:error, :not_found} = Content.get_document("drafts." <> id, "post", @dataset, scope)

    resp = unpublish(id)
    assert resp.status == 200, resp.resp_body

    assert {:error, :not_found} = Content.get_document(id, "post", @dataset, scope)
    {:ok, draft} = Content.get_document("drafts." <> id, "post", @dataset, scope)
    assert draft.content["body"] == "published body"
    assert draft.title == "Published title"
  end

  test "a published strong reference gives delete and unpublish the same conflict", %{
    scope: scope
  } do
    id = published!(scope, %{})
    referrer = published!(scope, %{"related" => %{"_ref" => id}})

    error = conflict(mutate([op("delete", id)]))

    assert %{
             "code" => "document_referenced",
             "details" => %{"id" => ^id, "referrers" => [%{"id" => ^referrer, "type" => "post"}]}
           } = error

    assert conflict(unpublish(id)) == error

    assert {:error, {:document_referenced, ^id, [%{id: ^referrer, type: "post"}]}} =
             Content.unpublish_document(id, "post", @dataset, scope)

    assert {:ok, _} = Content.get_document(id, "post", @dataset, scope)
    assert {:error, :not_found} = Content.get_document("drafts." <> id, "post", @dataset, scope)
  end

  test "an external published referrer blocks the whole unpublish batch just like delete", %{
    scope: scope
  } do
    id = published!(scope, %{})
    leaf = published!(scope, %{})
    published!(scope, %{"related" => id})

    error = conflict(mutate([op("delete", leaf), op("delete", id)]))
    assert error["code"] == "document_referenced"
    assert conflict(mutate([op("unpublish", leaf), op("unpublish", id)])) == error

    assert {:ok, _} = Content.get_document(id, "post", @dataset, scope)
    assert {:ok, _} = Content.get_document(leaf, "post", @dataset, scope)
    assert {:error, :not_found} = Content.get_document("drafts." <> leaf, "post", @dataset, scope)
  end

  test "a strong reference from a draft also blocks delete and unpublish", %{scope: scope} do
    id = published!(scope, %{})
    referrer = "drafts." <> draft!(scope, %{"related" => %{"_ref" => id}})

    error = conflict(mutate([op("delete", id)]))
    assert error["details"]["referrers"] == [%{"id" => referrer, "type" => "post"}]
    assert conflict(unpublish(id)) == error
  end

  test "a weak reference in a published document allows unpublish", %{scope: scope} do
    id = published!(scope, %{})
    published!(scope, %{"related" => %{"_ref" => id, "_weak" => true}})

    assert %{"results" => [%{"operation" => "unpublish"}]} = json_response(unpublish(id), 200)
    assert {:error, :not_found} = Content.get_document(id, "post", @dataset, scope)
  end

  test "force overrides a strong reference in a batch and records the override", %{scope: scope} do
    id = published!(scope, %{})
    leaf = published!(scope, %{})
    referrer = published!(scope, %{"related" => %{"_ref" => id}})

    assert %{"results" => [_, _]} =
             [op("unpublish", leaf), op("unpublish", id, %{"force" => true})]
             |> mutate()
             |> json_response(200)

    assert {:error, :not_found} = Content.get_document(id, "post", @dataset, scope)
    assert {:ok, _} = Content.get_document("drafts." <> id, "post", @dataset, scope)

    event =
      Repo.one!(
        from(e in Event, where: e.action == "document.unpublish_forced" and e.subject == ^id)
      )

    assert event.metadata["referrers"] == ["post:#{referrer}"]
  end

  test "a referrer and its target can be unpublished in one batch, with the target first", %{
    scope: scope
  } do
    id = published!(scope, %{})
    referrer = published!(scope, %{"related" => %{"_ref" => id}})

    assert %{"results" => [_, _]} =
             [op("unpublish", id), op("unpublish", referrer)] |> mutate() |> json_response(200)

    for doc_id <- [id, referrer] do
      assert {:error, :not_found} = Content.get_document(doc_id, "post", @dataset, scope)
      assert {:ok, _} = Content.get_document("drafts." <> doc_id, "post", @dataset, scope)
    end
  end

  test "dated mutate still honors force when delete keeps the draft twin", %{
    scope: scope,
    prefix: prefix
  } do
    id = published!(scope, %{})
    published!(scope, %{"related" => %{"_ref" => id}})

    {:ok, draft} =
      Content.upsert_document(
        "post",
        %{"doc_id" => "drafts." <> id, "title" => "Edit"},
        @dataset,
        scope
      )

    dated = prefix <> "/v2025-02-19"
    assert mutate([op("delete", id)], dated).status == 409
    assert mutate([op("delete", id, %{"force" => true})], dated).status == 200

    assert {:error, :not_found} = Content.get_document(id, "post", @dataset, scope)
    assert {:ok, kept} = Content.get_document(draft.doc_id, "post", @dataset, scope)
    assert kept.rev == draft.rev
  end
end
