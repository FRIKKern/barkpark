defmodule BarkparkWeb.MutateNestedValidationTest do
  @moduledoc """
  Gyldendal parity E1.11 (task-34ea5ee00dfb7a99) on the API door: a required
  rule on a subfield — inside a NAMED object type (E3.6) and inside an arrayOf
  composite row — refuses a create through `POST /v1/data/mutate` on an
  enforcing dataset, 422 `validation_failed`, with the finding under its
  TOP-LEVEL field and the subfield path in the message. The flat envelope
  keying (`details.<field> => [msg]`) is unchanged.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.Validation

  setup tags do
    dataset = "e111enf_#{System.unique_integer([:positive])}"
    token = "barkpark-dev-token-e111-#{System.unique_integer([:positive])}"

    Auth.create_token(
      token,
      "dev",
      dataset,
      ["read", "write", "admin"],
      Barkpark.TenancyFixtures.default_workspace_id!()
    )

    previous = Application.get_env(:barkpark, Validation, [])
    enforced = if tags[:mode] == :advisory, do: [], else: [dataset]
    Application.put_env(:barkpark, Validation, enforce_datasets: enforced)
    on_exit(fn -> Application.put_env(:barkpark, Validation, previous) end)

    # The unscoped mutate door reads the DEFAULT workspace; the named type and
    # the document type are applied there, on a dataset registered under it.
    ws = Barkpark.Tenancy.get_default_workspace()
    proj = Barkpark.Tenancy.get_default_project()
    {:ok, _} = Barkpark.Tenancy.create_dataset(proj, %{slug: dataset, name: dataset})
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "seo",
          "kind" => "object",
          "title" => "SEO",
          "fields" => [
            %{"name" => "title", "type" => "string", "validation" => %{"required" => true}},
            %{"name" => "description", "type" => "text"}
          ]
        },
        dataset,
        scope
      )

    type = "e111page_#{System.unique_integer([:positive])}"

    reference = fn name, required, level ->
      %{
        "name" => name,
        "type" => "reference",
        "validation" => %{"required" => required, "level" => level}
      }
    end

    contributors = %{
      "name" => "contributors",
      "type" => "arrayOf",
      "of" => [
        reference.("authorLink", true, Map.get(tags, :required_level, "error")),
        %{
          "name" => "note",
          "type" => "composite",
          "fields" => [%{"name" => "text", "type" => "string"}]
        },
        %{
          "name" => "profile",
          "type" => "composite",
          "fields" => [reference.("reviewer", true, "error")]
        }
      ]
    }

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Page",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            reference.("author", Map.get(tags, :require_author, false), "error"),
            %{"name" => "seo", "type" => "seo"},
            %{
              "name" => "banners",
              "type" => "arrayOf",
              "of" => %{
                "type" => "composite",
                "fields" => [
                  %{"name" => "title", "type" => "string", "validation" => %{"required" => true}}
                ]
              }
            },
            contributors,
            %{
              "name" => "sections",
              "type" => "arrayOf",
              "of" => %{"type" => "composite", "fields" => [contributors]}
            }
          ]
        },
        dataset,
        scope
      )

    %{token: token, dataset: dataset, type: type, scope: scope}
  end

  defp create(ctx, doc_id, content) do
    mutate(ctx, [
      %{
        "create" => %{
          "_id" => doc_id,
          "_type" => ctx.type,
          "title" => "Page",
          "content" => content
        }
      }
    ])
  end

  defp mutate(ctx, mutations) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> ctx.token)
    |> put_req_header("content-type", "application/json")
    |> BarkparkWeb.PublishReviewTestHelpers.reviewed_post(
      "/v1/data/mutate/#{ctx.dataset}",
      Jason.encode!(%{"mutations" => mutations})
    )
  end

  defp publish(ctx, doc_id) do
    mutate(ctx, [%{"publish" => %{"id" => doc_id, "type" => ctx.type}}])
  end

  defp assert_publish_refused(ctx, content, field, message) do
    doc_id = "invalid-draft"
    assert create(ctx, doc_id, content).status == 200

    assert %{
             "code" => "validation_failed",
             "details" => %{^field => [^message]}
           } = json_response(publish(ctx, doc_id), 422)["error"]

    assert {:error, :not_found} = Content.get_document(doc_id, ctx.type, ctx.dataset, ctx.scope)

    assert {:ok, draft} =
             Content.get_document("drafts." <> doc_id, ctx.type, ctx.dataset, ctx.scope)

    assert Map.take(draft.content, Map.keys(content)) == content
  end

  test "a required miss inside the named seo type and inside a banners row is refused 422, keyed by the top-level field with the path in the message",
       ctx do
    doc_id = "e111-nested-#{System.unique_integer([:positive])}"

    resp =
      create(ctx, doc_id, %{
        "seo" => %{"description" => "no title"},
        "banners" => [%{"title" => "ok"}, %{}]
      })

    assert resp.status == 422, "expected a refusal, got #{resp.status}: #{resp.resp_body}"
    body = json_response(resp, 422)
    assert body["error"]["code"] == "validation_failed"

    details = body["error"]["details"]
    assert details["seo"] == ["/seo/title: Required"]
    assert details["banners"] == ["/banners/1/title: Required"]
    assert Map.keys(details) |> Enum.sort() == ["banners", "seo"]

    refute match?(
             {:ok, _},
             Content.get_document(
               Barkpark.Content.DraftId.draft_id(doc_id),
               ctx.type,
               ctx.dataset
             )
           ),
           "the refused document must not exist"
  end

  test "content satisfying every nested rule lands 200", ctx do
    doc_id = "e111-good-#{System.unique_integer([:positive])}"

    resp =
      create(ctx, doc_id, %{
        "seo" => %{"title" => "T", "description" => "d"},
        "banners" => [%{"title" => "ok"}]
      })

    assert resp.status == 200, resp.resp_body
  end

  @tag :gh36292_regression
  @tag mode: :advisory, require_author: true
  test "publish refuses a blank top-level required reference on an advisory dataset", ctx do
    assert_publish_refused(ctx, %{"author" => %{}}, "author", "Required")

    Application.put_env(:barkpark, Validation, enforce_datasets: [ctx.dataset])

    assert json_response(create(ctx, "invalid-write", %{"author" => %{}}), 422)["error"][
             "details"
           ] ==
             %{"author" => ["Required"]}
  end

  @tag :gh36292_regression
  @tag mode: :advisory
  test "publish refuses a blank required reference in a mixed-list object on an advisory dataset",
       ctx do
    content = %{"contributors" => [%{"_type" => "profile", "_key" => "a", "reviewer" => %{}}]}
    assert_publish_refused(ctx, content, "contributors", "/contributors/0/reviewer: Required")
  end

  @tag :gh36292_regression
  @tag mode: :advisory
  test "publish refuses a blank required reference in a mixed list inside an object array", ctx do
    content = %{"sections" => [%{"contributors" => [%{"_type" => "authorLink", "_key" => "a"}]}]}
    assert_publish_refused(ctx, content, "sections", "/sections/0/contributors/0: Required")
  end

  @tag mode: :advisory, require_author: true
  test "publish accepts a filled required reference on an advisory dataset", ctx do
    author = %{"_ref" => "author-1", "_weak" => true}
    assert create(ctx, "filled-reference", %{"author" => author}).status == 200
    assert publish(ctx, "filled-reference").status == 200

    assert {:ok, doc} = Content.get_document("filled-reference", ctx.type, ctx.dataset, ctx.scope)
    assert doc.content["author"] == author
  end

  for mode <- [:advisory, :enforced] do
    @tag mode: mode
    test "publishing a stored mixed array with a blank required reference is refused in #{mode} mode",
         ctx do
      Application.put_env(:barkpark, Validation, enforce_datasets: [])
      doc_id = "mixed-required"
      rows = [%{"_type" => "note", "_key" => "a"}, %{"_type" => "authorLink", "_key" => "b"}]
      body = json_response(create(ctx, doc_id, %{"contributors" => rows}), 200)

      assert [%{"message" => message}] =
               Enum.filter(body["warnings"], &(&1["code"] == "schema_validation"))

      assert message =~ "/contributors/1: Required"

      if ctx.mode == :enforced,
        do: Application.put_env(:barkpark, Validation, enforce_datasets: [ctx.dataset])

      resp = mutate(ctx, [%{"publish" => %{"id" => doc_id, "type" => ctx.type}}])

      assert %{
               "code" => "validation_failed",
               "details" => %{"contributors" => ["/contributors/1: Required"]}
             } = json_response(resp, 422)["error"]

      assert {:error, :not_found} = Content.get_document(doc_id, ctx.type, ctx.dataset, ctx.scope)

      assert {:ok, draft} =
               Content.get_document("drafts." <> doc_id, ctx.type, ctx.dataset, ctx.scope)

      assert draft.content["contributors"] == rows
    end
  end

  for mode <- [:advisory, :enforced] do
    @tag mode: mode, required_level: "warning"
    test "a warning-level required reference member does not block publish in #{mode} mode",
         ctx do
      doc_id = "mixed-warning"
      rows = [%{"_type" => "note", "_key" => "a"}, %{"_type" => "authorLink", "_key" => "b"}]
      assert create(ctx, doc_id, %{"contributors" => rows}).status == 200
      assert publish(ctx, doc_id).status == 200
      assert {:ok, published} = Content.get_document(doc_id, ctx.type, ctx.dataset, ctx.scope)
      assert published.content["contributors"] == rows
    end
  end
end
