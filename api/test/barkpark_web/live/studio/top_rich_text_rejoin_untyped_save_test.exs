defmodule BarkparkWeb.Studio.TopRichTextRejoinUntypedSaveTest do
  @moduledoc """
  task-07fd5760c3512580 (F6b, #29340 review): two top-level rich texts.
  A's page dropped its socket; B saved body2 while A was away. A's page
  rejoins and A types in body only: body2 is held under the banner, its
  view the page's old draw. A presses Save again without touching body2.
  That Save wrote A's old draw over B's body2 and ended the hold with no
  banner. A Save that still draws what the page last took from the store
  now keeps B's body2 and ends the hold; one that carries A's words writes
  them, as before.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.Content
  alias BarkparkWeb.Studio.StudioLive.Handlers.TextConfirmed

  @moduletag :studio_live

  setup %{conn: conn} do
    c = setup_doc(conn)
    {:ok, schema} = Content.get_schema(c.type, "production")

    fields =
      Enum.map(schema.fields, fn
        %{"name" => "body"} = f -> Map.put(f, "format", "portableText")
        f -> f
      end) ++
        [
          %{
            "name" => "body2",
            "title" => "body2",
            "type" => "richText",
            "format" => "portableText"
          }
        ]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => c.type,
          "title" => "Object rich text",
          "visibility" => "public",
          "fields" => fields
        },
        "production"
      )

    put2(c, "one", "two")
    c
  end

  defp put2(c, b1, b2) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")

    content =
      doc.content |> Map.put("body", [block("b1", b1)]) |> Map.put("body2", [block("c1", b2)])

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => doc.title, "content" => content},
        "production"
      )
  end

  defp bodies(c), do: {words(stored(c)["body"]), words(stored(c)["body2"])}
  defp held(a), do: Map.keys(:sys.get_state(a.pid).socket.assigns[:editor_rt_held] || %{})

  defp open_tab(c, surface) do
    path =
      case surface do
        :desk -> "#{c.root}/_desk/#{c.type};#{c.id}"
        :studio -> "#{c.root}/#{c.type}/#{c.id}"
      end

    {:ok, view, _html} = live(c.conn, path)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  defp drawn_seen(view) do
    [_, value] = Regex.run(~r/name="_bp_seen"[^>]*value="([^"]*)"/, render(view))
    value |> String.replace("&quot;", ~s(")) |> Jason.decode!() |> Map.put("v", 2)
  end

  # The digests the page takes from what the server pushed it.
  defp took(view, seen) do
    %{proxy: {ref, _topic, _}} = view

    receive do
      {^ref, {:push_event, "bp:form-confirmed", %{oks: oks}}} ->
        took(view, Map.update(seen, "ok", oks, &Map.merge(&1, oks)))
    after
      200 -> seen
    end
  end

  # LiveViewTest always joins with `_mounts: 0`: the rejoin is the state
  # `TextConfirmed.loaded/1` gives a socket that mounted as one. The page
  # keeps its `_bp_seen` (phx-update="ignore"); what the new mount pushed
  # a fresh page is dropped, as a rejoin pushes none.
  defp away_and_back(c, surface) do
    a = open_tab(c, surface)
    seen = took(a, drawn_seen(a))
    GenServer.stop(a.pid, :normal)
    put2(c, "one", "two B")
    a2 = open_tab(c, surface)
    _ = took(a2, %{})

    :sys.replace_state(a2.pid, fn state ->
      update_in(
        state.socket.assigns,
        &Map.put(&1, :editor_rt_rejoin, MapSet.new(["doc[body]", "doc[body2]"]))
      )
    end)

    {a2, seen}
  end

  defp post(view, how, b1, b2, seen) do
    p = %{
      "doc" => %{"title" => "T0", "body" => "<p>#{b1}</p>", "body2" => "<p>#{b2}</p>"},
      "_bp_seen" => Jason.encode!(seen)
    }

    f = element(view, "#editor-form")

    if how == :auto,
      do: render_change(f, Map.put(p, "_target", ["doc[body]"])),
      else: render_submit(f, p)
  end

  for surface <- [:desk, :studio], how <- [:auto, :save] do
    test "#{surface}, first post #{how}: a second Save over the hold, body2 untouched, keeps B's body2",
         c do
      {a, seen} = away_and_back(c, unquote(surface))
      post(a, unquote(how), "one A", "two", seen)
      assert bodies(c) == {["one A"], ["two B"]}
      assert held(a) == ["doc[body2]"]

      seen = took(a, seen)
      post(a, :save, "one A", "two", seen)
      assert bodies(c) == {["one A"], ["two B"]}, "B's body2 lost: #{inspect(bodies(c))}"
      assert held(a) == []
      assert words(Content.PortableText.from_html(form(a)["body2"] || "", [])) == ["two B"]
    end

    test "#{surface}, first post #{how}: A typed in body2 while away; a second Save writes it",
         c do
      {a, seen} = away_and_back(c, unquote(surface))
      post(a, unquote(how), "one A", "two A", seen)
      assert held(a) == ["doc[body2]"]

      post(a, :save, "one A", "two A", took(a, seen))
      assert bodies(c) == {["one A"], ["two A"]}
      assert held(a) == []
    end
  end

  # The store once held A's words: "two A" is a revision before "two"
  # (#29392 review, ABA). The digest the page reports at the Save is the
  # held view's, not the one it reported when the hold began, so the post
  # is not read against that revision: A's words are written.
  for surface <- [:desk, :studio], aba <- [false, true] do
    @aba aba

    test "#{surface}#{if aba, do: " ABA (Z1h)", else: ""}: a Save whose page took the digest of A's held words writes them",
         c do
      if @aba, do: put2(c, "one", "two A") && put2(c, "one", "two")
      {a, seen} = away_and_back(c, unquote(surface))
      post(a, :auto, "one A", "two A", seen)
      assert held(a) == ["doc[body2]"]

      # A redraw of the held view sends the page its digest: A's unsaved
      # words, not a value the store held.
      seen =
        Map.update!(seen, "ok", &Map.put(&1, "doc[body2]", TextConfirmed.digest("<p>two A</p>")))

      post(a, :save, "one A", "two A", seen)
      assert bodies(c) == {["one A"], ["two A"]}
    end
  end

  defp title!(c, t) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => t, "content" => doc.content},
        "production"
      )
  end

  # B saves the title during the hold, so the page is pushed the held
  # view's digest (#29392 review, Z5). A's words are written, ABA or not;
  # when A typed nothing in body2, B's body2 stands.
  for surface <- [:desk, :studio], how <- [:auto, :save], aba <- [false, true] do
    @aba aba

    test "#{surface}, first post #{how}#{if aba, do: " ABA", else: ""}: Z5 B saves the title during the hold; A's words in body2 are written",
         c do
      if @aba, do: put2(c, "one", "two A") && put2(c, "one", "two")
      {a, seen} = away_and_back(c, unquote(surface))
      post(a, unquote(how), "one A", "two A", seen)
      seen = took(a, seen)
      title!(c, "T B")
      assert eventually(fn -> form(a)["title"] == "T B" end)
      seen = took(a, seen)

      post(a, :save, "one A", "two A", seen)
      assert bodies(c) == {["one A"], ["two A"]}, "A's words lost: #{inspect(bodies(c))}"
    end
  end

  for surface <- [:desk, :studio], how <- [:auto, :save] do
    test "#{surface}, first post #{how}: Z5 B saves the title during the hold; body2 untouched keeps B's",
         c do
      {a, seen} = away_and_back(c, unquote(surface))
      post(a, unquote(how), "one A", "two", seen)
      seen = took(a, seen)
      title!(c, "T B")
      assert eventually(fn -> form(a)["title"] == "T B" end)
      seen = took(a, seen)

      post(a, :save, "one A", "two", seen)
      assert bodies(c) == {["one A"], ["two B"]}, "B's body2 lost: #{inspect(bodies(c))}"
    end
  end
end
