defmodule BarkparkWeb.Studio.TopLevelRichTextDrawingTest do
  @moduledoc """
  task-bb19ab06ab1e87b2 without a browser: the post is the HTML the page drew,
  with one word typed in it. `top_level_rich_text_browser_test.exs` does the
  same in Chrome.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.Content

  @moduletag :studio_live

  setup %{conn: conn} do
    c = setup_doc(conn)
    {:ok, schema} = Content.get_schema(c.type, "production")
    text = %{"name" => "text", "title" => "Text", "type" => "richText"}

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => c.type,
          "title" => "O",
          "visibility" => "public",
          "fields" => schema.fields ++ [text]
        },
        "production"
      )

    {:ok, c}
  end

  defp value do
    linked = List.first(link())

    [
      block("k0", "intro"),
      %{"_type" => "pic", "_key" => "p1", "caption" => "Pic", "crop" => %{"x" => 0.5}},
      %{
        linked
        | "children" => [
            %{"_type" => "chip", "_key" => "o1", "label" => "Chip", "ref" => %{"id" => 7}}
            | linked["children"]
          ]
      }
    ]
  end

  defp drawn(view, name) do
    [html] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(~s(bp-rich-text-editor[data-bridge-target="bp-rt-hidden-#{name}"]))
      |> LazyHTML.attribute("value")

    html
  end

  for surface <- [:desk, :studio], how <- ["autosave", "save"], field <- ["text", "body"] do
    @surface surface
    @how how
    @field field

    test "#{surface} #{how}: a word typed in `#{field}` keeps what stands beside it", c do
      {:ok, _} =
        Content.upsert_document(
          c.type,
          %{
            "doc_id" => "drafts." <> c.id,
            "title" => "T0",
            "content" => %{@field => value()}
          },
          "production"
        )

      path =
        if @surface == :desk,
          do: "#{c.root}/_desk/#{c.type};#{c.id}",
          else: "#{c.root}/#{c.type}/#{c.id}"

      {:ok, view, _} = live(c.conn, path)
      render_async(view, 5_000)
      assert eventually(fn -> has_element?(view, "#editor-form") end)

      typed = view |> drawn(@field) |> String.replace("intro", "introtyped")
      params = %{"doc" => %{"title" => "T0", @field => typed}}
      form = element(view, "#editor-form")

      if @how == "autosave",
        do: render_change(form, Map.put(params, "_target", ["doc", @field])),
        else: render_submit(form, params)

      saved = [block("k0", "introtyped") | tl(value())]
      assert stored(c)[@field] == saved

      # An editor drawn again (another tab of the form) shows it all too.
      a = :sys.get_state(view.pid).socket.assigns
      field = Enum.find(a.editor_schema.fields, &(&1["name"] == @field))

      again =
        render_component(&BarkparkWeb.Components.FieldInputs.input/1, %{
          field: field,
          editor_form: a.editor_form,
          stored: a.editor_doc.content[@field]
        })

      [html] =
        again
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("bp-rich-text-editor")
        |> LazyHTML.attribute("value")

      assert html == Barkpark.Content.PortableText.to_html(saved)
    end
  end
end
