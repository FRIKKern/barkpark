defmodule BarkparkWeb.BulldocsNativeBlockViewTest do
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, LabelFixtures, Tenancy}

  setup do
    ws = Tenancy.get_default_workspace()
    project = Tenancy.get_default_project()
    token = "native-block-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(token, "editor", "production", ~w(admin), ws.id)
    slug = "block-read-#{System.unique_integer([:positive])}"
    base = "/w/#{ws.slug}/p/#{project.slug}"
    path = "#{base}/v1/data/doc/production/paper/#{slug}?perspective=raw&bpmlView=blocks"
    conn = fn -> put_req_header(scoped_conn(), "authorization", "Bearer " <> token) end

    %{
      conn_for: conn,
      slug: slug,
      path: path,
      base: base,
      scope: [workspace_id: ws.id, project_id: project.id]
    }
  end

  defp create(ctx, blocks) do
    {:ok, _} = Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: ctx.slug, blocks: blocks}))
  end

  defp read(ctx) do
    read = get(ctx.conn_for.(), ctx.path)
    doc = json_response(read, 200)["result"]
    assert [view] = get_resp_header(read, "x-bpml-view")
    assert get_resp_header(read, "x-paper-rev") == [to_string(doc["rev"])]
    {doc, view}
  end

  defp batch(ctx, rev, view, op) do
    ctx.conn_for.()
    |> put_req_header("content-type", "application/json")
    |> post("/v1/plugins/bulldocs/papers/#{ctx.slug}/ops", %{
      "ifRev" => rev,
      "bpmlView" => view,
      "ops" => [op]
    })
  end

  defp replace(block), do: %{"op" => "replace-block", "id" => block["id"], "block" => block}

  @image %{
    "id" => "pic",
    "type" => "image",
    "src" => "https://example.com/x.png",
    "alt" => "An image"
  }
  @heading %{"id" => "h", "type" => "heading", "level" => 2, "text" => "Original"}

  test "opaque row edits image alt and src with the same read and chained receipt", ctx do
    create(ctx, [@heading, @image])
    source = get(ctx.conn_for.(), "#{ctx.base}/papers/#{ctx.slug}/source?format=bpml")
    assert json_response(source, 422)["error"]["code"] == "bpml_unprintable"
    {doc, view} = read(ctx)
    assert doc["blocks"] == [@heading, @image]
    first = %{@image | "alt" => "A described image"}
    assert batch(ctx, doc["rev"], nil, replace(first)).status == 412
    receipt = batch(ctx, doc["rev"], view, replace(first)) |> json_response(200)
    assert is_binary(receipt["bpmlView"])
    second = %{first | "src" => "https://example.com/y.png"}
    assert batch(ctx, receipt["rev"], view, replace(second)).status == 412
    saved = batch(ctx, receipt["rev"], receipt["bpmlView"], replace(second)) |> json_response(200)
    {latest, proof} = read(ctx)
    assert saved["bpmlView"] == proof and saved["rev"] == latest["rev"]
    assert latest["blocks"] == [@heading, second]
  end

  test "a native anchor requires its revision, document and block-only target", ctx do
    create(ctx, [@heading, @image])
    {doc, view} = read(ctx)
    blocks = [%{@heading | "text" => "Changed"}, @image]
    paper = Content.get_paper(ctx.slug)
    other = %{ctx | slug: ctx.slug <> "-other"}
    create(other, doc["blocks"])

    for {row, attrs} <- [
          {paper, %{}},
          {paper, %{"ifRev" => doc["rev"] + 1}},
          {paper, %{"ifRev" => doc["rev"], "description" => "Changed"}},
          {Content.get_paper(other.slug), %{"ifRev" => doc["rev"]}}
        ] do
      assert {:refused, %{code: "precondition_failed"}} =
               Content.Papers.BpmlView.check_target(row, blocks, view, attrs)
    end
  end

  test "a JSON read preserves the stored spelling of a heading level", ctx do
    heading = %{@heading | "level" => "2"}
    create(ctx, [heading, @image])
    {doc, view} = read(ctx)
    assert hd(doc["blocks"]) == heading
    changed = %{heading | "text" => "Revised"}
    assert batch(ctx, doc["rev"], view, replace(changed)).status == 200
    assert hd(Content.get_paper(ctx.slug).content["blocks"])["text"] == "Revised"
  end

  test "a native receipt survives a transition from printable text to an image", ctx do
    text = %{"id" => "p", "type" => "paragraph", "text" => "Paste a picture."}
    create(ctx, [text])
    {doc, view} = read(ctx)

    receipt =
      batch(ctx, doc["rev"], view, %{"op" => "append-block", "block" => @image})
      |> json_response(200)

    {latest, proof} = read(ctx)
    assert latest["blocks"] == [text, @image]
    assert receipt["bpmlView"] == proof
  end

  test "native proof cannot edit hidden fields or survive a change in visibility", ctx do
    create(ctx, [@heading, @image])

    visibility = fn private ->
      text = %{"name" => "text", "type" => "string", "private" => private}

      blocks = %{
        "name" => "blocks",
        "type" => "array",
        "of" => [%{"type" => "object", "fields" => [text]}]
      }

      schema = %{
        "name" => "paper",
        "title" => "Papers",
        "visibility" => "public",
        "fields" => [blocks]
      }

      {:ok, _} = Content.upsert_schema(schema, "production", ctx.scope)
    end

    visibility.(true)
    {doc, proof} = read(ctx)
    refute hd(doc["blocks"])["text"]
    op = replace(%{@heading | "text" => "Changed"})

    assert json_response(batch(ctx, doc["rev"], proof, op), 422)["error"]["code"] ==
             "bpml_unshown"

    visibility.(false)
    assert batch(ctx, doc["rev"], proof, op).status == 412
    assert hd(Content.get_paper(ctx.slug).content["blocks"]) == @heading
  end

  test "no native proof without an authorized complete GET", ctx do
    create(ctx, [@heading, @image])

    for response <- [
          head(ctx.conn_for.(), ctx.path),
          get(scoped_conn(), ctx.path),
          get(ctx.conn_for.(), ctx.path <> "&fields=title")
        ] do
      assert get_resp_header(response, "x-paper-rev") == []
      assert get_resp_header(response, "x-bpml-view") == []
    end
  end
end
