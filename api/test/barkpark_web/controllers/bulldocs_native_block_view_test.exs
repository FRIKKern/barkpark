defmodule BarkparkWeb.BulldocsNativeBlockViewTest do
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, LabelFixtures, Repo, Tenancy}
  alias Barkpark.PortableDoc.{Projection, Render}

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

  # Whole-paper creation rejects a hollow body. Keep the normal projections
  # and current HTML stamp when seeding an existing canvas skeleton.
  defp hollow(ctx, blocks) do
    {:ok, paper} = create(ctx, [@heading, @image])
    project(paper, blocks, paper.title)
  end

  defp project(paper, blocks, title) do
    content =
      paper.content
      |> Map.put("blocks", blocks)
      |> Projection.project(blocks, %{style: :article, preview: %{doc_type: "paper"}})
      |> Map.put("body_html", Render.render_blocks(blocks, %{style: :article}))
      |> Map.put("body_html_sv", Render.body_html_render_version())

    paper |> Ecto.Changeset.change(content: content, title: title) |> Repo.update!()
  end

  test "a title-only read proves a heading rename and its next receipt", ctx do
    hollow(ctx, [@heading])
    {doc, view} = read(ctx)
    assert doc["blocks"] == [@heading]
    assert doc["body"]["blocks"] == [@heading]
    assert doc["body_html"] == doc["body"]["html"]
    assert doc["body_html"] =~ "Original"
    renamed = %{@heading | "text" => "Renamed"}
    receipt = batch(ctx, doc["rev"], view, replace(renamed)) |> json_response(200)
    {latest, proof} = read(ctx)
    assert latest["blocks"] == [renamed]
    assert receipt["rev"] == latest["rev"]
    assert receipt["bpmlView"] == proof
    refute proof == view
    assert batch(ctx, latest["rev"], view, replace(@heading)).status == 412
  end

  test "the native proof changes with the shown heading even at the same revision", ctx do
    paper = hollow(ctx, [@heading])
    {doc, view} = read(ctx)
    changed = %{@heading | "level" => 1}

    project(paper, [changed], paper.title)

    {latest, proof} = read(ctx)
    assert latest["rev"] == doc["rev"]
    assert latest["title"] == doc["title"]
    assert latest["blocks"] == [changed]
    refute proof == view
    assert batch(ctx, latest["rev"], view, replace(@heading)).status == 412
  end

  test "a title-only revision alone cannot replace or remove the heading", ctx do
    paper = hollow(ctx, [@heading])

    for op <- [replace(%{@heading | "text" => "Renamed"}), %{"op" => "remove-block", "id" => "h"}] do
      assert batch(ctx, paper.content["rev"], nil, op).status == 412
    end

    assert Content.get_paper(ctx.slug).content["blocks"] == [@heading]
  end

  test "empty blocks have a native proof but an unproved addition has no receipt proof", ctx do
    hollow(ctx, [])
    {doc, _view} = read(ctx)
    assert doc["blocks"] == []
    op = %{"op" => "append-block", "block" => @heading}
    assert %{"bpmlView" => nil} = batch(ctx, doc["rev"], nil, op) |> json_response(200)
    {latest, _proof} = read(ctx)
    assert latest["blocks"] == [@heading]
  end

  test "a scoped BPML pull proves the visible title-only source", ctx do
    paper = hollow(ctx, [@heading])
    path = "#{ctx.base}/papers/#{ctx.slug}/source?format=bpml"
    pull = get(ctx.conn_for.(), path)
    bpml = response(pull, 200)
    assert bpml =~ ~s(<h2 id="h">Original</h2>)
    assert get_resp_header(pull, "x-paper-rev") == [to_string(paper.content["rev"])]
    assert [view] = get_resp_header(pull, "x-bpml-view")
    assert view == Content.Papers.BpmlView.hash(bpml)
    op = replace(%{@heading | "text" => "Edited from BPML"})
    assert batch(ctx, paper.content["rev"], view, op).status == 200
  end

  defp visibility_schema(ctx, hide_title, hide_text) do
    text = %{"name" => "text", "type" => "string", "private" => hide_text}

    paper_schema(ctx, [
      %{"name" => "title", "type" => "string", "private" => hide_title},
      %{
        "name" => "blocks",
        "type" => "array",
        "of" => [%{"type" => "object", "fields" => [text]}]
      }
    ])
  end

  defp paper_schema(ctx, fields) do
    schema = %{
      "name" => "paper",
      "title" => "Papers",
      "visibility" => "public",
      "fields" => fields
    }

    {:ok, _} = Content.upsert_schema(schema, "production", ctx.scope)
  end

  test "a private column title affects neither the visible heading nor its proof", ctx do
    paper = hollow(ctx, [@heading])
    visibility_schema(ctx, true, false)
    path = "#{ctx.base}/papers/#{ctx.slug}/source?format=bpml"

    fingerprints =
      for private_title <- ["Private column A", "Private column B"] do
        paper |> Ecto.Changeset.change(title: private_title) |> Repo.update!()
        pull = get(ctx.conn_for.(), path)
        bpml = response(pull, 200)
        assert bpml =~ ~s(<h2 id="h">Original</h2>)
        refute bpml =~ private_title
        refute bpml =~ ~s( title=")
        assert [view] = get_resp_header(pull, "x-bpml-view")
        assert view == Content.Papers.BpmlView.hash(bpml)
        {doc, native_view} = read(ctx)
        assert doc["blocks"] == [@heading]
        refute Map.has_key?(doc, "title")
        {bpml, view, doc["rev"], native_view}
      end

    assert [first, second] = fingerprints
    assert first == second
  end

  test "BPML prints a saved title independent of the heading", ctx do
    attrs = %{slug: ctx.slug, blocks: [@heading, @image], title: "Public column"}
    {:ok, paper} = Content.upsert_paper(LabelFixtures.paper_attrs(attrs))
    project(paper, [@heading], paper.title)

    pull = get(ctx.conn_for.(), "#{ctx.base}/papers/#{ctx.slug}/source?format=bpml")
    bpml = response(pull, 200)
    assert bpml =~ ~s( title="Public column")
    assert bpml =~ ~s(<h2 id="h">Original</h2>)
  end

  test "BPML ignores a stale column when only the heading supplies a title", ctx do
    paper = hollow(ctx, [@heading])
    paper |> Ecto.Changeset.change(title: "Stale column") |> Repo.update!()

    pull = get(ctx.conn_for.(), "#{ctx.base}/papers/#{ctx.slug}/source?format=bpml")
    bpml = response(pull, 200)
    assert bpml =~ ~s( title="Original")
    refute bpml =~ "Stale column"
    assert get_resp_header(pull, "x-bpml-view") == [Content.Papers.BpmlView.hash(bpml)]
  end

  test "hidden heading equality with the column cannot change the native proof", ctx do
    paper = hollow(ctx, [@heading])
    refute paper.content["title"]
    visibility_schema(ctx, false, true)

    [first, second] =
      for text <- ["Alpha", "Beta"] do
        project(paper, [%{@heading | "text" => text}], "Alpha")
        {doc, proof} = read(ctx)
        assert doc["blocks"] == [Map.delete(@heading, "text")]
        {proof, Map.drop(doc, ["_updatedAt"])}
      end

    assert first == second
  end

  test "a proved read omits hidden heading copies even when BPML cannot print", ctx do
    paper = hollow(ctx, [@heading])
    assert paper.content["body"]["blocks"] == [@heading]
    assert paper.content["body"]["html"] =~ "Original"
    assert paper.content["body_html"] =~ "Original"
    visibility_schema(ctx, false, true)

    native = get(ctx.conn_for.(), ctx.path)
    assert [_] = get_resp_header(native, "x-bpml-view")
    assert json_response(native, 200)["result"]["title"] == ctx.slug

    source = "#{ctx.base}/papers/#{ctx.slug}/source"

    for response <- [
          native,
          get(ctx.conn_for.(), String.replace(ctx.path, "=blocks", "=true")),
          get(ctx.conn_for.(), source <> "?format=bpml"),
          get(ctx.conn_for.(), source <> "?format=json")
        ] do
      assert_absent(response, "Original")
    end
  end

  defp list_path(ctx), do: "#{ctx.base}/v1/data/query/production/paper?id_prefix=#{ctx.slug}"

  test "a heading title and proof use the visible prefix after binding redaction", ctx do
    paper = hollow(ctx, [@heading])
    paper_schema(ctx, [%{"name" => "description", "type" => "string", "private" => true}])

    [first, second] =
      for pinned <- ["Pinned Alpha", "Pinned Beta"] do
        attrs = %{"target" => ctx.slug, "field" => "description", "fallback" => pinned}
        mark = %{"type" => "valueref", "attrs" => attrs}

        nodes = [
          %{"type" => "text", "value" => "Public "},
          %{"type" => "text", "value" => pinned, "marks" => [mark]}
        ]

        heading = @heading |> Map.delete("text") |> Map.put("content", nodes)
        title = Content.Papers.BlockOps.heading_title([heading])
        assert title == "Public " <> pinned
        project(paper, [heading], title)
        {doc, proof} = read(ctx)
        assert get_in(doc, ["blocks", Access.at(0), "content", Access.at(1), "value"]) == ""
        assert doc["title"] == "Public"
        refute Jason.encode!(doc) =~ pinned
        source = get(ctx.conn_for.(), "#{ctx.base}/papers/#{ctx.slug}/source?format=bpml")
        assert_absent(source, pinned)

        {Map.delete(doc, "_updatedAt"), proof, source.resp_body,
         get_resp_header(source, "x-bpml-view")}
      end

    assert first == second
  end

  @private_tags %{"name" => "tags", "type" => "array", "private" => true}
  @private_tag %{
    "name" => "tags",
    "type" => "array",
    "of" => [
      %{
        "type" => "object",
        "fields" => [%{"name" => "tag", "type" => "string", "private" => true}]
      }
    ]
  }

  for {name, field} <- [{"tags", @private_tags}, {"tags[].tag", @private_tag}] do
    test "private #{name} cannot survive in the main tag or preview", ctx do
      paper = hollow(ctx, [@heading])
      tag = hd(paper.content["tags"])["tag"]
      assert paper.content["main_tag"] == tag
      assert tag in paper.content["preview"]["extensions"]["tags"]
      paper_schema(ctx, [unquote(Macro.escape(field))])
      share_docs()

      for conn <- [get(ctx.conn_for.(), ctx.path), get(scoped_conn(), ctx.path)] do
        doc = json_response(conn, 200)["result"]
        refute Map.has_key?(doc, "main_tag")
        refute get_in(doc, ["preview", "extensions", "tags"])
        assert_absent(conn, tag)
      end
    end
  end

  test "list projection cannot return a legacy body hidden by the blocks policy", ctx do
    paper = hollow(ctx, [@heading])
    paper |> Ecto.Changeset.change(content: Map.delete(paper.content, "blocks")) |> Repo.update!()
    visibility_schema(ctx, false, true)
    share_docs()
    conn = get(scoped_conn(), list_path(ctx) <> "&fields=blocks,body,body_html")
    assert [doc] = json_response(conn, 200)["result"]["documents"]
    assert doc["blocks"] == [Map.delete(@heading, "text")]
    assert doc["body"] == %{"blocks" => doc["blocks"]}
    refute Map.has_key?(doc, "body_html")
    assert_absent(conn, "Original")
  end

  test "hidden-only changes leave every reader response and verified receipt identical", ctx do
    paper = hollow(ctx, [@heading])

    paper_schema(ctx, [
      @private_tags,
      %{"name" => "title", "type" => "string", "private" => true}
    ])

    share_docs()

    # Each variant starts at the same identity, timestamps and revisions. Roll
    # back the real edit too, so both receipts refer to the same next revision.
    [first, second] =
      for title <- ["Private Alpha", "Private Beta"] do
        tags = LabelFixtures.with_registered_labels(%{}, "production", 3)["tags"]

        content =
          paper.content
          |> Map.put("tags", tags)
          |> Content.AuthoringWall.stamp_main_tag("paper")
          |> Projection.project([@heading], %{
            style: :article,
            preview: %{doc_type: "paper", title: title}
          })

        {:error, outputs} =
          Repo.transaction(fn ->
            import Ecto.Query

            {1, _} =
              Repo.update_all(from(d in Content.Document, where: d.id == ^paper.id),
                set: [title: title, content: content]
              )

            Repo.rollback(reader_outputs(ctx))
          end)

        outputs
      end

    assert first == second
  end

  defp reader_outputs(ctx) do
    source = "#{ctx.base}/papers/#{ctx.slug}/source"
    single = get(scoped_conn(), String.replace(ctx.path, "&bpmlView=blocks", ""))
    list = get(scoped_conn(), list_path(ctx))
    native = get(ctx.conn_for.(), ctx.path)
    json = get(ctx.conn_for.(), String.replace(ctx.path, "=blocks", "=true"))
    bpml = get(ctx.conn_for.(), source <> "?format=bpml")
    refused = get(ctx.conn_for.(), source <> "?format=json")
    assert json_response(refused, 422)["error"]["code"] == "semantic_empty"
    assert [doc] = json_response(list, 200)["result"]["documents"]
    assert doc == json_response(single, 200)["result"]
    assert doc == json_response(native, 200)["result"]
    assert doc == json_response(json, 200)["result"]
    assert [view] = get_resp_header(native, "x-bpml-view")
    assert [proof] = get_resp_header(bpml, "x-bpml-view")
    assert proof == Content.Papers.BpmlView.hash(response(bpml, 200))
    assert get_resp_header(json, "x-bpml-view") == [proof]
    receipt = batch(ctx, doc["rev"], view, replace(%{@heading | "text" => "Edited"}))
    assert %{"bpmlView" => next} = json_response(receipt, 200)
    assert is_binary(next)
    assert {_, ^next} = read(ctx)

    for {route, conn} <- [
          single: single,
          list: list,
          native: native,
          json: json,
          bpml: bpml,
          refused: refused,
          receipt: receipt
        ],
        into: %{} do
      # Only elapsed time varies independently of the reader's result.
      body =
        if route == :bpml,
          do: conn.resp_body,
          else: Map.delete(Jason.decode!(conn.resp_body), "ms")

      headers =
        Map.take(
          Map.new(conn.resp_headers),
          ~w(x-bpml-view x-paper-rev x-bpml-carried-count etag)
        )

      {route, {conn.status, body, headers}}
    end
  end

  test "a legacy body cannot bypass the promoted blocks policy", ctx do
    paper = hollow(ctx, [@heading])
    paper |> Ecto.Changeset.change(content: Map.delete(paper.content, "blocks")) |> Repo.update!()
    visibility_schema(ctx, false, true)
    {doc, _proof} = read(ctx)
    assert doc["blocks"] == [Map.delete(@heading, "text")]
    assert doc["title"] == ctx.slug
    refute Jason.encode!(doc) =~ "Original"
  end

  test "shared and partial reads cannot recover a hidden heading from projections", ctx do
    heading = Map.put(@heading, "role", "title")
    paper = hollow(ctx, [heading])
    assert paper.content["preview"]["title"] == "Original"
    visibility_schema(ctx, false, true)
    share_docs()

    for path <- [
          ctx.path,
          String.replace(ctx.path, "&bpmlView=blocks", ""),
          ctx.path <> "&fields=body,body_html,title,preview"
        ] do
      read = get(scoped_conn(), path)
      assert read.status == 200
      assert get_resp_header(read, "x-bpml-view") == []
      assert get_resp_header(read, "x-paper-rev") == []
      assert_absent(read, "Original")
    end
  end

  test "removing the last visible heading with a private title gives no new proof", ctx do
    hollow(ctx, [@heading])
    visibility_schema(ctx, true, false)
    {doc, view} = read(ctx)
    op = %{"op" => "remove-block", "id" => "h"}
    assert %{"bpmlView" => nil} = batch(ctx, doc["rev"], view, op) |> json_response(200)
    latest = get(ctx.conn_for.(), ctx.path)
    assert json_response(latest, 200)["result"]["blocks"] == []
    assert get_resp_header(latest, "x-bpml-view") == []
    assert get_resp_header(latest, "x-paper-rev") == []
  end

  test "a hidden column title and hidden heading text leave no proof", ctx do
    paper = hollow(ctx, [@heading])
    paper |> Ecto.Changeset.change(title: "Private column") |> Repo.update!()
    visibility_schema(ctx, true, true)
    pull = get(ctx.conn_for.(), "#{ctx.base}/papers/#{ctx.slug}/source?format=bpml")
    assert json_response(pull, 422)["error"]["code"] == "semantic_empty"

    for read <- [pull, get(ctx.conn_for.(), ctx.path)] do
      assert_absent(read, "Private column")
      assert_absent(read, "Original")
      assert get_resp_header(read, "x-paper-rev") == []
      assert get_resp_header(read, "x-bpml-view") == []
    end
  end

  defp assert_absent(response, text) do
    refute response.resp_body =~ text
    refute Enum.any?(response.resp_headers, fn {_, value} -> value =~ text end)
  end

  defp share_docs do
    ws = Tenancy.get_default_workspace()
    project = Tenancy.get_default_project()
    Barkpark.SharingFixtures.plant_shares!("#{ws.slug}/#{project.slug}/production:docs:read")
  end

  test "a hollow paper gives no proof to denied, anonymous, HEAD or partial reads", ctx do
    hollow(ctx, [@heading])
    denied = get(scoped_conn(), ctx.path)
    assert denied.status in [401, 403, 404]
    share_docs()
    shared = get(scoped_conn(), ctx.path)
    assert json_response(shared, 200)["result"]["blocks"] == [@heading]
    source = "#{ctx.base}/papers/#{ctx.slug}/source?format=bpml"

    for response <- [
          denied,
          shared,
          get(scoped_conn(), "/papers/#{ctx.slug}/source?format=bpml"),
          get(scoped_conn(), source),
          get(ctx.conn_for.(), source <> "&fields=title"),
          get(ctx.conn_for.(), "#{ctx.base}/papers/#{ctx.slug}/source?format=carried"),
          head(ctx.conn_for.(), source),
          head(ctx.conn_for.(), ctx.path),
          get(ctx.conn_for.(), ctx.path <> "&fields=title")
        ] do
      assert get_resp_header(response, "x-paper-rev") == []
      assert get_resp_header(response, "x-bpml-view") == []
    end
  end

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

    visibility_schema(ctx, false, true)
    {doc, proof} = read(ctx)
    refute hd(doc["blocks"])["text"]
    op = replace(%{@heading | "text" => "Changed"})

    assert json_response(batch(ctx, doc["rev"], proof, op), 422)["error"]["code"] ==
             "bpml_unshown"

    visibility_schema(ctx, false, false)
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
