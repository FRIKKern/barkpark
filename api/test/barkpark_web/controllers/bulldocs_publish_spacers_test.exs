defmodule BarkparkWeb.BulldocsPublishSpacersTest do
  @moduledoc """
  #36585 over the wire: the Bulldocs publish doors store no empty top-level
  paragraph.

    * `POST /v1/plugins/bulldocs/papers` with `blocks` and with `bpml`;
    * `POST /v1/plugins/bulldocs/papers/:slug/sync` (the BPML working-copy
      push): a `<p></p>` the push adds is not stored, and one the stored Paper
      already holds is left alone (a push never rewrites what it did not
      touch; repairing old Papers is an owner-run step);
    * the Markdown import (`FromMarkdown`) never makes one at all.
  """
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Content, LabelFixtures, Repo}
  alias Barkpark.PortableDoc.FromMarkdown

  @token "barkpark-test-ingest-token"
  @ingest_path "/v1/plugins/bulldocs/papers"

  defp t(v), do: %{"type" => "text", "value" => v}
  defp para(id, text), do: %{"id" => id, "type" => "paragraph", "content" => [t(text)]}
  defp empty(id), do: %{"id" => id, "type" => "paragraph", "content" => []}
  defp ids(blocks), do: Enum.map(blocks, & &1["id"])
  defp stored_ids(slug), do: ids(Content.get_paper(slug).content["blocks"])

  defp empty_paragraphs(slug),
    do: Enum.filter(Content.get_paper(slug).content["blocks"], &empty?/1)

  defp empty?(b), do: b["type"] == "paragraph" and b["content"] in [nil, []]

  defp authed(conn) do
    conn
    |> put_req_header("authorization", "Bearer #{@token}")
    |> put_req_header("content-type", "application/json")
  end

  defp pull!(slug) do
    conn = get(build_conn(), "/papers/#{slug}/source", %{"format" => "bpml"})
    [rev] = get_resp_header(conn, "x-paper-rev")
    {response(conn, 200), rev}
  end

  defp bpml_doc(slug) do
    """
    <paper slug="#{slug}" title="Spacers">
      <h1>Spacers</h1>
      <p></p>
      <p id="p1">First paragraph.</p>
      <p></p>
      <p id="p2">Second paragraph.</p>
      <p></p>
    </paper>
    """
  end

  setup do
    LabelFixtures.register_tags!("production")
    :ok
  end

  test "a blocks publish stores no empty top-level paragraph", %{conn: conn} do
    slug = "spacers-blocks-#{System.unique_integer([:positive])}"

    blocks = [
      empty("lead"),
      %{"id" => "h", "type" => "heading", "level" => 1, "text" => "Spacers"},
      para("a", "First paragraph."),
      empty("mid"),
      para("b", "Second paragraph."),
      empty("tail")
    ]

    body = LabelFixtures.paper_attrs(%{"slug" => slug, "blocks" => blocks})
    assert %{"ok" => true} = authed(conn) |> post(@ingest_path, body) |> json_response(200)
    assert stored_ids(slug) == ["h", "a", "b"]
  end

  test "a BPML publish stores no empty top-level paragraph", %{conn: conn} do
    slug = "spacers-bpml-#{System.unique_integer([:positive])}"
    body = LabelFixtures.paper_attrs(%{"bpml" => bpml_doc(slug)})

    assert %{"ok" => true} = authed(conn) |> post(@ingest_path, body) |> json_response(200)
    assert empty_paragraphs(slug) == []
    assert Enum.count(Content.get_paper(slug).content["blocks"]) == 3
  end

  describe "the BPML push" do
    setup do
      slug = "spacers-push-#{System.unique_integer([:positive])}"
      bpml = String.replace(bpml_doc(slug), "<p></p>\n", "")
      body = LabelFixtures.paper_attrs(%{"bpml" => bpml})
      assert authed(build_conn()) |> post(@ingest_path, body) |> json_response(200)
      {:ok, slug: slug}
    end

    test "a <p></p> the push adds is not stored", %{conn: conn, slug: slug} do
      {bpml, rev} = pull!(slug)
      edited = String.replace(bpml, ~s(<p id="p2">), ~s(<p></p>\n  <p id="p2">))
      assert edited != bpml

      conn =
        authed(conn)
        |> post("#{@ingest_path}/#{slug}/sync", %{"bpml" => edited, "baseRev" => rev})

      assert %{"ok" => true} = json_response(conn, 200)
      assert empty_paragraphs(slug) == []
    end

    test "a push keeps the empty paragraph the stored Paper already holds", %{
      conn: conn,
      slug: slug
    } do
      # An older writer (the canvas) left a scaffold on the stored row.
      paper = Content.get_paper(slug)
      [first | rest] = paper.content["blocks"]
      content = Map.put(paper.content, "blocks", [first, empty("old") | rest])
      paper |> Ecto.Changeset.change(content: content) |> Repo.update!()

      {bpml, rev} = pull!(slug)
      edited = String.replace(bpml, "Second paragraph.", "Second paragraph, edited.")
      assert edited != bpml

      conn =
        authed(conn)
        |> post("#{@ingest_path}/#{slug}/sync", %{"bpml" => edited, "baseRev" => rev})

      assert %{"ok" => true} = json_response(conn, 200)
      assert ids(empty_paragraphs(slug)) == ["old"]
    end
  end

  test "the Markdown import never makes an empty paragraph" do
    blocks = FromMarkdown.blocks("First.\n\n\n\n<p></p>\n\n&nbsp;\n\nSecond.\n")
    refute Enum.any?(blocks, &empty?/1)
    assert Enum.count(blocks, &(&1["type"] == "paragraph")) >= 2
  end
end
