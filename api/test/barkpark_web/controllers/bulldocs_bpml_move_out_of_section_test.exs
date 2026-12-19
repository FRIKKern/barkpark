defmodule BarkparkWeb.BulldocsBpmlMoveOutOfSectionTest do
  @moduledoc """
  `bp paper pull` → move a callout out of a section to the top → `bp paper
  push`, from a fresh copy (#28401). Each row names the move it pushes. The
  moved callout is stored byte-equal at the top; a refused push writes nothing.
  Every Paper is a scratch slug; the blocks go straight to the row, as the
  paper editor stores them.
  """
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.Content
  alias Barkpark.LabelFixtures
  alias Barkpark.Repo

  @token "barkpark-test-ingest-token"
  @ingest_path "/v1/plugins/bulldocs/papers"

  defp text(value), do: [%{"type" => "text", "value" => value}]
  defp p(id, value), do: %{"id" => id, "type" => "paragraph", "content" => text(value)}
  defp section(id, blocks), do: %{"id" => id, "type" => "section", "blocks" => blocks}

  defp callout do
    %{
      "id" => "c1",
      "type" => "callout",
      "tone" => "info",
      "content" => text("Read this first."),
      "slots" => %{"body" => [p("c1-a", "The body paragraph.")]}
    }
  end

  # The callout in a section.
  defp one_deep,
    do: [p("p1", "Open."), section("s1", [p("s1p", "In one."), callout()]), p("p2", "Close.")]

  # The callout in a section in a section.
  defp two_deep do
    [
      p("p1", "Open."),
      section("s1", [p("s1p", "In one."), section("s2", [p("s2p", "In two."), callout()])]),
      p("p2", "Close.")
    ]
  end

  defp authed(conn) do
    conn
    |> put_req_header("authorization", "Bearer #{@token}")
    |> put_req_header("content-type", "application/json")
  end

  defp with_blocks!(blocks) do
    slug = "move-out-#{System.unique_integer([:positive])}"

    {:ok, paper} =
      Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: slug, blocks: [p("seed", "Seed.")]}))

    content = paper.content |> Map.put("blocks", blocks) |> Map.delete("body_html")
    paper |> Ecto.Changeset.change(content: content) |> Repo.update!()
    slug
  end

  defp pull!(slug) do
    conn = get(scoped_conn(), "/papers/#{slug}/source", %{"format" => "bpml"})
    [rev] = get_resp_header(conn, "x-paper-rev")
    {response(conn, 200), rev}
  end

  defp push_copy(slug, bpml, rev) do
    scoped_conn()
    |> authed()
    |> post("#{@ingest_path}/#{slug}/sync", %{"bpml" => bpml, "baseRev" => rev})
  end

  defp stored(slug), do: get_in(Content.get_paper(slug).content, ["blocks"])

  # The lines of the element that opens with `open`, through its closing tag
  # at the same indent: `{before, element, after}`.
  defp cut(bpml, open) do
    lines = String.split(bpml, "\n")
    at = Enum.find_index(lines, &String.contains?(&1, open))
    indent = lines |> Enum.at(at) |> then(&(byte_size(&1) - byte_size(String.trim_leading(&1))))
    tag = open |> String.trim_leading("<") |> String.split(" ") |> hd()
    close = String.duplicate(" ", indent) <> "</#{tag}>"
    len = Enum.find_index(Enum.drop(lines, at), &(&1 == close)) + 1
    {Enum.take(lines, at), Enum.slice(lines, at, len), Enum.drop(lines, at + len), indent}
  end

  defp reindent(element, from, to) do
    Enum.map(element, &(String.duplicate(" ", to) <> binary_part(&1, from, byte_size(&1) - from)))
  end

  # The element opening with `open`, taken out and put back at the top level,
  # first (`:head`) or last (`:tail`).
  defp lift(bpml, open, where) do
    {before, element, rest, indent} = cut(bpml, open)
    lines = before ++ rest
    element = reindent(element, indent, 2)

    at =
      case where do
        :head -> Enum.find_index(lines, &(&1 == "  </meta>")) + 1
        :tail -> Enum.find_index(lines, &(&1 == "</paper>"))
      end

    lines |> List.insert_at(at, element) |> List.flatten() |> Enum.join("\n")
  end

  defp drop(bpml, open) do
    {before, _element, rest, _indent} = cut(bpml, open)
    Enum.join(before ++ rest, "\n")
  end

  defp top_ids(slug), do: Enum.map(stored(slug), & &1["id"])

  defp ids_in(blocks) do
    Enum.flat_map(blocks, fn b -> [b["id"] | ids_in(b["blocks"] || [])] end)
  end

  defp landed!(slug, moved) do
    assert %{"ok" => true} = push_copy(slug, moved, elem(pull!(slug), 1)) |> json_response(200)
  end

  defp assert_at_top!(slug, index) do
    blocks = stored(slug)
    assert Enum.at(blocks, index) == callout()
    assert Enum.count(ids_in(blocks), &(&1 == "c1")) == 1
  end

  describe "a fresh copy moves the callout to the top" do
    test "from a section, first" do
      slug = with_blocks!(one_deep())
      {bpml, _rev} = pull!(slug)
      landed!(slug, lift(bpml, ~s(<callout id="c1"), :head))
      assert top_ids(slug) == ["c1", "p1", "s1", "p2"]
      assert_at_top!(slug, 0)
      assert Enum.at(stored(slug), 2) == section("s1", [p("s1p", "In one.")])
    end

    test "from a section, last" do
      slug = with_blocks!(one_deep())
      {bpml, _rev} = pull!(slug)
      landed!(slug, lift(bpml, ~s(<callout id="c1"), :tail))
      assert top_ids(slug) == ["p1", "s1", "p2", "c1"]
      assert_at_top!(slug, 3)
    end

    test "from a section in a section, first" do
      slug = with_blocks!(two_deep())
      {bpml, _rev} = pull!(slug)
      landed!(slug, lift(bpml, ~s(<callout id="c1"), :head))
      assert top_ids(slug) == ["c1", "p1", "s1", "p2"]
      assert_at_top!(slug, 0)

      assert Enum.at(stored(slug), 2) ==
               section("s1", [p("s1p", "In one."), section("s2", [p("s2p", "In two.")])])
    end

    test "from a section in a section, last" do
      slug = with_blocks!(two_deep())
      {bpml, _rev} = pull!(slug)
      landed!(slug, lift(bpml, ~s(<callout id="c1"), :tail))
      assert top_ids(slug) == ["p1", "s1", "p2", "c1"]
      assert_at_top!(slug, 3)
    end
  end

  describe "from a section in a section, the callout moves to the top and that section" do
    test "is deleted" do
      slug = with_blocks!(two_deep())
      {bpml, _rev} = pull!(slug)
      moved = bpml |> lift(~s(<callout id="c1"), :head) |> drop(~s(<section id="s2"))
      landed!(slug, moved)
      assert top_ids(slug) == ["c1", "p1", "s1", "p2"]
      assert_at_top!(slug, 0)
      assert Enum.at(stored(slug), 2) == section("s1", [p("s1p", "In one.")])
    end

    test "is given a new id" do
      slug = with_blocks!(two_deep())
      {bpml, _rev} = pull!(slug)

      moved =
        bpml
        |> lift(~s(<callout id="c1"), :head)
        |> String.replace(~s(<section id="s2">), ~s(<section id="s2-new">))

      landed!(slug, moved)
      assert top_ids(slug) == ["c1", "p1", "s1", "p2"]
      assert_at_top!(slug, 0)

      assert Enum.at(stored(slug), 2) ==
               section("s1", [p("s1p", "In one."), section("s2-new", [p("s2p", "In two.")])])
    end

    test "is moved to the top as well" do
      slug = with_blocks!(two_deep())
      {bpml, _rev} = pull!(slug)
      moved = bpml |> lift(~s(<callout id="c1"), :head) |> lift(~s(<section id="s2"), :tail)
      landed!(slug, moved)
      assert top_ids(slug) == ["c1", "p1", "s1", "p2", "s2"]
      assert_at_top!(slug, 0)
      assert Enum.at(stored(slug), 2) == section("s1", [p("s1p", "In one.")])
      assert Enum.at(stored(slug), 4) == section("s2", [p("s2p", "In two.")])
    end
  end

  # The store holds `"marks" => []` on a text node; the parser drops the
  # empty key. An unedited callout lifted out keeps its stored bytes.
  describe "a callout lifted unedited keeps its stored bytes" do
    test "an empty marks list inside the callout survives the move" do
      marked = fn value -> [%{"type" => "text", "value" => value, "marks" => []}] end

      stored_callout =
        callout()
        |> Map.put("content", marked.("Read this first."))
        |> put_in(["slots", "body"], [
          %{"id" => "c1-a", "type" => "paragraph", "content" => marked.("The body paragraph.")}
        ])

      slug =
        with_blocks!([
          p("p1", "Open."),
          section("s1", [
            p("s1p", "In one."),
            section("s2", [p("s2p", "In two."), stored_callout])
          ])
        ])

      {bpml, _rev} = pull!(slug)
      landed!(slug, lift(bpml, ~s(<callout id="c1"), :head))
      assert top_ids(slug) == ["c1", "p1", "s1"]
      assert hd(stored(slug)) == stored_callout
      assert Jason.encode!(hd(stored(slug))) == Jason.encode!(stored_callout)
    end
  end

  describe "a refused move writes nothing" do
    test "the callout copied to the top and kept in its section is refused (an id twice)" do
      slug = with_blocks!(two_deep())
      {bpml, rev} = pull!(slug)
      before = stored(slug)
      {_before, element, _rest, indent} = cut(bpml, ~s(<callout id="c1"))

      copy =
        String.replace(
          bpml,
          "  </meta>\n",
          "  </meta>\n" <> Enum.join(reindent(element, indent, 2), "\n") <> "\n"
        )

      assert push_copy(slug, copy, rev).status == 422
      assert stored(slug) == before
    end

    test "a move pushed on a stale rev is refused" do
      slug = with_blocks!(one_deep())
      {bpml, rev} = pull!(slug)
      before = stored(slug)
      moved = lift(bpml, ~s(<callout id="c1"), :head)

      assert push_copy(slug, moved, "#{rev}0").status == 412
      assert stored(slug) == before
    end

    test "a move that gives the section in a section an id another block holds is refused" do
      slug = with_blocks!(two_deep())
      {bpml, rev} = pull!(slug)
      before = stored(slug)

      moved =
        bpml
        |> lift(~s(<callout id="c1"), :head)
        |> String.replace(~s(<section id="s2">), ~s(<section id="p1">))

      assert push_copy(slug, moved, rev).status == 422
      assert stored(slug) == before
    end

    test "a move whose callout does not parse is refused" do
      slug = with_blocks!(two_deep())
      {bpml, rev} = pull!(slug)
      before = stored(slug)

      moved =
        bpml
        |> lift(~s(<callout id="c1"), :head)
        |> String.replace("</callout>", "", global: false)

      assert push_copy(slug, moved, rev).status == 422
      assert stored(slug) == before
    end
  end
end
