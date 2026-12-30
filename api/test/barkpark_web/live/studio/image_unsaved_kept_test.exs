defmodule BarkparkWeb.Studio.ImageUnsavedKept.Refuse do
  @moduledoc false
  # A before_save hook that refuses any write whose cover holds "mine".
  def lifecycle_hooks, do: %{before_save: [&__MODULE__.halt/1]}

  def halt(%{doc: doc}) do
    if inspect((Map.get(doc, "content") || %{})["cover"]) =~ "mine",
      do: {:halt, "refused by the test"},
      else: :ok
  end

  def halt(_), do: :ok
end

defmodule BarkparkWeb.Studio.ImageUnsavedKeptTest do
  @moduledoc """
  A's words for an image, or A's new picture, were not saved: the store
  refused them, and the form keeps them. Then the picker is drawn again from
  the form, by another editor's save or by a change of tab. The next post
  carries A's words as the page drew them, and they were read as untouched:
  the stored image took their place, and the page said "Saved".

  Or the store refused them as they rode along with another field's save,
  which landed without them. They were taken for saved, and the next post read
  them as untouched too, or as words for a picture another editor replaced.

  Every post carries the whole form, as the browser's does.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.Content
  alias Barkpark.Content.Broadcast
  alias Barkpark.PluginEnv
  alias BarkparkWeb.Studio.ImageUnsavedKept.Refuse
  alias BarkparkWeb.Studio.StudioLive.RefusedSave

  @moduletag :studio_live

  setup %{conn: conn} do
    c = setup_doc(conn)

    field = fn name, title, type, group ->
      %{"name" => name, "title" => title, "type" => type, "group" => group}
    end

    words = [
      %{"name" => "alt", "title" => "Alt text", "type" => "string"},
      %{"name" => "caption", "title" => "Caption", "type" => "string"}
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => c.type,
          "title" => "Images",
          "visibility" => "public",
          "groups" => [
            %{"name" => "main", "title" => "Main"},
            %{"name" => "more", "title" => "More"}
          ],
          "fields" => [
            field.("title", "Title", "string", "main"),
            field.("label", "Label", "string", "main"),
            Map.put(field.("cover", "Cover", "image", "main"), "fields", words),
            field.("side", "Side", "image", "more")
          ]
        },
        "production"
      )

    store(c, %{
      "label" => "l0",
      "cover" => image("image-old", "alt0", "cap0"),
      "side" => image("image-side", "", "")
    })

    prior = PluginEnv.capture()
    PluginEnv.put!([Refuse])
    on_exit(fn -> PluginEnv.restore(prior) end)
    Map.put(c, :prior, prior)
  end

  # The store takes A's words from now on.
  defp accepted(c), do: PluginEnv.restore(c.prior)

  defp image(ref, alt, caption) do
    asset = %{"_ref" => ref, "_type" => "reference"}
    %{"_type" => "image", "asset" => asset, "alt" => alt, "caption" => caption}
  end

  # What A did to the image, refused by the hook.
  defp mine(:words), do: image("image-old", "mine", "cap0")
  defp mine(:picture), do: image("image-mine", "altA", "capA")

  defp store(c, content) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => content},
        "production"
      )
  end

  # Another editor's save of `changes`, over what is stored.
  defp saves(c, changes), do: store(c, Map.merge(stored(c), changes))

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

  # What `page` posts, with `cover` in its picker.
  defp posted(page, cover, label) do
    %{
      "doc" => %{"title" => "T0", "label" => label, "cover" => Jason.encode!(cover)},
      "_bp_drawn" => %{"cover" => page.drawn},
      "_bp_drawn_at" => %{"cover" => page.at}
    }
  end

  # A change of the image itself.
  defp change(view, page, cover) do
    params = Map.put(posted(page, cover, form(view)["label"]), "_target", ["doc[cover]"])
    view |> element("#editor-form") |> render_change(params)
  end

  # The next save, with `cover` in the picker drawn on `page`: the Save button,
  # or a word typed in another field.
  defp next(view, page, cover, :save, _label) do
    params = posted(page, cover, form(view)["label"])
    view |> element("#editor-form") |> render_submit(params)
  end

  defp next(view, page, cover, :another_field, label) do
    params = Map.put(posted(page, cover, label), "_target", ["doc[label]"])
    view |> element("#editor-form") |> render_change(params)
  end

  # And with the image as the page shows it now.
  defp next(view, how, label) do
    page = page(view)
    next(view, page, page.cover, how, label)
  end

  # A's tab, where the store refused what A did and the form keeps it.
  defp refused(c, surface, what) do
    a = tab(c, surface)
    change(a, page(a), mine(what))
    assert parts(stored(c)["cover"]) == {"image-old", "alt0", "cap0"}
    assert not_saved(a) == ["cover"]
    a
  end

  # The picker drawn again from the form, which still holds what A did.
  defp drawn_again(a, c, :another_save, what) do
    at = page(a).at
    saves(c, %{"side" => image("image-side-2", "", "")})
    assert eventually(fn -> page(a).at != at end)
    assert_drawn(a, what)
  end

  defp drawn_again(a, _c, :tabs, what) do
    render_click(a, "select-group", %{"group" => "more"})
    refute render(a) =~ ~s(name="doc[cover]")
    render_click(a, "select-group", %{"group" => "main"})
    assert_drawn(a, what)
  end

  defp assert_drawn(a, what) do
    assert page(a).cover == mine(what)
    assert Jason.decode!(page(a).drawn) == mine(what)
  end

  defp parts(cover), do: {cover["asset"]["_ref"], cover["alt"], cover["caption"]}
  defp kept(c), do: parts(stored(c)["cover"])

  defp in_form(view) do
    case form(view)["cover"] do
      %{} = cover -> parts(cover)
      json -> json |> Jason.decode!() |> parts()
    end
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns
  defp not_saved(view), do: RefusedSave.keys(assigns(view))

  for surface <- [:desk, :studio],
      what <- [:words, :picture],
      how <- [:another_save, :tabs],
      next <- [:save, :another_field] do
    @surface surface
    @what what
    @how how
    @next next

    test "#{surface}: refused #{what}, drawn again by #{how}, then #{next}: A's are kept", c do
      did = parts(mine(@what))
      a = refused(c, @surface, @what)
      drawn_again(a, c, @how, @what)

      # Still refused: held in the form as not saved, never the stored image.
      next(a, @next, "l1")
      assert in_form(a) == did
      assert parts(page(a).cover) == did
      assert not_saved(a) == ["cover"]
      assert kept(c) == {"image-old", "alt0", "cap0"}

      # No longer refused: the next save writes them.
      accepted(c)
      next(a, @next, "l2")
      assert kept(c) == did
      assert in_form(a) == did
      assert not_saved(a) == []
    end
  end

  for surface <- [:desk, :studio],
      how <- [:another_save, :tabs],
      next <- [:save, :another_field] do
    @surface surface
    @how how
    @next next

    test "#{surface}: refused picture, B's new one, drawn again by #{how}, then #{next}", c do
      a = refused(c, @surface, :picture)
      saves(c, %{"cover" => image("image-new", "altB", "capB")})
      assert eventually(fn -> assigns(a).doc_conflict == true end)

      # A's is the last one saved.
      drawn_again(a, c, @how, :picture)
      accepted(c)
      next(a, @next, "l1")
      assert kept(c) == parts(mine(:picture))
    end
  end

  for surface <- [:desk, :studio], next <- [:save, :another_field] do
    @surface surface
    @next next

    test "#{surface}: refused words, a caption of B's A has not heard of, then #{next}", c do
      a = refused(c, @surface, :words)
      page = page(a)

      Broadcast.claim_deferred_queue()
      theirs = %{"cover" => image("image-old", "alt0", "capB")}
      {:ok, _} = Barkpark.Repo.transaction(fn -> saves(c, theirs) end)

      accepted(c)
      next(a, page, mine(:words), @next, "l1")
      Broadcast.flush_deferred_broadcasts()

      # Both stand, and A's page and form hold both: the next press in a list
      # posts the whole form.
      both = {"image-old", "mine", "capB"}
      assert kept(c) == both
      assert parts(page(a).cover) == both
      assert in_form(a) == both
    end
  end

  for surface <- [:desk, :studio], what <- [:words, :picture], next <- [:save, :another_field] do
    @surface surface
    @what what
    @next next

    test "#{surface}: #{what} refused in the label's save, then #{next}: A's are kept", c do
      did = mine(@what)
      a = tab(c, @surface)
      page = page(a)

      # The label is saved alone. The picker still shows what A did.
      next(a, page, did, :another_field, "l1")
      assert stored(c)["label"] == "l1"
      assert kept(c) == {"image-old", "alt0", "cap0"}

      # Still refused: the picker is not drawn over with the stored image.
      next(a, page, did, @next, "l2")
      assert kept(c) == {"image-old", "alt0", "cap0"}
      assert page(a).at == page.at

      # No longer refused: the next save writes them.
      accepted(c)
      next(a, page, did, @next, "l3")
      assert kept(c) == parts(did)
    end
  end

  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: a picture refused in the label's save, then put right: it is saved", c do
      a = tab(c, @surface)
      page = page(a)
      next(a, page, mine(:picture), :another_field, "l1")
      assert kept(c) == {"image-old", "alt0", "cap0"}

      accepted(c)
      change(a, page, image("image-mine", "put right", "capA"))
      assert kept(c) == {"image-mine", "put right", "capA"}
      assert (assigns(a).flash["info"] || "") == ""
    end
  end
end
