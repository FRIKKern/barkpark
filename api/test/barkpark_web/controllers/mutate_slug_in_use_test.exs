defmodule BarkparkWeb.MutateSlugInUseTest do
  @moduledoc """
  #23893 — a slug another document of the type already holds, written
  through `POST /v1/data/mutate` (the API, and `bp import`, which sends its
  rows there as `createOrReplace`, with `publish: true` for a published row).

  The writer asks `Content.SlugInUse` in both stored shapes, the plain
  string and Sanity's `{_type: "slug", current}`, so a duplicate is found
  whichever shape either document stored it in:

    * a write that lands on the published row is an error: flagged with a
      `schema_validation` advisory on a default dataset, refused 422
      `validation_failed` on a dataset that enforces its schema;
    * a draft is only ever flagged, as Sanity lets a draft hold a taken
      slug and blocks its Publish.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.Validation

  @ds "production"

  setup do
    token = "barkpark-dev-token-sluguse-#{System.unique_integer([:positive])}"

    Auth.create_token(
      token,
      "dev",
      "slug-in-use",
      ["read", "write", "admin"],
      Barkpark.TenancyFixtures.default_workspace_id!()
    )

    %{token: token, n: System.unique_integer([:positive])}
  end

  defp schema!(dataset) do
    type = "sluguse_#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "SlugUse",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "slug", "type" => "slug"},
            %{
              "name" => "seo",
              "type" => "object",
              "fields" => [%{"name" => "slug", "type" => "slug"}]
            }
          ]
        },
        dataset
      )

    type
  end

  defp doc(type, id, content),
    do: Map.merge(%{"_type" => type, "_id" => id, "title" => "T"}, content)

  # As `bp import` sends a published row.
  defp publish(type, id, content),
    do: %{"createOrReplace" => doc(type, id, content), "publish" => true}

  # As `bp import` sends a draft row, and as an API client writes one.
  defp draft(type, id, content), do: %{"createOrReplace" => doc(type, id, content)}

  defp mutate(ctx, dataset, mutations) do
    ctx.conn
    |> put_req_header("authorization", "Bearer " <> ctx.token)
    |> put_req_header("content-type", "application/json")
    |> post("/v1/data/mutate/#{dataset}", Jason.encode!(%{"mutations" => mutations}))
  end

  defp ok!(ctx, dataset, mutations) do
    resp = mutate(ctx, dataset, mutations)
    assert resp.status == 200, resp.resp_body
    Jason.decode!(resp.resp_body)
  end

  defp slug_findings(body) do
    for w <- body["warnings"] || [],
        f <- w["findings"] || [],
        f["code"] == "slug_in_use",
        do: f
  end

  @sanity %{"_type" => "slug", "current" => "held"}

  # {held by the first document, written by the second}: each shape against each.
  @shapes [
    {"plain held, Sanity shape written", "held", @sanity},
    {"Sanity shape held, plain written", @sanity, "held"}
  ]

  describe "a default dataset flags it" do
    for {name, held, written} <- @shapes do
      @held held
      @written written

      test "a published import row: #{name}", ctx do
        type = schema!(@ds)
        ok!(ctx, @ds, [publish(type, "a-#{ctx.n}", %{"slug" => @held})])

        body = ok!(ctx, @ds, [publish(type, "b-#{ctx.n}", %{"slug" => @written})])
        assert [%{"path" => "/slug", "params" => %{"slug" => "held"}}] = slug_findings(body)
        assert {:ok, _} = Content.get_document("b-#{ctx.n}", type, @ds)
      end

      test "an API draft write: #{name}", ctx do
        type = schema!(@ds)
        ok!(ctx, @ds, [draft(type, "a-#{ctx.n}", %{"slug" => @held})])

        body = ok!(ctx, @ds, [draft(type, "b-#{ctx.n}", %{"slug" => @written})])
        assert [%{"path" => "/slug"}] = slug_findings(body)
      end
    end

    test "a slug inside an object is asked at its path", ctx do
      type = schema!(@ds)
      ok!(ctx, @ds, [publish(type, "a-#{ctx.n}", %{"seo" => %{"slug" => @sanity}})])

      body = ok!(ctx, @ds, [publish(type, "b-#{ctx.n}", %{"seo" => %{"slug" => "held"}})])
      assert [%{"path" => "/seo/slug"}] = slug_findings(body)
    end

    test "the document's own versions and a free slug are not flagged", ctx do
      type = schema!(@ds)
      ok!(ctx, @ds, [publish(type, "a-#{ctx.n}", %{"slug" => "held"})])

      assert [] = slug_findings(ok!(ctx, @ds, [draft(type, "a-#{ctx.n}", %{"slug" => @sanity})]))
      assert [] = slug_findings(ok!(ctx, @ds, [publish(type, "a-#{ctx.n}", %{"slug" => "held"})]))
      assert [] = slug_findings(ok!(ctx, @ds, [publish(type, "b-#{ctx.n}", %{"slug" => "free"})]))
    end
  end

  describe "a dataset that enforces its schema" do
    setup do
      dataset = "sluguse_enf_#{System.unique_integer([:positive])}"
      previous = Application.get_env(:barkpark, Validation, [])
      Application.put_env(:barkpark, Validation, enforce_datasets: [dataset])
      on_exit(fn -> Application.put_env(:barkpark, Validation, previous) end)
      %{dataset: dataset}
    end

    for {name, held, written} <- @shapes do
      @held held
      @written written

      test "refuses a published import row: #{name}", %{dataset: ds} = ctx do
        type = schema!(ds)
        ok!(ctx, ds, [publish(type, "a-#{ctx.n}", %{"slug" => @held})])

        resp = mutate(ctx, ds, [publish(type, "b-#{ctx.n}", %{"slug" => @written})])
        assert resp.status == 422, resp.resp_body
        error = Jason.decode!(resp.resp_body)["error"]
        assert error["code"] == "validation_failed"
        assert Enum.any?(error["findings"] || [], &(&1["code"] == "slug_in_use"))

        assert {:error, :not_found} = Content.get_document("b-#{ctx.n}", type, ds)
        assert {:error, :not_found} = Content.get_document("drafts.b-#{ctx.n}", type, ds)
      end
    end

    test "refuses the second of two rows in one import batch", %{dataset: ds} = ctx do
      type = schema!(ds)

      resp =
        mutate(ctx, ds, [
          publish(type, "a-#{ctx.n}", %{"slug" => "held"}),
          publish(type, "b-#{ctx.n}", %{"slug" => @sanity})
        ])

      assert resp.status == 422, resp.resp_body
      assert {:error, :not_found} = Content.get_document("b-#{ctx.n}", type, ds)
    end

    test "only flags a draft, so it still lands", %{dataset: ds} = ctx do
      type = schema!(ds)
      ok!(ctx, ds, [publish(type, "a-#{ctx.n}", %{"slug" => "held"})])

      body = ok!(ctx, ds, [draft(type, "b-#{ctx.n}", %{"slug" => @sanity})])
      assert [%{"path" => "/slug"}] = slug_findings(body)
      assert {:ok, _} = Content.get_document("drafts.b-#{ctx.n}", type, ds)
    end

    test "republishing a document with its own slug lands", %{dataset: ds} = ctx do
      type = schema!(ds)
      ok!(ctx, ds, [publish(type, "a-#{ctx.n}", %{"slug" => "held"})])
      assert [] = slug_findings(ok!(ctx, ds, [publish(type, "a-#{ctx.n}", %{"slug" => @sanity})]))
    end
  end
end
