defmodule BarkparkWeb.Studio.EditorDayLifeProbeTest do
  use BarkparkWeb.ConnCase, async: false
  import BarkparkWeb.EditorDay
  import Phoenix.LiveViewTest
  alias Barkpark.Content
  alias BarkparkWeb.{EditorPost, PublishReviewTestHelpers}

  defp obs(v, name, x), do: IO.puts("OBS #{v} #{name}: #{if is_binary(x), do: x, else: inspect(x, limit: :infinity, printable_limit: 2000)}")

  defp step(v, name, fun) do
    fun.()
  rescue
    e -> obs(v, name, "CRASH " <> (e |> Exception.message() |> String.slice(0, 400) |> String.replace("\n", " ")))
  catch
    k, e -> obs(v, name, "EXIT " <> String.slice(inspect({k, e}), 0, 400))
  end

  defp fields do
    [
      %{"name" => "title", "type" => "string"},
      %{"name" => "intro", "type" => "text"},
      %{"name" => "lang", "type" => "string"},
      %{"name" => "body", "type" => "text"},
      %{"name" => "on", "type" => "boolean"},
      %{"name" => "rows", "type" => "arrayOf", "of" => %{"type" => "composite", "fields" => [%{"name" => "a", "type" => "string"}, %{"name" => "b", "type" => "string"}]}},
      %{"name" => "words", "type" => "arrayOf", "of" => %{"type" => "string"}}
    ]
  end

  defp content,
    do: %{
      "intro" => "Intro",
      "body" => "Body",
      "lang" => "nb",
      "on" => true,
      "rows" => [%{"_key" => "1", "a" => "one", "extra" => %{"x" => 1}}, %{"_key" => "2", "a" => "two"}],
      "words" => ["x", "y"],
      "unknown" => %{"deep" => [1, 2.5, nil, %{"k" => "v"}]}
    }

  defp status(c), do: for(id <- ["drafts." <> c.id, c.id], do: match?({:ok, _}, Content.get_document(id, c.type, dataset())))
  defp flash(c), do: c.page |> render() |> LazyHTML.from_document() |> LazyHTML.query("[role=alert], [data-toast], .flash") |> LazyHTML.text() |> String.replace(~r/\s+/, " ") |> String.slice(0, 300)
  defp publish(c), do: PublishReviewTestHelpers.publish(c.page)

  for v <- [:desk, :classic] do
    @v v
    test "#{v}: the day" do
      v = @v
      c = day(fields(), content()) |> open(v)

      step(v, "publish", fn ->
        was = doc(c)
        publish(c)
        obs(v, "publish", {status(c), diff(was.content, stored(c)), doc(c).title})
        edit(c, "doc[intro]", "Intro after publish")
        obs(v, "edit after publish", {status(c), diff(was.content, stored(c))})
        {:ok, pub} = Content.get_document(c.id, c.type, dataset())
        obs(v, "published untouched", diff(was.content, pub.content))
        publish(c)
        obs(v, "republish", {status(c), diff(was.content, stored(c))})
      end)

      step(v, "unpublish", fn ->
        was = stored(c)
        EditorPost.press(c.page, "unpublish")
        if v == :desk, do: EditorPost.press(c.page, "confirm-unpublish")
        obs(v, "unpublish", {status(c), diff(was, stored(c))})
      end)

      step(v, "unpublish with a draft too", fn ->
        c = day(fields(), content()) |> open(v)
        publish(c)
        edit(c, "doc[intro]", "Newer")
        was = stored(c)
        EditorPost.press(c.page, "unpublish")
        if v == :desk, do: EditorPost.press(c.page, "confirm-unpublish")
        obs(v, "unpublish with a draft too", {status(c), diff(was, stored(c)), flash(c)})
      end)

      step(v, "discard", fn ->
        c = day(fields(), content()) |> open(v)
        publish(c)
        was = stored(c)
        edit(c, "doc[intro]", "Newer")
        EditorPost.press(c.page, "discard-draft")
        EditorPost.press(c.page, "confirm-discard")
        obs(v, "discard", {status(c), diff(was, stored(c)), flash(c)})
      end)

      step(v, "duplicate", fn ->
        c = day(fields(), content(), schema: %{"initial_values" => %{"lang" => "nb", "on" => true, "intro" => "Write here"}}) |> open(v)
        edit(c, "doc[lang]", "")
        edit(c, "doc[intro]", "")
        was = stored(c)
        before = MapSet.new(Content.list_documents(c.type, dataset(), []), & &1.doc_id)
        EditorPost.press(c.page, "duplicate-doc")
        copies = Content.list_documents(c.type, dataset(), perspective: :raw) |> Enum.reject(&(&1.doc_id in before or String.ends_with?(&1.doc_id, c.id)))
        for d <- copies, do: obs(v, "duplicate with cleared initial values", {d.doc_id, d.title, diff(was, d.content)})
      end)

      step(v, "duplicate of another's save", fn ->
        c = day(fields(), content())
        a = open(c, v)
        b = open(c, v)
        edit(a, "doc[body]", "A's body")
        edit(b, "doc[intro]", "B's new intro")
        render(a.page)
        obs(v, "A's page shows B's words", render(a.page) =~ "B&#39;s new intro")
        was = stored(a)
        before = MapSet.new(Content.list_documents(c.type, dataset(), perspective: :raw), & &1.doc_id)
        EditorPost.press(a.page, "duplicate-doc")
        copies = Content.list_documents(c.type, dataset(), perspective: :raw) |> Enum.reject(&(&1.doc_id in before))
        for d <- copies, do: obs(v, "duplicate after B's save", {d.title, diff(was, d.content)})
      end)

      step(v, "two people", fn ->
        c = day(fields(), content())
        a = open(c, v)
        b = open(c, v)
        # B's page is stale: A's words landed and B posts the page it had
        post_b = posted(b, "doc[intro]")
        edit(a, "doc[rows][0].a", "one by A")
        edit(a, "doc[body]", "Body by A")
        b.page |> form("#editor-form") |> render_change(deep_merge(post_b, decoded("doc[intro]", "Intro by B")))
        obs(v, "two people", diff(content(), stored(a)))
        row(a, "remove_row", "rows", 0)
        edit(b, "doc[intro]", "Intro by B 2")
        obs(v, "A removed row, B types", diff(content(), stored(a)))
        row(a, "add_row", "words", 0)
        obs(v, "words after add", stored(a)["words"])
        edit(b, "doc[words][0]", "x by B")
        obs(v, "B edits first word", stored(a)["words"])
      end)

      step(v, "history", fn ->
        c = day(fields(), content()) |> open(v)
        first = stored(c)
        edit(c, "doc[intro]", "")
        edit(c, "doc[words][0]", "changed")
        edit(c, "doc[lang]", "en")
        revs = Content.list_revisions(c.id, c.type, dataset(), limit: 50)
        oldest = List.last(revs)
        obs(v, "revs", Enum.map(revs, &{&1.action, &1.content["intro"], &1.content["lang"]}))
        render_click(c.page, "show-history", %{})
        EditorPost.press(c.page, "ask-restore-revision", %{"id" => oldest.id})
        EditorPost.press(c.page, "confirm-restore-revision", %{"id" => oldest.id, "if_rev" => doc(c).rev})
        obs(v, "restore from history", {diff(first, stored(c)), flash(c)})
        edit(c, "doc[title]", "After restore")
        obs(v, "typing after restore", {diff(first, stored(c)), doc(c).title})
      end)
    end
  end
end
