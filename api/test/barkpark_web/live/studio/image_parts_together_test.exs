defmodule BarkparkWeb.Studio.ImagePartsTogetherTest do
  @moduledoc """
  A and B each change their own part of one image at the same time. The page
  posts the image as one value, so the later save wrote the earlier one's
  words back to the old ones, and nobody was told.

  Both orders are tried: B's save not yet heard by A's tab, and B's save
  drawn by A's tab while A's post was on its way.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.Content
  alias Barkpark.Content.Broadcast

  @moduletag :studio_live

  setup %{conn: conn} do
    c = setup_doc(conn)
    {:ok, schema} = Content.get_schema(c.type, "production")

    cover = %{
      "name" => "cover",
      "title" => "Cover",
      "type" => "image",
      "fields" => [
        %{"name" => "alt", "title" => "Alt text", "type" => "string"},
        %{"name" => "caption", "title" => "Caption", "type" => "text"}
      ]
    }

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => c.type,
          "title" => "Images",
          "visibility" => "public",
          "fields" => schema.fields ++ [cover]
        },
        "production"
      )

    store(c, image(%{"alt" => "alt0", "caption" => "cap0"}))
    c
  end

  defp image(parts, ref \\ "image-old"),
    do:
      Map.merge(
        %{"_type" => "image", "asset" => %{"_ref" => ref, "_type" => "reference"}},
        parts
      )

  defp store(c, cover) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => "drafts." <> c.id,
          "title" => doc.title,
          "content" => Map.put(doc.content, "cover", cover)
        },
        "production"
      )
  end

  # B's save, its broadcast held back: A's tab has not heard of it.
  defp store_unheard(c, cover) do
    Broadcast.claim_deferred_queue()
    {:ok, _} = Barkpark.Repo.transaction(fn -> store(c, cover) end)
  end

  defp heard(view) do
    Broadcast.flush_deferred_broadcasts()
    _ = render(view)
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

  # A change of the picker on `page`, which shows `parts` over what it drew.
  defp post_image(view, page, parts, target \\ "cover", doc \\ %{}) do
    cover = page.cover |> Map.merge(parts) |> Jason.encode!()

    params = %{
      "_target" => ["doc[#{target}]"],
      "doc" => Map.merge(%{"title" => "T0", "cover" => cover}, doc),
      "_bp_drawn" => %{"cover" => page.drawn},
      "_bp_drawn_at" => %{"cover" => page.at}
    }

    view |> element("#editor-form") |> render_change(params)
  end

  defp cover(c), do: stored(c)["cover"]
  defp texts(c), do: Map.take(cover(c), ["alt", "caption"])
  defp told(view), do: :sys.get_state(view.pid).socket.assigns.flash["info"] || ""

  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: B's caption is not heard yet when A saves the alt text: both stand", c do
      a = tab(c, @surface)
      page = page(a)
      store_unheard(c, image(%{"alt" => "alt0", "caption" => "capB"}))

      post_image(a, page, %{"alt" => "altA"})
      assert texts(c) == %{"alt" => "altA", "caption" => "capB"}

      # A writes on, on the page drawn before B's save.
      post_image(a, page, %{"alt" => "altA2"})
      assert texts(c) == %{"alt" => "altA2", "caption" => "capB"}

      # And so does a change of another field, which carries the image along.
      post_image(a, page, %{"alt" => "altA2"}, "title", %{"title" => "T1"})
      assert texts(c) == %{"alt" => "altA2", "caption" => "capB"}

      heard(a)
      assert eventually(fn -> page(a).cover["caption"] == "capB" end)
      assert page(a).cover["alt"] == "altA2"
      assert told(a) == ""
    end

    test "#{surface}: B's caption is drawn while A's alt text is on its way: both stand", c do
      a = tab(c, @surface)
      page = page(a)
      store(c, image(%{"alt" => "alt0", "caption" => "capB"}))
      assert eventually(fn -> page(a).cover["caption"] == "capB" end)

      post_image(a, page, %{"alt" => "altA"})
      assert texts(c) == %{"alt" => "altA", "caption" => "capB"}
    end

    test "#{surface}: each saves a language of the alt text: both stand", c do
      store(c, image(%{"alt" => %{"nob" => "n0", "eng" => "e0"}}))
      a = tab(c, @surface)
      page = page(a)
      store(c, image(%{"alt" => %{"nob" => "n0", "eng" => "eB"}}))
      assert eventually(fn -> page(a).cover["alt"]["eng"] == "eB" end)

      post_image(a, page, %{"alt" => %{"nob" => "nA", "eng" => "e0"}})
      assert cover(c)["alt"] == %{"nob" => "nA", "eng" => "eB"}
    end

    test "#{surface}: both save the alt text: the last one stands, and B is told", c do
      a = tab(c, @surface)
      b = tab(c, @surface)
      page = page(a)

      post_image(b, page(b), %{"alt" => "altB"})
      assert eventually(fn -> page(a).cover["alt"] == "altB" end)

      post_image(a, page, %{"alt" => "altA"})
      assert texts(c) == %{"alt" => "altA", "caption" => "cap0"}
      assert eventually(fn -> told(b) =~ "altB" end)
      assert told(a) == ""
    end

    test "#{surface}: A changes B's alt text after seeing it: nobody is told", c do
      a = tab(c, @surface)
      b = tab(c, @surface)

      post_image(b, page(b), %{"alt" => "altB"})
      assert eventually(fn -> page(a).cover["alt"] == "altB" end)

      post_image(a, page(a), %{"alt" => "altA"})
      assert eventually(fn -> page(b).cover["alt"] == "altA" end)
      assert told(a) == "" and told(b) == ""
    end

    test "#{surface}: B chose another picture: A's words are not put on it, and A is told", c do
      a = tab(c, @surface)
      page = page(a)
      new = image(%{"alt" => "new words"}, "image-new")
      store_unheard(c, new)

      post_image(a, page, %{"alt" => "altA"})
      assert cover(c)["asset"]["_ref"] == "image-new"
      assert cover(c)["alt"] == "new words"
      assert told(a) =~ "altA"
      heard(a)
    end

    test "#{surface}: A saves alone: written as posted, the picker is left as it is", c do
      a = tab(c, @surface)
      page = page(a)

      for alt <- ["altA", "altA2", "alt0", ""] do
        post_image(a, page, %{"alt" => alt, "caption" => "capA"})
        assert texts(c) == %{"alt" => alt, "caption" => "capA"}
      end

      assert page(a).at == page.at
      assert told(a) == ""
    end
  end
end
