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
  # @impacted-by lib/barkpark/content/slug_in_use.ex
  # @impacted-by lib/barkpark/content/envelope.ex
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

  defp schema!(dataset, extra \\ %{}, slug_attrs \\ %{}) do
    type = "sluguse_#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.upsert_schema(
        Map.merge(extra, %{
          "name" => type,
          "title" => "SlugUse",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            Map.merge(%{"name" => "slug", "type" => "slug"}, slug_attrs),
            %{
              "name" => "seo",
              "type" => "object",
              "fields" => [%{"name" => "slug", "type" => "slug"}]
            }
          ]
        }),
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

  # The publish verb on a stored draft, with its signed publish review.
  defp publish_verb(ctx, dataset, type, id),
    do: %{
      "publish" =>
        BarkparkWeb.PublishReviewTestHelpers.approve_token(ctx.token, dataset, id, type)
    }

  defp set_patch(type, id, set), do: %{"patch" => %{"id" => id, "type" => type, "set" => set}}

  defp caller_conn(%{token: nil, conn: conn}), do: conn
  defp caller_conn(ctx), do: put_req_header(ctx.conn, "authorization", "Bearer " <> ctx.token)

  defp mutate(ctx, dataset, mutations) do
    caller_conn(ctx)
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

  test "a title patch keeps a private slug out of warnings", ctx do
    type = "private_slug_#{ctx.n}"

    fields = [
      %{"name" => "title", "type" => "string"},
      %{"name" => "slug", "type" => "slug", "private" => true}
    ]

    {:ok, _} =
      Content.upsert_schema(%{"name" => type, "title" => "Post", "fields" => fields}, @ds)

    slug = "hidden-#{ctx.n}"
    id = "b-#{ctx.n}"
    ok!(ctx, @ds, [publish(type, "a-#{ctx.n}", %{"slug" => slug})])
    ok!(ctx, @ds, [publish(type, id, %{"slug" => slug})])

    writer = "writer-#{ctx.n}"
    ws = Barkpark.TenancyFixtures.default_workspace_id!()
    {:ok, _} = Auth.create_token(writer, "writer", @ds, ["read", "write"], ws)
    body = ok!(%{ctx | token: writer}, @ds, [set_patch(type, id, %{"title" => "Edited"})])
    assert [%{"document" => %{"title" => "Edited"} = doc}] = body["results"]
    refute Map.has_key?(doc, "slug")
    assert [%{"path" => "/slug", "params" => params}] = slug_findings(body)
    assert params == %{}
    refute Jason.encode!(body) =~ slug
  end

  describe "slug visibility across write responses" do
    # These API tokens have no user owner. Owner grants and nested fields are outside this matrix.
    @describetag :slug_contract
    @describetag timeout: 10_000
    @seed 20_261_220

    # Keep the smallest import failure independent of the generator and its seed.
    @tag role: :writer
    test "a rejected import hides an owner-only slug from a non-owner writer", ctx do
      ds = enforced_dataset!()
      type = schema!(ds, %{}, %{"visibility" => "owner_only"})
      content = %{"slug" => "taken-by-owner"}
      ok!(ctx, ds, [publish(type, "holder", content)])

      writer = %{ctx | token: caller_token(ctx, ds)}
      body = mutate(writer, ds, [publish(type, "target", content)]) |> json_response(422)

      refute Jason.encode!(body) =~ "taken-by-owner"
      assert_collision(body["error"]["findings"], "taken-by-owner", false)
    end

    # Each cell has its own sandbox and seed, independent of ExUnit's run order.
    cases =
      for role <- [:anon, :viewer, :writer, :admin],
          visibility <- ~w(public private owner_only),
          op <- [:create, :patch, :publish, :import],
          do: {role, visibility, op}

    assert length(cases) == 48
    IO.puts("Slug visibility matrix seed #{@seed} (#{length(cases)} cases)")

    for {role, visibility, op} <- cases do
      @tag role: role, visibility: visibility, op: op
      test "#{role} / #{visibility} / #{op} (seed #{@seed})", ctx do
        ds = if ctx.op == :import, do: enforced_dataset!(), else: @ds
        type = schema!(ds, %{"visibility" => "public"}, %{"visibility" => ctx.visibility})
        caller = %{ctx | token: caller_token(ctx, ds)}
        readable = ctx.role == :admin or ctx.visibility == "public"
        {slug, held, written} = collision(ctx)
        holder = "holder-#{ctx.n}"
        id = "target-#{ctx.n}"
        ok!(ctx, ds, [publish(type, holder, held)])

        # Check the read policy independently before comparing the whole write response.
        read =
          caller_conn(caller) |> get("/v1/data/doc/#{ds}/#{type}/#{holder}") |> json_response(200)

        if readable do
          assert read["result"]["slug"] == held["slug"]
        else
          refute Jason.encode!(read) =~ slug
        end

        mutation =
          case ctx.op do
            :create ->
              %{"create" => doc(type, id, written)}

            :import ->
              publish(type, id, written)

            :patch ->
              ok!(ctx, ds, [publish(type, id, written)])
              set_patch(type, id, %{"title" => "Edited"})

            :publish ->
              ok!(ctx, ds, [draft(type, id, written)])

              publish_attempt(caller, ds, type, id, readable, slug)
          end

        response = mutate(caller, ds, [mutation])
        body = Jason.decode!(response.resp_body)
        unless readable, do: refute(Jason.encode!(body) =~ slug)

        cond do
          ctx.role == :anon ->
            assert json_response(response, 401)["error"]["code"] == "unauthorized"

          ctx.role == :viewer ->
            assert json_response(response, 403)["error"]["code"] == "forbidden"

          ctx.op == :publish and not readable ->
            assert json_response(response, 428)["error"]["code"] == "publish_approval_required"

          ctx.op == :import ->
            assert %{"code" => "validation_failed", "findings" => findings} =
                     json_response(response, 422)["error"]

            assert_collision(findings, slug, readable)

          true ->
            assert [%{"document" => doc}] = json_response(response, 200)["results"]
            if readable, do: assert(doc["slug"] == written["slug"])
            assert_collision(slug_findings(body), slug, readable)
        end
      end
    end
  end

  defp publish_attempt(%{role: role} = caller, ds, type, id, true, _slug)
       when role in [:writer, :admin],
       do: publish_verb(caller, ds, type, id)

  defp publish_attempt(caller, ds, type, id, _readable, slug) do
    op = %{"id" => id, "type" => type}

    # A writer cannot approve a draft containing a field they cannot see.
    if caller.role == :writer do
      review = caller_conn(caller) |> post("/v1/data/publish-review/#{ds}", op)
      assert json_response(review, 403)["error"]["code"] == "forbidden"
      refute review.resp_body =~ slug
    end

    %{"publish" => op}
  end

  defp caller_token(%{role: :anon}, _), do: nil
  defp caller_token(%{role: :admin, token: token}, _), do: token

  defp caller_token(%{role: role, n: n}, ds) do
    raw = "#{role}-#{n}"
    perms = if role == :viewer, do: ~w(read), else: ~w(read write publish)
    ws = Barkpark.TenancyFixtures.default_workspace_id!()
    {:ok, _} = Auth.create_token(raw, to_string(role), ds, perms, ws)
    raw
  end

  defp collision(ctx) do
    seed = {@seed, :erlang.phash2({ctx.role, ctx.visibility, ctx.op}), 1}
    {n, _} = :rand.uniform_s(1_000_000, :rand.seed_s(:exsss, seed))
    slug = "collision-#{n}"
    plain = %{"slug" => slug}
    sanity = %{"slug" => %{"_type" => "slug", "current" => slug}}
    if rem(n, 2) == 0, do: {slug, plain, sanity}, else: {slug, sanity, plain}
  end

  defp assert_collision(findings, slug, readable) do
    assert [%{"code" => "slug_in_use", "path" => "/slug", "params" => params}] = findings
    assert params == if(readable, do: %{"slug" => slug}, else: %{})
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

    test "publishing a stored draft that holds a taken slug flags it and lands", ctx do
      type = schema!(@ds)
      ok!(ctx, @ds, [publish(type, "a-#{ctx.n}", %{"slug" => "held"})])
      ok!(ctx, @ds, [draft(type, "b-#{ctx.n}", %{"slug" => @sanity})])

      body = ok!(ctx, @ds, [publish_verb(ctx, @ds, type, "b-#{ctx.n}")])
      assert [%{"path" => "/slug"}] = slug_findings(body)
      assert {:ok, _} = Content.get_document("b-#{ctx.n}", type, @ds)
    end

    test "a slug of only whitespace is never in use", ctx do
      type = schema!(@ds)
      ok!(ctx, @ds, [publish(type, "a-#{ctx.n}", %{"slug" => "   "})])

      assert [] = slug_findings(ok!(ctx, @ds, [publish(type, "b-#{ctx.n}", %{"slug" => "   "})]))

      blank = %{"_type" => "slug", "current" => " \t "}
      assert [] = slug_findings(ok!(ctx, @ds, [publish(type, "c-#{ctx.n}", %{"slug" => blank})]))
    end

    test "the document's own versions and a free slug are not flagged", ctx do
      type = schema!(@ds)
      ok!(ctx, @ds, [publish(type, "a-#{ctx.n}", %{"slug" => "held"})])

      assert [] = slug_findings(ok!(ctx, @ds, [draft(type, "a-#{ctx.n}", %{"slug" => @sanity})]))
      assert [] = slug_findings(ok!(ctx, @ds, [publish(type, "a-#{ctx.n}", %{"slug" => "held"})]))
      assert [] = slug_findings(ok!(ctx, @ds, [publish(type, "b-#{ctx.n}", %{"slug" => "free"})]))
    end
  end

  defp enforced_dataset! do
    dataset = "sluguse_enf_#{System.unique_integer([:positive])}"
    previous = Application.get_env(:barkpark, Validation, [])
    Application.put_env(:barkpark, Validation, enforce_datasets: [dataset])
    on_exit(fn -> Application.put_env(:barkpark, Validation, previous) end)
    dataset
  end

  describe "a dataset that enforces its schema" do
    setup do
      %{dataset: enforced_dataset!()}
    end

    test "a private parent hides a nested slug in a published import refusal",
         %{dataset: ds} = ctx do
      type = "hidden_seo_#{ctx.n}"

      fields = [
        %{"name" => "title", "type" => "string"},
        %{
          "name" => "seo",
          "type" => "object",
          "private" => true,
          "fields" => [%{"name" => "slug", "type" => "slug"}]
        }
      ]

      {:ok, _} =
        Content.upsert_schema(%{"name" => type, "title" => "Post", "fields" => fields}, ds)

      id = "b-#{ctx.n}"
      slug = "hidden-#{ctx.n}"
      ok!(ctx, ds, [publish(type, "a-#{ctx.n}", %{"seo" => %{"slug" => slug}})])

      writer = "writer-#{ctx.n}"
      ws = Barkpark.TenancyFixtures.default_workspace_id!()
      {:ok, _} = Auth.create_token(writer, "writer", ds, ["read", "write", "publish"], ws)
      row = publish(type, id, %{"seo" => %{"slug" => %{"_type" => "slug", "current" => slug}}})
      resp = mutate(%{ctx | token: writer}, ds, [row])
      error = json_response(resp, 422)["error"]

      assert [%{"code" => "slug_in_use", "path" => "/seo/slug", "params" => params}] =
               error["findings"]

      assert params == %{}
      refute resp.resp_body =~ slug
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

    test "refuses publishing a stored draft that holds a taken slug", %{dataset: ds} = ctx do
      type = schema!(ds)
      ok!(ctx, ds, [publish(type, "a-#{ctx.n}", %{"slug" => "held"})])
      ok!(ctx, ds, [draft(type, "b-#{ctx.n}", %{"slug" => @sanity})])

      resp = mutate(ctx, ds, [publish_verb(ctx, ds, type, "b-#{ctx.n}")])
      assert resp.status == 422, resp.resp_body
      error = Jason.decode!(resp.resp_body)["error"]
      assert error["code"] == "validation_failed"
      assert Enum.any?(error["findings"] || [], &(&1["code"] == "slug_in_use"))

      assert {:error, :not_found} = Content.get_document("b-#{ctx.n}", type, ds)
      assert {:ok, _} = Content.get_document("drafts.b-#{ctx.n}", type, ds)
    end

    test "publishes a stored draft whose slug is free", %{dataset: ds} = ctx do
      type = schema!(ds)
      ok!(ctx, ds, [publish(type, "a-#{ctx.n}", %{"slug" => "held"})])
      ok!(ctx, ds, [draft(type, "b-#{ctx.n}", %{"slug" => "free"})])

      ok!(ctx, ds, [publish_verb(ctx, ds, type, "b-#{ctx.n}")])
      assert {:ok, _} = Content.get_document("b-#{ctx.n}", type, ds)
    end

    test "refuses a live-edit patch that sets a taken slug on the published row",
         %{dataset: ds} = ctx do
      type = schema!(ds, %{"live_edit" => true})
      ok!(ctx, ds, [publish(type, "a-#{ctx.n}", %{"slug" => "held"})])
      ok!(ctx, ds, [publish(type, "b-#{ctx.n}", %{"slug" => "mine"})])

      resp = mutate(ctx, ds, [set_patch(type, "b-#{ctx.n}", %{"slug" => @sanity})])
      assert resp.status == 422, resp.resp_body
      error = Jason.decode!(resp.resp_body)["error"]
      assert Enum.any?(error["findings"] || [], &(&1["code"] == "slug_in_use"))

      assert {:ok, %{content: %{"slug" => "mine"}}} =
               Content.get_document("b-#{ctx.n}", type, ds)

      assert {:error, :not_found} = Content.get_document("drafts.b-#{ctx.n}", type, ds)

      ok!(ctx, ds, [set_patch(type, "b-#{ctx.n}", %{"slug" => "free"})])
      assert {:ok, %{content: %{"slug" => "free"}}} = Content.get_document("b-#{ctx.n}", type, ds)
    end

    test "a slug of only whitespace never refuses", %{dataset: ds} = ctx do
      type = schema!(ds)
      ok!(ctx, ds, [publish(type, "a-#{ctx.n}", %{"slug" => " "})])

      ok!(ctx, ds, [
        publish(type, "b-#{ctx.n}", %{"slug" => %{"_type" => "slug", "current" => "  "}})
      ])
    end

    test "republishing a document with its own slug lands", %{dataset: ds} = ctx do
      type = schema!(ds)
      ok!(ctx, ds, [publish(type, "a-#{ctx.n}", %{"slug" => "held"})])
      assert [] = slug_findings(ok!(ctx, ds, [publish(type, "a-#{ctx.n}", %{"slug" => @sanity})]))
    end
  end

  describe "Content.SlugInUse" do
    alias Barkpark.Content.SlugInUse
    alias Barkpark.Repo

    test "a slug of only whitespace is blank in either shape and never asked" do
      assert SlugInUse.text("   ") == nil
      assert SlugInUse.text(%{"current" => " \n "}) == nil
      assert SlugInUse.text(" a ") == " a "
      refute SlugInUse.taken?("any", "slug", "   ", "x", @ds, [])

      fields = [%{"name" => "slug", "type" => "slug"}]
      assert SlugInUse.slugs(fields, %{"slug" => "  "}) == []
    end

    # Competing writes serialize on the slug, not the document: one
    # transaction-scoped advisory lock per slug field, held to commit.
    test "inside a transaction it holds one advisory lock per slug until commit" do
      type = schema!(@ds)
      {:ok, schema} = Content.get_schema(type, @ds)
      content = %{"slug" => "held", "seo" => %{"slug" => @sanity}}

      advisory = fn ->
        Repo.query!(
          "SELECT count(*) FROM pg_locks WHERE locktype = 'advisory' AND pid = pg_backend_pid()"
        ).rows
        |> hd()
        |> hd()
      end

      {:ok, {before, held}} =
        Repo.transaction(fn ->
          before = advisory.()
          [] = SlugInUse.findings(type, schema.fields, content, "doc-1", @ds, [])
          {before, advisory.()}
        end)

      assert held - before == 2
    end
  end
end
