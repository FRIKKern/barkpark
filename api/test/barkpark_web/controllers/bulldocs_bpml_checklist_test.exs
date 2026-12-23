defmodule BarkparkWeb.BulldocsBpmlChecklistTest do
  @moduledoc """
  A Paper with a checklist is pulled, pushed and saved as text like any other
  (task-ff1f2cb13c5baf4c). The parser refused the `task` the printer writes, so
  a save with a pull's fingerprint answered 422 `unreadable_print`.
  """
  # @impacted-by lib/barkpark/portable_doc/bpml/parser.ex
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Content, LabelFixtures, Repo}
  alias Barkpark.PortableDoc.FromMarkdown

  @token "barkpark-test-ingest-token"
  @ingest_path "/v1/plugins/bulldocs/papers"

  defp t(value), do: %{"type" => "text", "value" => value}
  defp p(id, value), do: %{"id" => id, "type" => "paragraph", "content" => [t(value)]}
  defp item(value, checked), do: %{"content" => [t(value)], "checked" => checked}

  defp checklist(items, extra \\ %{}) do
    Map.merge(
      %{"id" => "c", "type" => "list", "ordered" => false, "task" => true, "items" => items},
      extra
    )
  end

  defp lists do
    link = %{"type" => "link", "href" => "https://example.com", "children" => [t("there")]}
    inner = checklist([item("Under", true), item("Under two", false)]) |> Map.delete("id")

    [
      unchecked: checklist([item("One", false)]),
      checked: checklist([item("One", true)]),
      both: checklist([item("One", false), item("Two", true), item("Three", false)]),
      no_key: checklist([%{"content" => [t("One")]}]),
      plain_item: checklist([[t("One")]]),
      item_ids:
        checklist([
          Map.put(item("One", false), "id", "i1"),
          Map.put(item("Two", true), "id", "i2")
        ]),
      empty: checklist([%{"content" => [], "checked" => false}]),
      link: checklist([%{"content" => [t("See "), link], "checked" => true}]),
      nested: checklist([Map.put(item("One", false), "children", [inner])]),
      nested_plain:
        checklist([
          Map.put(item("One", true), "children", [%{"type" => "list", "items" => [[t("U")]]}])
        ]),
      task_false: checklist([[t("One")]], %{"task" => false}),
      task_word: checklist([[t("One")]], %{"task" => "yes"}),
      markdown: "- [ ] One\n- [x] Two\n" |> FromMarkdown.blocks() |> hd() |> Map.put("id", "c")
    ]
  end

  # Stored as given: the row is what is tested, not what today's writers make of it.
  defp paper!(blocks) do
    slug = "bpml-checklist-#{System.unique_integer([:positive])}"

    {:ok, paper} =
      Content.upsert_paper(LabelFixtures.paper_attrs(%{slug: slug, blocks: [p("seed", "Seed.")]}))

    content = paper.content |> Map.put("blocks", blocks) |> Map.delete("body_html")
    paper |> Ecto.Changeset.change(content: content) |> Repo.update!()
    slug
  end

  defp pull(slug) do
    conn = get(scoped_conn(), "/papers/#{slug}/source", %{"format" => "bpml"})
    bpml = response(conn, 200)
    [rev] = get_resp_header(conn, "x-paper-rev")
    [view] = get_resp_header(conn, "x-bpml-view")
    {bpml, rev, view}
  end

  defp send_json(path, body) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{@token}")
    |> put_req_header("content-type", "application/json")
    |> post(@ingest_path <> path, body)
  end

  defp push_copy(slug, bpml, {_, rev, view}),
    do: send_json("/#{slug}/sync", %{"bpml" => bpml, "baseRev" => rev, "bpmlView" => view})

  defp ops(slug, {_, rev, view}, ops) do
    send_json("/#{slug}/ops", %{
      "ifRev" => String.to_integer(rev),
      "bpmlView" => view,
      "ops" => ops
    })
  end

  defp stored(slug), do: get_in(Content.get_paper(slug).content, ["blocks"])
  defp stored(slug, id), do: Enum.find(stored(slug), &(&1["id"] == id))

  # Every item's words and whether it is ticked, as a reader sees it.
  defp ticks(%{"items" => items}) do
    for item <- items do
      item = if is_map(item), do: item, else: %{"content" => item}
      {item["content"], item["checked"] == true, Enum.map(item["children"] || [], &ticks/1)}
    end
  end

  test "each checklist is added with the fingerprint of the text, and the next save goes too" do
    for {name, list} <- lists() do
      slug = paper!([p("p1", "Before.")])
      append = %{"op" => "append-block", "block" => list}
      assert {name, %{"ok" => true}} = {name, json_response(ops(slug, pull(slug), [append]), 200)}
      # The writer stores an item map with only `content` as the plain item.
      list = if name == :no_key, do: lists()[:plain_item], else: list
      assert {name, stored(slug, "c")} == {name, list}

      edit = %{"op" => "replace-block", "id" => "p1", "block" => p("p1", "After.")}
      assert {name, %{"ok" => true}} = {name, json_response(ops(slug, pull(slug), [edit]), 200)}
      assert {name, stored(slug)} == {name, [p("p1", "After."), list]}
    end
  end

  test "each checklist is pulled and pushed back unchanged, and stays as stored when another block is edited" do
    for {name, list} <- lists() do
      before = [p("p1", "Before."), list]
      slug = paper!(before)
      {bpml, _, _} = pulled = pull(slug)

      assert {name, %{"unchanged" => true}} =
               {name, json_response(push_copy(slug, bpml, pulled), 200)}

      assert {name, stored(slug)} == {name, before}

      edited = String.replace(bpml, "Before.", "After.")
      assert {name, %{"ok" => true}} = {name, json_response(push_copy(slug, edited, pulled), 200)}
      assert {name, stored(slug)} == {name, [p("p1", "After."), list]}
    end
  end

  test "a stored list whose `task` is a number or a map is named in the pull, and kept when the rest is edited" do
    for value <- [1, %{"a" => 1}] do
      list = checklist([item("One", true)], %{"task" => value})
      slug = paper!([p("p1", "Before."), list])
      {bpml, _, _} = pulled = pull(slug)
      assert bpml =~ "its task is not true or false"

      assert json_response(push_copy(slug, bpml, pulled), 200)["unchanged"]
      edited = String.replace(bpml, "Before.", "After.")
      assert json_response(push_copy(slug, edited, pulled), 200)["ok"]
      assert stored(slug) == [p("p1", "After."), list]

      edit = %{"op" => "replace-block", "id" => "p1", "block" => p("p1", "Again.")}
      assert json_response(ops(slug, pull(slug), [edit]), 200)["ok"]
      assert stored(slug) == [p("p1", "Again."), list]
    end
  end

  test "an edit inside a checklist changes that item and no tick" do
    slug = paper!([checklist([item("One", false), item("Two", true), item("Three", false)])])
    {bpml, _, _} = pulled = pull(slug)

    assert json_response(push_copy(slug, String.replace(bpml, "Two", "Two, done"), pulled), 200)[
             "ok"
           ]

    assert stored(slug, "c")["task"] == true

    assert ticks(stored(slug, "c")) == [
             {[t("One")], false, []},
             {[t("Two, done")], true, []},
             {[t("Three")], false, []}
           ]
  end

  test "what a checklist holds and the text does not show is still protected" do
    hidden = Map.merge(item("One", false), %{"id" => "i1", "audit" => "kept note"})
    list = checklist([hidden, item("Two", true)])
    slug = paper!([p("p1", "Before."), list])
    {bpml, _, _} = pulled = pull(slug)
    refute bpml =~ "kept note"

    gone = String.replace(bpml, ~s(    <li id="i1">One</li>\n), "")
    assert gone != bpml
    error = json_response(push_copy(slug, gone, pulled), 422)["error"]
    assert error["code"] == "bpml_unshown"
    assert stored(slug, "c") == list

    # An edit beside it carries the hidden part along.
    beside = String.replace(bpml, "Two", "Two, edited")
    assert json_response(push_copy(slug, beside, pulled), 200)["ok"]
    assert hd(stored(slug, "c")["items"]) == hidden
  end

  test "a fingerprint from before a checklist changed is still refused" do
    slug = paper!([p("p1", "Before."), checklist([item("One", false)])])
    old = pull(slug)
    ticked = %{"op" => "replace-block", "id" => "c", "block" => checklist([item("One", true)])}
    assert json_response(ops(slug, old, [ticked]), 200)["ok"]

    late = %{"op" => "replace-block", "id" => "c", "block" => checklist([item("Mine", false)])}
    assert json_response(ops(slug, old, [late]), 412)["error"]["code"] == "precondition_failed"
    assert stored(slug, "c") == checklist([item("One", true)])
  end
end
