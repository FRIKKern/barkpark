defmodule BarkparkWeb.BulldocsBpmlChecklistSpellingTest do
  @moduledoc """
  A tick, and a checklist, that a person, a formatter or a language model spelled
  another way than the printer does (task-ff1f2cb13c5baf4c). What HTML knows as
  ticked is ticked; what nobody can say the meaning of is refused, at every door
  that takes a Paper as text, and nothing is written.
  """
  # @impacted-by lib/barkpark/portable_doc/bpml/parser.ex
  # @impacted-by lib/barkpark/portable_doc/bpml/list_items.ex
  # @impacted-by lib/barkpark/plugins/bulldocs/web/bpml_ops.ex
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Content, LabelFixtures, Repo}
  alias Barkpark.PortableDoc.Bpml

  @token "barkpark-test-ingest-token"
  @ingest_path "/v1/plugins/bulldocs/papers"

  @ticked ~w(checked checked="" checked="checked" checked="CHECKED" checked="true" checked="TRUE" checked="True")
  @unticked ~w(checked="false" checked="FALSE")
  @refused ["1", "0", "yes", "on", " true ", "x", "null"]
  # What `task` holds when it is written another way than "true".
  @other_tasks ["", "task", "TRUE", "yes", "1"]

  defp t(value), do: %{"type" => "text", "value" => value}
  defp p(id, value), do: %{"id" => id, "type" => "paragraph", "content" => [t(value)]}
  defp item(value, checked), do: %{"content" => [t(value)], "checked" => checked}

  defp list(items, task),
    do: %{"id" => "c", "type" => "list", "ordered" => false, "task" => task, "items" => items}

  defp checklist, do: list([item("One", true), item("Two", false)], true)

  defp paper!(blocks) do
    slug = "bpml-spelling-#{System.unique_integer([:positive])}"
    seed = LabelFixtures.paper_attrs(%{slug: slug, blocks: [p("seed", "Seed.")]})
    {:ok, paper} = Content.upsert_paper(seed)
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
    address = {10, rem(div(n, 65_536), 256), rem(div(n, 256), 256), rem(n, 256)}

    %{scoped_conn() | remote_ip: address}
    |> put_req_header("authorization", "Bearer #{@token}")
    |> put_req_header("content-type", "application/json")
    |> post(@ingest_path <> path, body)
  end

  defp sync(slug, bpml, {_, rev, view}),
    do: send_json("/#{slug}/sync", %{"bpml" => bpml, "baseRev" => rev, "bpmlView" => view})

  # A bp from before the fingerprint. It may add, and not change, what is there.
  defp old_sync(slug, bpml, {_, rev, _}),
    do: send_json("/#{slug}/sync", %{"bpml" => bpml, "baseRev" => rev})

  # With what the pull said, as a change of what is there needs.
  defp seen(slug, body) do
    {_, rev, view} = pull(slug)
    Map.merge(body, %{"bpmlView" => view, "ifRev" => String.to_integer(rev)})
  end

  defp op(slug, op), do: send_json("/#{slug}/ops", %{"ops" => [op]})
  defp stored(slug), do: get_in(Content.get_paper(slug).content, ["blocks"])
  defp stored(slug, id), do: Enum.find(stored(slug), &(&1["id"] == id))
  defp ticks(slug), do: for(%{"checked" => c} <- stored(slug, "c")["items"], do: c)

  # Every text in an answer, on lines.
  defp said(%{} = map), do: map |> Map.values() |> Enum.map_join("\n", &said/1)
  defp said(list) when is_list(list), do: Enum.map_join(list, "\n", &said/1)
  defp said(value), do: to_string(value)

  defp swap(text, from, to) do
    assert text =~ from
    String.replace(text, from, to)
  end

  defp by_hand(bpml, attrs, items),
    do: swap(bpml, "</paper>", "  <ul id=\"c\" #{attrs}>\n#{items}\n  </ul>\n</paper>")

  # ── the tick ────────────────────────────────────────────────────────────────

  test "each spelling HTML knows as ticked is ticked, and `false` is not" do
    for {how, tick} <- Enum.map(@ticked, &{&1, true}) ++ Enum.map(@unticked, &{&1, false}) do
      # Another word was changed in a Paper whose text something else rewrote.
      slug = paper!([p("p1", "Before."), checklist()])
      {bpml, _, _} = pulled = pull(slug)
      text = bpml |> swap(~s(checked="true"), how) |> swap("Before.", "After.")
      assert {how, 200} == {how, sync(slug, text, pulled).status}
      assert {how, stored(slug, "p1")} == {how, p("p1", "After.")}
      assert {how, ticks(slug)} == {how, [tick, false]}

      # A new checklist, written by hand; an item may have no words.
      slug = paper!([p("p1", "Before.")])
      {bpml, _, _} = pulled = pull(slug)
      text = by_hand(bpml, ~s(task="true"), "<li #{how}>One</li>\n<li #{how}/>\n<li>Three</li>")
      assert {how, 200} == {how, sync(slug, text, pulled).status}
      assert {how, ticks(slug)} == {how, [tick, tick, false]}
    end
  end

  test "the text comes back with the printer's own spelling" do
    slug = paper!([p("p1", "Before."), checklist()])
    {bpml, _, _} = pulled = pull(slug)
    rewritten = swap(bpml, ~s(checked="true"), "checked")
    assert %{"unchanged" => true} = json_response(sync(slug, rewritten, pulled), 200)
    assert {^bpml, _, _} = pull(slug)
  end

  test "any other value is refused with the value, the line and what to write" do
    for value <- @refused do
      before = [p("p1", "Before."), checklist()]
      slug = paper!(before)
      {bpml, _, _} = pulled = pull(slug)
      text = bpml |> swap(~s(checked="true"), ~s(checked="#{value}")) |> swap("Before.", "After.")

      line =
        1 +
          Enum.find_index(String.split(text, "\n"), &String.contains?(&1, ~s(checked="#{value}")))

      assert %{"code" => "bpml", "errors" => [error]} =
               json_response(sync(slug, text, pulled), 422)["error"]

      assert %{"code" => "bad-tick", "line" => ^line, "message" => message, "hint" => hint} =
               error

      assert message =~ ~s(checked="#{value}")
      assert hint =~ ~s(write checked="true")
      assert {value, stored(slug)} == {value, before}
    end
  end

  test "a tag over many lines, and an item of its own, are refused at the line they begin" do
    bpml =
      "<ul task=\"true\">\n<li>A</li>\n<li\n  checked=\"yes\"\n>B</li>\n<li checked=\"1\"/>\n</ul>"

    assert {:error, errors} = Bpml.parse_blocks(bpml)
    assert Enum.map(errors, & &1.line) == [3, 6]
  end

  test "only the list an item is in decides, nested either way" do
    inner = fn outer, inner ->
      ~s(<ul#{outer}><li>A<ul#{inner}><li checked="yes">b</li></ul></li></ul>)
    end

    task = ~s( task="true")
    assert {:error, [%{code: "bad-tick"}]} = Bpml.parse_blocks(inner.("", task))
    assert {:error, [%{code: "bad-tick"}]} = Bpml.parse_blocks(inner.(task, task))
    assert {:ok, [%{"items" => [%{"children" => [_]}]}]} = Bpml.parse_blocks(inner.(task, ""))
  end

  # As on main: an ordinary list shows no tick. `checked` is stored, true only for
  # "true" and false for every other value, and nothing is refused.
  test "in an ordinary list only `true` is ticked, and no value is refused" do
    for value <- ["", "checked", "TRUE", "false" | @refused] do
      assert {:ok, [%{"items" => [one, two, three]}]} =
               Bpml.parse_blocks(
                 ~s(<ul><li checked="#{value}">a</li><li checked="true">b</li><li>c</li></ul>)
               )

      assert {value, one} == {value, item("a", false)}
      assert two == item("b", true)
      assert three == [t("c")]
    end
  end

  # ── the list ────────────────────────────────────────────────────────────────

  test "a checklist whose `task` came back another way is refused, and stays as stored" do
    for task <- @other_tasks, send <- [&sync/3, &old_sync/3], nested? <- [false, true] do
      inner = Map.delete(checklist(), "id")

      list =
        if nested?,
          do: list([Map.put(item("Above", true), "children", [inner])], true),
          else: checklist()

      before = [p("p1", "Before."), list]
      slug = paper!(before)
      {bpml, _, _} = pulled = pull(slug)
      lists = String.split(bpml, ~s(task="true"))
      # The last one: the nested list, when there is one.
      {head, [tail]} = Enum.split(lists, -1)
      text = Enum.join(head, ~s(task="true")) <> ~s(task="#{task}") <> tail

      error = json_response(send.(slug, swap(text, "Before.", "After."), pulled), 422)["error"]
      assert %{"code" => "bpml", "message" => message, "hint" => hint} = error
      assert message =~ ~s(task="#{task}" on a <ul> in list c)
      assert hint =~ ~s(write task="true")
      assert {task, stored(slug)} == {task, before}
    end

    # As a formatter writes both.
    slug = paper!([checklist()])
    {bpml, _, _} = pulled = pull(slug)
    text = bpml |> swap(~s(task="true"), "task") |> swap(~s(checked="true"), "checked")
    assert json_response(sync(slug, text, pulled), 422)["error"]["message"] =~ ~s(task="")
    assert stored(slug) == [checklist()]
  end

  test "a list stored with a text in `task` is pulled, pushed and edited, and can be mended" do
    for task <- @other_tasks do
      list = list([item("One", true), item("Two", true)], task)
      before = [p("p1", "Before."), list]
      slug = paper!(before)
      {bpml, _, _} = pulled = pull(slug)
      assert json_response(sync(slug, bpml, pulled), 200)["unchanged"]
      assert {task, stored(slug)} == {task, before}

      assert json_response(sync(slug, swap(bpml, "Before.", "After."), pulled), 200)["ok"]
      assert {task, stored(slug)} == {task, [p("p1", "After."), list]}

      {bpml, _, _} = pulled = pull(slug)
      assert json_response(sync(slug, swap(bpml, "Two", "Two!"), pulled), 200)["ok"]

      assert {task, stored(slug, "c")} ==
               {task, list([item("One", true), item("Two!", true)], task)}

      # Not a second one, and not another text.
      {bpml, _, _} = pulled = pull(slug)
      twice = swap(bpml, "Two!</li>", ~s(Two!<ul task="#{task}"><li>x</li></ul></li>))
      assert json_response(sync(slug, twice, pulled), 422)["error"]["message"] =~ "task="
      other = swap(bpml, ~s(task="#{task}"), ~s(task="another"))
      assert json_response(sync(slug, other, pulled), 422)["error"]["message"] =~ "another"

      right = swap(bpml, ~s(task="#{task}"), ~s(task="true"))
      assert json_response(sync(slug, right, pulled), 200)["ok"]

      assert {task, stored(slug, "c")} ==
               {task, list([item("One", true), item("Two!", true)], true)}
    end
  end

  # ── every door that takes text ──────────────────────────────────────────────

  test "both are refused at every door, for a Paper that is there and one that is not" do
    checked = ~s(<ul id="c" task="true"><li checked="yes">One</li></ul>)

    for {name, list, says} <- [
          {:tick, checked, ~s(checked="yes")}
          | for(
              task <- @other_tasks,
              do:
                {:task, ~s(<ul id="c" task="#{task}"><li checked="true">One</li></ul>),
                 ~s(task="#{task}")}
            )
        ],
        there? <- [true, false] do
      before = [p("p1", "Before."), checklist()]

      slug =
        if there?, do: paper!(before), else: "bpml-none-#{System.unique_integer([:positive])}"

      document = fn list -> ~s(<paper slug="#{slug}" title="T"><h1>T</h1>#{list}</paper>) end
      rev = if there?, do: elem(pull(slug), 1), else: "0"
      body = LabelFixtures.paper_attrs(%{"bpml" => document.(list)})

      doors = [
        sync: send_json("/#{slug}/sync", Map.put(body, "baseRev", rev)),
        ingest: send_json("", body)
      ]

      fragments =
        if there? do
          [
            replace: op(slug, %{"op" => "replace-block", "id" => "c", "bpml" => list}),
            append:
              op(slug, %{"op" => "append-block", "bpml" => swap(list, ~s(id="c"), ~s(id="n"))})
          ]
        else
          []
        end

      for {door, conn} <- doors ++ fragments do
        assert {name, there?, door, 422} == {name, there?, door, conn.status}
        assert conn |> json_response(422) |> said() =~ says, "#{door}"
      end

      dry =
        json_response(send_json("/validate", %{"bpml" => document.(list), "slug" => slug}), 200)

      assert %{"valid" => false, "violations" => violations} = dry
      assert Enum.any?(violations, &(&1["message"] =~ says))

      if there?,
        do: assert(stored(slug) == before),
        else: assert(Content.get_paper(slug) == nil)
    end
  end

  test "a list stored with that very text goes through ingest and a fragment as it is" do
    before = [p("p1", "Before."), list([item("One", true)], "yes")]
    slug = paper!(before)
    kept = ~s(<ul id="c" ordered="false" task="yes"><li checked="true">New</li></ul>)

    replace = fn bpml ->
      ops = [%{"op" => "replace-block", "id" => "c", "bpml" => bpml}]
      json_response(send_json("/#{slug}/ops", seen(slug, %{"ops" => ops})), 200)
    end

    assert replace.(kept)["ok"]
    assert stored(slug, "c") == list([item("New", true)], "yes")

    {bpml, _, _} = pull(slug)
    body = LabelFixtures.paper_attrs(%{"bpml" => swap(bpml, "New", "Newer")})
    assert json_response(send_json("", seen(slug, body)), 200)["ok"]
    assert stored(slug, "c")["task"] == "yes"

    # The fragment may leave the id out: the op names the block.
    assert replace.(swap(kept, ~s( id="c"), ""))["ok"]
    assert [_, %{"task" => "yes", "items" => [%{"checked" => true}]}] = stored(slug)
  end

  # Two items with the same words, one without `checked`; words that are plain text
  # all count as the same.
  test "a checklist shown as one `<kept>` line is pushed back, and edited beside, as it is" do
    for items <- [
          [%{"text" => "Milk"}, %{"text" => "Milk", "checked" => false, "note" => "two litres"}],
          [%{"content" => "Milk"}, %{"content" => "Call Kari", "checked" => false}],
          [%{"content" => []}, %{"content" => [], "checked" => false, "note" => "later"}]
        ] do
      kept = list(items ++ [item("Done", true)], true)
      slug = paper!([p("p1", "Before."), kept])
      {bpml, _, _} = pulled = pull(slug)
      assert bpml =~ ~s(<kept id="c")
      assert json_response(sync(slug, bpml, pulled), 200)["unchanged"]
      assert json_response(sync(slug, swap(bpml, "Before.", "After."), pulled), 200)["ok"]
      assert stored(slug) == [p("p1", "After."), kept]
    end
  end

  test "blocks sent as JSON are not text: any `task` is taken as before" do
    slug = paper!([p("p1", "Before.")])
    block = list([item("One", true)], "yes")
    assert json_response(op(slug, %{"op" => "append-block", "block" => block}), 200)["ok"]
    assert stored(slug, "c") == block
  end
end
