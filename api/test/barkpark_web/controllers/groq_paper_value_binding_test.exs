defmodule BarkparkWeb.GroqPaperValueBindingTest do
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures

  alias Barkpark.{Auth, Content, LabelFixtures, Repo, SharingFixtures}
  alias Barkpark.Content.Document
  alias Barkpark.PortableDoc.Render

  @dataset "production"
  @bound_text "12 weeks"
  @projection "{_id, body_html, blocks}"

  setup do
    workspace = create_workspace!("groq-value-binding")
    project = create_project!(workspace, "site")
    scope = [workspace_id: workspace.id, project_id: project.id]

    SharingFixtures.plant_shares!("#{workspace.slug}/#{project.slug}/#{@dataset}:docs:read")

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "paper", "title" => "Paper", "visibility" => "public", "fields" => []},
        @dataset,
        scope
      )

    {:ok, _} = put_target_schema(scope, false)

    {:ok, _} =
      Content.create_document(
        "binding_metric",
        %{
          "doc_id" => "binding-target",
          "title" => "Binding target",
          "delay" => @bound_text,
          "paper" => %{"_type" => "reference", "_ref" => "binding-paper"}
        },
        @dataset,
        scope
      )

    {:ok, _} = Content.publish_document("binding-target", "binding_metric", @dataset, scope)

    token = "groq-value-reader-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(token, "GROQ value reader", @dataset, ["read"], workspace.id)

    %{
      scope: scope,
      token: token,
      path: "/w/#{workspace.slug}/p/#{project.slug}/v1/data/groq/#{@dataset}"
    }
  end

  for {path, query} <- [
        {"fetch", ~s'*[_id == "binding-paper"][0]#{@projection}'},
        # The path filter lets the source slice papers in SQL using only system fields.
        {"slice", ~s'*[_type == "paper" && _id in path("*")][0...1][0]#{@projection}'},
        {"deref", ~s'*[_id == "binding-target"][0].paper->#{@projection}'}
      ],
      caller <- [:anonymous, :read_token] do
    describe "#{path} for #{caller}" do
      for text_key <- ["value", "text"] do
        @tag query: query, caller: caller, text_key: text_key
        test "returns the HTML and blocks for a public bound text leaf using #{text_key}", ctx do
          blocks = publish_paper!(ctx.scope, ctx.text_key)

          assert %{"_id" => "binding-paper", "body_html" => html, "blocks" => ^blocks} =
                   groq(ctx)

          assert html =~ ">#{@bound_text}</span>"
        end
      end

      @tag query: query, caller: caller
      test "hides the body when the binding's target field becomes private", ctx do
        publish_paper!(ctx.scope, "value")
        {:ok, _} = put_target_schema(ctx.scope, true)

        assert groq(ctx) == %{"_id" => "binding-paper", "body_html" => nil, "blocks" => nil}
      end
    end
  end

  defp put_target_schema(scope, private?) do
    Content.upsert_schema(
      %{
        "name" => "binding_metric",
        "title" => "Binding metric",
        "visibility" => "public",
        "fields" => [
          %{"name" => "delay", "type" => "string", "private" => private?},
          %{"name" => "paper", "type" => "reference", "refType" => "paper"}
        ]
      },
      @dataset,
      scope
    )
  end

  defp publish_paper!(scope, text_key) do
    blocks = [
      %{
        "id" => "delay-paragraph",
        "type" => "paragraph",
        "content" => [
          %{
            "type" => "valueref",
            "target" => "binding-target",
            "field" => "delay",
            "fallback" => @bound_text,
            "children" => [%{"type" => "text", text_key => @bound_text}]
          }
        ]
      }
    ]

    store_paper!(scope, text_key, blocks)
    blocks
  end

  defp store_paper!(scope, "value", blocks) do
    attrs =
      scope
      |> Map.new()
      |> Map.merge(%{
        slug: "binding-paper",
        title: "Binding paper",
        dataset: @dataset,
        blocks: blocks
      })
      |> LabelFixtures.paper_attrs()

    assert {:ok, %Document{status: "published", content: content}} = Content.upsert_paper(attrs)
    assert content["blocks"] == blocks
    assert content["body_html"] =~ ">#{@bound_text}</span>"
  end

  defp store_paper!(scope, "text", blocks) do
    # The paper writer normalizes legacy "text" leaves to "value" on save.
    Repo.insert!(%Document{
      type: "paper",
      doc_id: "binding-paper",
      dataset: @dataset,
      status: "published",
      rev: Content.Writer.generate_rev(),
      workspace_id: scope[:workspace_id],
      project_id: scope[:project_id],
      content: %{"blocks" => blocks, "body_html" => Render.render_blocks(blocks)}
    })
  end

  defp groq(ctx) do
    conn = scoped_conn()

    conn =
      if ctx.caller == :read_token,
        do: put_req_header(conn, "authorization", "Bearer " <> ctx.token),
        else: conn

    conn
    |> get(ctx.path, %{"query" => ctx.query})
    |> json_response(200)
    |> Map.fetch!("result")
  end
end
