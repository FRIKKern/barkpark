defmodule BarkparkWeb.Studio.KeylessOuterNonemptyTest do
  @moduledoc """
  task-7ed8a7083dd04c81 (#29429 work). Keyless sections, each with keyless
  items. B adds a section with an item in front, and A's socket takes it.
  A's page still draws its section at index 0, so its post of that
  section's item rich text names `sections[0].items[0]`: B's item now.
  A's words were merged into B's item with no banner. The outer section's
  drawn value (`_bp_row_drew[]`, #29425) shows the page drew another
  section there: A's words go to the lost banner, B's item is kept.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.Content
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  @moduletag :studio_live

  defp rt, do: %{"name" => "rt", "title" => "rt", "type" => "richText"}

  defp member(name, fields),
    do: %{"type" => "composite", "name" => name, "title" => name, "fields" => fields}

  defp array(name, of), do: %{"name" => name, "title" => name, "type" => "arrayOf", "of" => [of]}

  setup %{conn: conn} do
    c = setup_doc(conn)

    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      array("sections", member("section", [array("items", member("item", [rt()]))]))
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => c.type,
          "title" => "Nested rows",
          "visibility" => "public",
          "fields" => fields
        },
        "production"
      )

    c
  end

  defp it(text), do: %{"_type" => "item", "rt" => [block("k" <> text, text)]}
  defp sec(items), do: %{"_type" => "section", "items" => items}

  defp put_sections(c, sections) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"sections" => sections}},
        "production"
      )
  end

  defp secs_words(content),
    do:
      Enum.map(content["sections"] || [], fn s -> Enum.map(s["items"] || [], &words(&1["rt"])) end)

  defp tab(c, surface) do
    path =
      case surface do
        :desk -> "#{c.root}/_desk/#{c.type};#{c.id}"
        :studio -> "#{c.root}/#{c.type}/#{c.id}"
      end

    {:ok, view, _html} = live(c.conn, path, on_error: :warn)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  # The inputs the editor form draws, with the place counts (`RowAt`) and
  # owner entries, as the page posts them.
  defp draw(view) do
    html = render(view)

    inputs =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(~s(#editor-form input[name^="doc["], #editor-form textarea[name^="doc["]))
      |> Enum.reject(&(LazyHTML.attribute(&1, "type") in [["checkbox"], ["radio"]]))
      |> Map.new(fn node ->
        [name] = LazyHTML.attribute(node, "name")

        value =
          if LazyHTML.tag(node) == ["textarea"],
            do: LazyHTML.text(node),
            else: List.first(LazyHTML.attribute(node, "value")) || ""

        {name, value}
      end)

    scan = fn re ->
      Enum.map(Regex.scan(re, html), fn [_, v] -> String.replace(v, "&quot;", "\"") end)
    end

    {inputs, scan.(~r/name="_bp_rt_owner\[\]" value="([^"]*)"/),
     scan.(~r/name="_bp_row_at\[\]" value="([^"]*)"/),
     scan.(~r/name="_bp_row_drew\[\]" value="([^"]*)"/)}
  end

  @item "doc[sections][0].items[0].rt"

  # A's post of a draw, with A's words in its section's item rich text.
  defp a_posts(a, {inputs, owners, at, drew}, how) do
    %{editor_doc: d, dataset: ds} = :sys.get_state(a.pid).socket.assigns

    params =
      inputs
      |> Map.put(@item, "<p>alpha</p><p>new A</p>")
      |> URI.encode_query()
      |> Plug.Conn.Query.decode()
      |> Map.merge(%{
        "_bp_doc" => PostIdentity.value(ds, d.type, d.doc_id),
        "_target" => [@item],
        "_bp_rt_owner" => owners
      })
      |> then(&if(at == [], do: &1, else: Map.put(&1, "_bp_row_at", at)))
      |> then(&if(drew == [], do: &1, else: Map.put(&1, "_bp_row_drew", drew)))

    EditorPost.hook(a, how, params)
  end

  defp lost(a),
    do:
      for(
        {{:lost, name}, _} <- :sys.get_state(a.pid).socket.assigns[:editor_rt_clash] || %{},
        do: name
      )

  for surface <- [:desk, :studio], how <- ["autosave", "save"] do
    @surface surface
    @how how

    test "#{surface} #{how}: B adds a section with an item in front; A's stale item rich text is not merged into B's",
         c do
      put_sections(c, [sec([it("alpha")])])
      a = tab(c, @surface)
      d = draw(a)
      put_sections(c, [sec([it("beta")]), sec([it("alpha")])])
      assert eventually(fn -> length(form(a)["sections"] || []) == 2 end)

      a_posts(a, d, @how)

      # Before: [["beta", "new A"]], [["alpha"]]: A's words in B's item, no banner.
      assert eventually(fn -> lost(a) == [@item] end),
             "merged with no word: stored #{inspect(secs_words(stored(c)))}"

      assert secs_words(stored(c)) == [[["beta"]], [["alpha"]]]
    end

    test "#{surface} #{how} control: B adds a section with an item after A's; A's item rich text is written",
         c do
      put_sections(c, [sec([it("alpha")])])
      a = tab(c, @surface)
      d = draw(a)
      put_sections(c, [sec([it("alpha")]), sec([it("beta")])])
      assert eventually(fn -> length(form(a)["sections"] || []) == 2 end)

      a_posts(a, d, @how)

      assert eventually(fn -> secs_words(stored(c)) == [[["alpha", "new A"]], [["beta"]]] end),
             "stored #{inspect(secs_words(stored(c)))}"

      assert lost(a) == []
    end
  end
end
