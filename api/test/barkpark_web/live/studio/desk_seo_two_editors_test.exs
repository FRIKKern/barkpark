defmodule BarkparkWeb.Studio.DeskSeoTwoEditorsTest do
  @moduledoc """
  WP2 (task-e7e5aa7938cd5581), the shape of the TanStack Studio's J14
  (barkpark-studio e2e/journeys/forms.spec.ts:11) on the desk: a document
  with field groups, Content the default; two editors on the Meta tab; the
  `seo` object there starts collapsed. A types the meta title while B types
  the meta description. Each post carries the other subfield as its own page
  drew it, the value from before the other's save. Both values survive, and
  each page ends up showing both.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"
  @pane "[data-pane-editing]"
  @form "#{@pane} #editor-form"

  @groups [
    %{"name" => "content", "title" => "Content", "default" => true},
    %{"name" => "meta", "title" => "Meta"}
  ]

  @fields [
    %{"name" => "title", "title" => "Title", "type" => "string", "group" => "content"},
    %{"name" => "publishedAt", "title" => "Published at", "type" => "date", "group" => "meta"},
    %{
      "name" => "seo",
      "title" => "SEO",
      "type" => "composite",
      "group" => "meta",
      "options" => %{"collapsible" => true, "collapsed" => true},
      "fields" => [
        %{"name" => "metaTitle", "title" => "Meta title", "type" => "string"},
        %{"name" => "metaDescription", "title" => "Meta description", "type" => "string"}
      ]
    }
  ]

  @seo0 %{"metaTitle" => "Fixture title", "metaDescription" => "Fixture SEO."}

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "desk-seo-two-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "desk-seo-two", @dataset, ~w(read write admin), ws_id)
    type = "seo_two_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "SEO two #{n}",
          "visibility" => "public",
          "groups" => @groups,
          "fields" => @fields
        },
        @dataset
      )

    id = "seo-two-#{n}"
    content = %{"publishedAt" => "2026-01-02", "seo" => @seo0}

    {:ok, _} =
      Content.create_document(
        type,
        %{"doc_id" => id, "title" => "Post", "content" => content},
        @dataset
      )

    path = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk/#{type};#{id}"

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     type: type,
     id: id,
     path: path}
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  # The desk on Meta: Content is the default tab, so Meta's fields are not drawn until it is picked.
  defp on_meta(c) do
    {:ok, view, _html} = live(c.conn, c.path)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, @form) end)
    assert has_element?(view, ~s(#{@pane} #bp-group-tab-content[aria-selected="true"]))
    assert has_element?(view, ~s(#{@form} [id="title"]))
    refute has_element?(view, ~s(#{@form} [id="publishedAt"]))

    view |> element("#{@pane} #bp-group-tab-meta") |> render_click()
    assert has_element?(view, ~s(#{@pane} #bp-group-tab-meta[aria-selected="true"]))
    refute has_element?(view, ~s(#{@form} [id="title"]))
    view
  end

  # What a post from the Meta tab carries: Meta's inputs, the seo subfields under their dotted
  # names, `target` the one that changed.
  defp posts(view, target, seo) do
    view
    |> element(@form)
    |> render_change(%{
      "_target" => [target],
      "doc" => %{"publishedAt" => "2026-01-02"},
      "doc[seo].metaTitle" => seo["metaTitle"],
      "doc[seo].metaDescription" => seo["metaDescription"]
    })
  end

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    doc.content
  end

  @both %{"metaTitle" => "Better SEO title", "metaDescription" => "Better description"}

  test "the seo object on Meta starts collapsed, its inputs still in the form", c do
    view = on_meta(c)
    seo = ~s(#{@form} fieldset.bp-field-composite[data-field-name="seo"])

    assert has_element?(
             view,
             ~s(#{seo} > legend > button.object-toggle[aria-expanded="false"]),
             "SEO"
           )

    assert has_element?(view, ~s(#{seo} [id="seo.metaTitle"][value="Fixture title"]))
    assert has_element?(view, ~s(#{seo} [id="seo.metaDescription"][value="Fixture SEO."]))
  end

  # Each post carries the other subfield as its page drew it: the fixture value. `:unheard`:
  # both posts leave before either page took the other's save in. `:heard`: the second page
  # had already drawn the first one's save when its post, built before that, arrived.
  for order <- [:a_first, :b_first], heard <- [:unheard, :heard] do
    @order order
    @heard heard

    test "#{order}, #{heard}: A's meta title and B's meta description, each posted over the other's old value, both survive",
         c do
      a = on_meta(c)
      b = on_meta(c)
      title = {a, "metaTitle"}
      description = {b, "metaDescription"}

      [{first, k1}, {second, k2}] =
        if @order == :a_first, do: [title, description], else: [description, title]

      posts(first, "doc[seo].#{k1}", Map.put(@seo0, k1, @both[k1]))

      if @heard == :heard do
        assert eventually(fn -> stored(c)["seo"][k1] == @both[k1] end)
        assert eventually(fn -> assigns(second).editor_form["seo"][k1] == @both[k1] end)
      end

      posts(second, "doc[seo].#{k2}", Map.put(@seo0, k2, @both[k2]))

      assert eventually(fn -> stored(c)["seo"] == @both end),
             "stored seo: #{inspect(stored(c)["seo"])}"

      assert stored(c)["publishedAt"] == "2026-01-02"

      for view <- [a, b] do
        assert eventually(fn -> assigns(view).editor_form["seo"] == @both end),
               "a page's seo: #{inspect(assigns(view).editor_form["seo"])}"
      end
    end
  end
end
