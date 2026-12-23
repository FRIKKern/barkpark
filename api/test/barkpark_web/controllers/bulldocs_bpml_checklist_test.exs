defmodule BarkparkWeb.BulldocsBpmlChecklistTest do
  @moduledoc """
  A Paper with a checklist is pulled, pushed and saved as text like any other
  (task-ff1f2cb13c5baf4c). The parser refused the `task` the printer writes, so
  a save with a pull's fingerprint answered 422 `unreadable_print`.
  """
  # @impacted-by lib/barkpark/portable_doc/bpml/parser.ex
  # @impacted-by lib/barkpark/portable_doc/bpml/list_items.ex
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

  # An address of its own for each write: they share a budget of 60 a minute.
  defp send_json(path, body) do
    n = System.unique_integer([:positive])

    %{
      scoped_conn()
      | remote_ip: {10, rem(div(n, 65_536), 256), rem(div(n, 256), 256), rem(n, 256)}
    }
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

  test "each checklist is added with the fingerprint of the text, and the next save goes too" do
    for {name, list} <- lists() do
      slug = paper!([p("p1", "Before.")])
      append = %{"op" => "append-block", "block" => list}
      assert {name, %{"ok" => true}} = {name, json_response(ops(slug, pull(slug), [append]), 200)}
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

    assert stored(slug, "c") ==
             checklist([item("One", false), item("Two, done", true), item("Three", false)])
  end

  # ── every ordinary edit, from every stored shape ────────────────────────────

  # An item that is not ticked, as it may be stored. Studio and Markdown write the
  # key; other writers leave it out, and older rows hold the words alone.
  defp open(:key, words, more), do: Map.merge(item(words, false), more)
  defp open(:no_key, words, more), do: Map.put(more, "content", [t(words)])
  defp open(:words, words, more) when more == %{}, do: [t(words)]
  defp open(:words, words, more), do: open(:no_key, words, more)

  defp model(shape, nested?, ids?) do
    id = fn n -> if ids?, do: %{"id" => n}, else: %{} end

    under =
      if nested? do
        inner = [
          Map.merge(item("Under", true), id.("u1")),
          open(shape, "Below", id.("u2"))
        ]

        %{"children" => [checklist(inner) |> Map.delete("id")]}
      else
        %{}
      end

    [
      open(shape, "One", Map.merge(id.("i1"), under)),
      Map.merge(item("Two", true), id.("i2")),
      open(shape, "Three", id.("i3"))
    ]
  end

  # The item with `words`, at any depth, through `fun` (nil takes it away).
  defp change(items, words, fun) do
    Enum.flat_map(items, fn item ->
      if words(item) == words do
        List.wrap(if is_nil(fun), do: nil, else: [fun.(item)])
      else
        case item do
          %{"children" => [inner]} ->
            [%{item | "children" => [%{inner | "items" => change(inner["items"], words, fun)}]}]

          _ ->
            [item]
        end
      end
    end)
  end

  defp words(%{"content" => [%{"value" => words}]}), do: words
  defp words([%{"value" => words}]), do: words

  defp as_map(item), do: if(is_map(item), do: item, else: %{"content" => item})
  defp ticked(item, value), do: item |> as_map() |> Map.put("checked", value)

  # An edited item without an id says its tick from then on; with an id it is as stored.
  defp reworded(item, words) do
    item = item |> as_map() |> Map.put("content", [t(words)])
    if item["id"], do: item, else: Map.put_new(item, "checked", false)
  end

  defp line(bpml, words),
    do: bpml |> String.split("\n") |> Enum.find(&(&1 =~ ~r/<li[^>]*>#{words}(<|$)/))

  defp edit_line(bpml, words, fun) do
    line = line(bpml, words)
    String.replace(bpml, line <> "\n", fun.(line))
  end

  defp tick(bpml, words),
    do:
      edit_line(
        bpml,
        words,
        &(String.replace(&1, ">" <> words, ~s( checked="true">) <> words) <> "\n")
      )

  defp untick(bpml, words),
    do: edit_line(bpml, words, &(String.replace(&1, ~s( checked="true"), "") <> "\n"))

  # {what is done, the text after it, the items after it}
  defp edits(nested?) do
    flat = [
      {"tick", &tick(&1, "Three"), &change(&1, "Three", fn i -> ticked(i, true) end)},
      {"tick the first", &tick(&1, "One"), &change(&1, "One", fn i -> ticked(i, true) end)},
      {"untick", &untick(&1, "Two"), &change(&1, "Two", fn i -> ticked(i, false) end)},
      {"add", &edit_line(&1, "Two", fn l -> l <> "\n    <li>New</li>\n" end),
       &List.insert_at(&1, 2, item("New", false))},
      {"add ticked",
       &edit_line(&1, "Two", fn l -> l <> "\n    <li checked=\"true\">New</li>\n" end),
       &List.insert_at(&1, 2, item("New", true))},
      {"remove", &edit_line(&1, "Three", fn _ -> "" end), &change(&1, "Three", nil)},
      {"remove a ticked one", &edit_line(&1, "Two", fn _ -> "" end), &change(&1, "Two", nil)},
      {"move",
       fn bpml ->
         three = line(bpml, "Three")

         bpml
         |> edit_line("Three", fn _ -> "" end)
         |> edit_line("One", fn l -> three <> "\n" <> l <> "\n" end)
       end, fn [one, two, three] -> [three, one, two] end},
      {"edit a word", &String.replace(&1, "Two", "Two, done"),
       &change(&1, "Two", fn i -> reworded(i, "Two, done") end)},
      {"edit a word, not ticked", &String.replace(&1, "Three", "Third"),
       &change(&1, "Three", fn i -> reworded(i, "Third") end)},
      {"edit the first", &String.replace(&1, "One", "First"),
       &change(&1, "One", fn i -> reworded(i, "First") end)}
    ]

    below = [
      {"tick below", &tick(&1, "Below"), &change(&1, "Below", fn i -> ticked(i, true) end)},
      {"untick below", &untick(&1, "Under"), &change(&1, "Under", fn i -> ticked(i, false) end)},
      {"remove below", &edit_line(&1, "Under", fn _ -> "" end), &change(&1, "Under", nil)},
      {"edit below", &String.replace(&1, "Below", "Beneath"),
       &change(&1, "Below", fn i -> reworded(i, "Beneath") end)}
    ]

    if nested?, do: flat ++ below, else: flat
  end

  test "each ordinary edit of a checklist is saved, and changes nothing else in it" do
    for shape <- [:key, :no_key, :words],
        nested? <- [false, true],
        ids? <- [false, true],
        not (shape == :words and ids?),
        {name, text, items} <- edits(nested?) do
      case_name = {shape, nested: nested?, ids: ids?, edit: name}
      before = model(shape, nested?, ids?)
      slug = paper!([p("p1", "Before."), checklist(before)])
      {bpml, _, _} = pulled = pull(slug)
      edited = text.(bpml)
      assert {case_name, edited} != {case_name, bpml}

      conn = push_copy(slug, edited, pulled)
      assert {case_name, conn.status, conn.resp_body} == {case_name, 200, conn.resp_body}

      assert {case_name, stored(slug)} ==
               {case_name, [p("p1", "Before."), checklist(items.(before))]}
    end
  end

  test "two unticked items with the same words each keep how they were stored" do
    items = [item("Same", false), %{"content" => [t("Same")]}, [t("Same")], item("Two", true)]
    slug = paper!([checklist(items)])
    {bpml, _, _} = pulled = pull(slug)
    edited = String.replace(bpml, "Two", "Two, done")
    assert json_response(push_copy(slug, edited, pulled), 200)["ok"]
    assert stored(slug, "c") == checklist(List.replace_at(items, 3, item("Two, done", true)))
  end

  test "a checklist written as text says of every item whether it is ticked" do
    slug = paper!([p("p1", "Before.")])
    {bpml, _, _} = pulled = pull(slug)

    list =
      ~s(  <ul id="c" ordered="false" task="true">\n    <li>One</li>\n    <li checked="true">Two</li>\n  </ul>\n)

    edited = String.replace(bpml, "</paper>", list <> "</paper>")
    assert json_response(push_copy(slug, edited, pulled), 200)["ok"]
    assert stored(slug, "c") == checklist([item("One", false), item("Two", true)])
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
