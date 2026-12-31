defmodule BarkparkWeb.Studio.ImageNeverOlderTest do
  @moduledoc """
  B's save of an image is on A's page, while A's own row is still the one from
  before it. A's save read the image against that row, and put the older image
  on the page and in the form. A press in a list posts the whole form, so the
  next one wrote the older image over B's, and nobody was told.

  And A's words for a picture B replaced: a Save said "Saved" in place of the
  message that they were left out.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.Content
  alias Barkpark.Content.Broadcast
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live

  setup %{conn: conn} do
    c = setup_doc(conn)
    string = fn name, title -> %{"name" => name, "title" => title, "type" => "string"} end

    row = %{
      "type" => "composite",
      "name" => "row",
      "title" => "Row",
      "fields" => [string.("note", "Note")]
    }

    fields = [
      string.("title", "Title"),
      string.("label", "Label"),
      %{
        "name" => "cover",
        "title" => "Cover",
        "type" => "image",
        "fields" => [string.("alt", "Alt text"), string.("caption", "Caption")]
      },
      %{"name" => "rows", "title" => "Rows", "type" => "arrayOf", "of" => row}
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Images", "visibility" => "public", "fields" => fields},
        "production"
      )

    store(c, image("image-old", %{"alt" => "alt0", "caption" => "cap0"}))
    c
  end

  defp image(ref, words) do
    asset = %{"_ref" => ref, "_type" => "reference"}
    Map.merge(%{"_type" => "image", "asset" => asset}, words)
  end

  defp store(c, cover, label \\ "l0") do
    content = %{
      "cover" => cover,
      "label" => label,
      "rows" => [%{"_type" => "row", "_key" => "r1", "note" => "n1"}]
    }

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => content},
        "production"
      )
  end

  defp tab(c, surface) do
    path =
      if surface == :desk,
        do: "#{c.root}/_desk/#{c.type};#{c.id}",
        else: "#{c.root}/#{c.type}/#{c.id}"

    {:ok, view, _html} = live(c.conn, path)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  # The image the page shows, and the marks its picker posts with it.
  defp page(view) do
    html = render(view)

    value = fn name ->
      [v] =
        Regex.run(~r/<input[^>]*name="#{Regex.escape(name)}"[^>]*value="([^"]*)"/, html,
          capture: :all_but_first
        )

      v |> String.replace("&quot;", ~s(")) |> String.replace("&amp;", "&")
    end

    %{
      cover: Jason.decode!(value.("doc[cover]")),
      drawn: value.("_bp_drawn[cover]"),
      at: value.("_bp_drawn_at[cover]")
    }
  end

  # What `page` posts, with `parts` changed in the image.
  defp posted(page, title, parts) do
    cover = page.cover |> Map.merge(parts) |> Jason.encode!()

    %{
      "doc" => %{"title" => title, "cover" => cover},
      "_bp_drawn" => %{"cover" => page.drawn},
      "_bp_drawn_at" => %{"cover" => page.at}
    }
  end

  # One post after a change in `field`, with the image as the page shows it.
  defp change(view, field, title) do
    params = view |> page() |> posted(title, %{}) |> Map.put("_target", ["doc[#{field}]"])
    view |> element("#editor-form") |> render_change(params)
  end

  # The Save button, or Enter in a field.
  defp save(view, page, parts) do
    params = posted(page, "T0", parts)
    view |> element("#editor-form") |> render_submit(params)
  end

  defp add_row(view) do
    EditorPost.press(view, "array_op", %{
      "action" => "add_row",
      "field" => "rows",
      "path" => "doc[rows]",
      "member" => "row"
    })
  end

  defp parts(cover), do: {cover["asset"]["_ref"], cover["alt"], cover["caption"]}
  defp shown(view), do: parts(page(view).cover)
  defp kept(c), do: parts(stored(c)["cover"])
  defp told(view), do: :sys.get_state(view.pid).socket.assigns.flash["info"] || ""

  @saves [
    {"another picture", {"image-new", "altB", "capB"}},
    {"another caption", {"image-old", "alt0", "capB"}}
  ]

  for surface <- [:desk, :studio], {what, theirs} <- @saves do
    @surface surface
    @theirs theirs

    test "#{surface}: B saves #{what}, A changes nothing, A adds two rows: B's stands", c do
      {ref, alt, caption} = @theirs
      a = tab(c, @surface)

      # 1. B saves, and A's page shows it.
      store(c, image(ref, %{"alt" => alt, "caption" => caption}))
      assert eventually(fn -> shown(a) == @theirs end)

      # 2. A types a letter in the title and takes it away.
      change(a, "title", "T0")
      drawn = shown(a)

      # 3 and 4. Each press in the list posts the whole form.
      add_row(a)
      add_row(a)

      assert length(stored(c)["rows"]) == 3
      assert kept(c) == @theirs
      assert drawn == @theirs
    end

    for {does, title} <- [{"changes nothing", "T0"}, {"changes the title", "T0x"}] do
      @title title

      # More saves of B's than the rows a page is remembered by (`PostBases`).
      test "#{surface}: B saves #{what}, then much more, A's post #{does}: B's stands", c do
        {ref, alt, caption} = @theirs
        theirs = image(ref, %{"alt" => alt, "caption" => caption})
        a = tab(c, @surface)
        store(c, theirs)
        assert eventually(fn -> shown(a) == @theirs end)

        # A types a letter in the image's own words and takes it away.
        change(a, "cover", "T0")

        for n <- 1..17, do: store(c, theirs, "l#{n}")
        assert eventually(fn -> form(a)["label"] == "l17" end)

        change(a, "title", @title)
        drawn = shown(a)
        add_row(a)
        add_row(a)

        assert length(stored(c)["rows"]) == 3
        assert kept(c) == @theirs
        assert drawn == @theirs
      end
    end
  end

  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: A saves words for a picture B replaced: A is told, not \"Saved\"", c do
      a = tab(c, @surface)
      page = page(a)
      theirs = image("image-new", %{"alt" => "altB"})

      # B's save, its broadcast held back: A's tab has not heard of it.
      Broadcast.claim_deferred_queue()
      {:ok, _} = Barkpark.Repo.transaction(fn -> store(c, theirs) end)

      save(a, page, %{"alt" => "altA"})
      assert kept(c) == {"image-new", "altB", nil}
      assert told(a) =~ "altA"

      Broadcast.flush_deferred_broadcasts()
      _ = render(a)

      # The next Save leaves nothing out, and says so.
      save(a, page(a), %{"alt" => "altA2"})
      assert kept(c) == {"image-new", "altA2", nil}
      assert told(a) == "Saved"
    end
  end
end
