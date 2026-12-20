defmodule BarkparkWeb.BulldocsLegacyPaperRefTest do
  @moduledoc """
  A `paper-links` ref stored as a bare slug string (a legacy shape the
  renderer still reads) has no BPML spelling. Every path that prints the
  Paper answers the printer's typed refusal, never a 500, and the write
  wall still refuses a stale or missing proof with 412.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, LabelFixtures, Tenancy}

  @heading %{"id" => "h", "type" => "heading", "level" => 2, "text" => "Original"}
  @links %{
    "id" => "links",
    "type" => "paper-links",
    "refs" => [%{"slug" => "day-one", "title" => "Day One"}, "legacy-ref"]
  }
  @blocks [@heading, @links]

  setup do
    ws = Tenancy.get_default_workspace()
    project = Tenancy.get_default_project()
    token = "legacy-ref-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(token, "editor", "production", ~w(admin), ws.id)
    slug = "legacy-ref-#{System.unique_integer([:positive])}"
    {:ok, _} = Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: slug, blocks: @blocks}))
    base = "/w/#{ws.slug}/p/#{project.slug}"

    conn = fn ->
      scoped_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("content-type", "application/json")
    end

    %{conn_for: conn, slug: slug, base: base}
  end

  defp stored(ctx), do: Content.get_paper(ctx.slug).content["blocks"]

  defp batch(ctx, rev, view, op) do
    post(ctx.conn_for.(), "/v1/plugins/bulldocs/papers/#{ctx.slug}/ops", %{
      "ifRev" => rev,
      "bpmlView" => view,
      "ops" => [op]
    })
  end

  defp edit, do: %{"op" => "replace-block", "id" => "h", "block" => %{@heading | "text" => "New"}}

  test "a format=bpml pull answers the typed refusal", ctx do
    pull = get(ctx.conn_for.(), "#{ctx.base}/papers/#{ctx.slug}/source?format=bpml")
    assert %{"code" => "bpml_unprintable", "hint" => hint} = json_response(pull, 422)["error"]
    assert hint =~ "format=json"
  end

  test "a BPML sync of that Paper refuses and writes nothing", ctx do
    paper = Content.get_paper(ctx.slug)
    bpml = ~s(<paper slug="#{ctx.slug}" title="#{paper.title}">\n  <h2 id="h">New</h2>\n</paper>)
    body = %{"bpml" => bpml, "baseRev" => to_string(paper.content["rev"])}
    sync = post(ctx.conn_for.(), "/v1/plugins/bulldocs/papers/#{ctx.slug}/sync", body)

    assert json_response(sync, 422)["error"]["code"] == "bpml_unprintable"
    assert stored(ctx) == @blocks
  end

  test "block ops keep the write wall: stale or missing proof is 412", ctx do
    path = "#{ctx.base}/v1/data/doc/production/paper/#{ctx.slug}"
    read = get(ctx.conn_for.(), path, %{"perspective" => "raw", "bpmlView" => "blocks"})
    rev = json_response(read, 200)["result"]["rev"]
    assert [proof] = get_resp_header(read, "x-bpml-view")
    stale = String.duplicate("0", 64)

    assert batch(ctx, rev, stale, edit()).status == 412
    assert batch(ctx, rev, nil, edit()).status == 412
    assert stored(ctx) == @blocks

    assert batch(ctx, rev, proof, edit()).status == 200
    assert [%{"text" => "New"}, @links] = stored(ctx)
  end
end
