defmodule BarkparkWeb.BulldocsBpmlNestedIdPushTest do
  @moduledoc """
  A block id names one block in the whole paper, at every depth
  (FRIKKern/barkpark#28411). A push that adds a top-level block under an id a
  block inside a nested body already holds (a callout body, a section) is
  refused by name with the id and both paths, and writes nothing. It holds for
  a copy that showed the callout body and for an old copy pulled before
  callout bodies printed.

  An old paper that already repeats an id in two callout bodies stays
  pushable while the push keeps those holders; a push that renames one away
  and adds a new holder of the same id is refused, though the count is the
  same, and the refusal names every holder.
  """
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Content, LabelFixtures, Repo}

  @token "barkpark-test-ingest-token"
  @ingest_path "/v1/plugins/bulldocs/papers"
  @inline ~s(  <callout id="c1" tone="info">Read this first.</callout>)
  @closing ~s(  <p id="p2">Closing.</p>)

  defp text(value), do: [%{"type" => "text", "value" => value}]
  defp p(id, value), do: %{"id" => id, "type" => "paragraph", "content" => text(value)}

  defp stored_blocks do
    [
      p("p1", "Opening."),
      %{"id" => "s0", "type" => "section", "blocks" => [p("s0p", "Inside.")]},
      %{
        "id" => "c1",
        "type" => "callout",
        "tone" => "info",
        "content" => text("Read this first."),
        "slots" => %{"body" => [p("c1-a", "The body paragraph.")]}
      },
      p("p2", "Closing.")
    ]
  end

  defp callout(id, body_id, value) do
    %{
      "id" => id,
      "type" => "callout",
      "tone" => "info",
      "content" => text("Note #{id}."),
      "slots" => %{"body" => [p(body_id, value)]}
    }
  end

  defp legacy_blocks do
    [
      p("p1", "Opening."),
      callout("ca", "x", "First body."),
      callout("cb", "x", "Second body."),
      p("p2", "Closing.")
    ]
  end

  defp paper!(blocks \\ stored_blocks()) do
    slug = "nested-id-push-#{System.unique_integer([:positive])}"

    {:ok, paper} =
      Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: slug, blocks: [p("seed", "Seed.")]}))

    content = paper.content |> Map.put("blocks", blocks) |> Map.delete("body_html")
    paper |> Ecto.Changeset.change(content: content) |> Repo.update!()
    slug
  end

  defp authed(conn) do
    conn
    |> put_req_header("authorization", "Bearer #{@token}")
    |> put_req_header("content-type", "application/json")
  end

  defp pull!(slug) do
    conn = get(scoped_conn(), "/papers/#{slug}/source", %{"format" => "bpml"})
    [rev] = get_resp_header(conn, "x-paper-rev")
    {response(conn, 200), rev}
  end

  defp sync_copy(slug, bpml, rev),
    do:
      scoped_conn()
      |> authed()
      |> post("#{@ingest_path}/#{slug}/sync", %{"bpml" => bpml, "baseRev" => rev})

  defp stored_raw(slug), do: Jason.encode!(get_in(Content.get_paper(slug).content, ["blocks"]))

  defp seg(t), do: hd(Regex.run(~r{  <callout id="c1".*?</callout>}s, t))
  defp old_text(t), do: t |> String.replace(~s( print="2"), "") |> String.replace(seg(t), @inline)

  defp add_top(t, id),
    do: String.replace(t, @closing, ~s(  <p id="#{id}">Again.</p>\n) <> @closing)

  for {copy, name} <- [{:fresh, "a copy that showed the body"}, {:old, "an old copy"}],
      {id, nested_path} <- [{"c1-a", "blocks[2].slots.body[0]"}, {"s0p", "blocks[1].blocks[0]"}] do
    @copy copy
    @id id
    @nested_path nested_path
    test "#{name} that adds a top-level block under nested id #{id} is refused by name, writing nothing" do
      slug = paper!()
      before = stored_raw(slug)
      {bpml, rev} = pull!(slug)
      text = if @copy == :fresh, do: bpml, else: old_text(bpml)
      if @copy == :fresh, do: assert(bpml =~ ~s(print="2"))
      pushed = add_top(text, @id)
      assert pushed != text

      answer = sync_copy(slug, pushed, rev) |> json_response(422)
      error = answer["error"]
      assert error["code"] == "bpml"
      assert error["message"] =~ ~s(block id "#{@id}")
      assert error["message"] =~ @nested_path
      assert error["message"] =~ "blocks[3]"
      assert Enum.sort(error["paths"]) == Enum.sort([@nested_path, "blocks[3]"])
      assert stored_raw(slug) == before
    end
  end

  test "a copy that adds a top-level block under a new id still lands" do
    slug = paper!()
    {bpml, rev} = pull!(slug)
    assert %{"ok" => true} = sync_copy(slug, add_top(bpml, "p9"), rev) |> json_response(200)
  end

  describe "a paper that already repeats an id in two callout bodies" do
    test "keeps landing while the push keeps both holders" do
      slug = paper!(legacy_blocks())
      {bpml, rev} = pull!(slug)
      assert length(Regex.scan(~r{ id="x"}, bpml)) == 2
      pushed = bpml |> add_top("p9") |> String.replace("Second body.", "Second body, edited.")

      assert %{"ok" => true} = sync_copy(slug, pushed, rev) |> json_response(200)
      blocks = Content.get_paper(slug).content["blocks"]
      assert Enum.map(blocks, & &1["id"]) == ~w(p1 ca cb p9 p2)
    end

    test "refuses renaming one holder away and adding a new one, writing nothing" do
      slug = paper!(legacy_blocks())
      before = stored_raw(slug)
      {bpml, rev} = pull!(slug)
      [head, tail] = String.split(bpml, ~s(id="cb"), parts: 2)
      renamed = head <> ~s(id="cb") <> String.replace(tail, ~s(id="x"), ~s(id="y"), global: false)
      pushed = add_top(renamed, "x")
      assert length(Regex.scan(~r{ id="x"}, pushed)) == 2

      error = sync_copy(slug, pushed, rev) |> json_response(422) |> Map.fetch!("error")
      assert error["code"] == "bpml"
      assert error["message"] =~ ~s(block id "x")
      assert error["message"] =~ "blocks[1].slots.body[0]"
      assert error["message"] =~ "blocks[3]"
      assert Enum.sort(error["paths"]) == ["blocks[1].slots.body[0]", "blocks[3]"]
      assert stored_raw(slug) == before
    end

    test "refuses a third holder and names every one, the new one too" do
      slug = paper!(legacy_blocks())
      before = stored_raw(slug)
      {bpml, rev} = pull!(slug)

      error =
        sync_copy(slug, add_top(bpml, "x"), rev) |> json_response(422) |> Map.fetch!("error")

      assert error["code"] == "bpml"
      held = ["blocks[1].slots.body[0]", "blocks[2].slots.body[0]", "blocks[3]"]
      assert Enum.sort(error["paths"]) == held
      for path <- held, do: assert(error["message"] =~ path)
      assert stored_raw(slug) == before
    end
  end
end
