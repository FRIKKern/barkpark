defmodule BarkparkWeb.RichTextRemoval do
  @moduledoc """
  Fixtures and posts for the tests of a block removed from a rich text
  (task-b053fb1c828b5f2c): one value in every kind of field, a page of it,
  and the posts that page sends.
  """

  import ExUnit.Assertions
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.Content
  alias Barkpark.Content.PortableText
  alias BarkparkWeb.PageSeen

  @endpoint BarkparkWeb.Endpoint

  # Field kind => {its input's name, its path in the content}.
  @places %{
    plain: {"doc[text]", ["text"]},
    declared: {"doc[pt]", ["pt"]},
    legacy_body: {"doc[body]", ["body"]},
    object: {"doc[meta].rt", ["meta", "rt"]},
    object_row: {"doc[meta].rows[0].rt", ["meta", "rows", 0, "rt"]},
    row: {"doc[items][0].rt", ["items", 0, "rt"]}
  }

  def places, do: @places
  def name(place), do: elem(@places[place], 0)
  def path(place), do: elem(@places[place], 1)

  @doc "`ObjectRichText.setup_doc/1`, its schema with a field of every kind."
  def setup_places(conn) do
    c = setup_doc(conn)
    {:ok, schema} = Content.get_schema(c.type, "production")
    rt = %{"name" => "rt", "title" => "rt", "type" => "richText"}

    extra = [
      %{"name" => "note", "title" => "Note", "type" => "string"},
      %{"name" => "text", "title" => "Text", "type" => "richText"},
      %{"name" => "pt", "title" => "Pt", "type" => "richText", "format" => "portableText"},
      %{
        "name" => "items",
        "title" => "Items",
        "type" => "arrayOf",
        "of" => [%{"type" => "composite", "name" => "item", "title" => "Item", "fields" => [rt]}]
      }
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => c.type,
          "title" => "O",
          "visibility" => "public",
          "fields" => schema.fields ++ extra
        },
        "production"
      )

    c
  end

  def pic(key),
    do: %{"_type" => "pic", "_key" => key, "caption" => "Pic #{key}", "crop" => %{"x" => 0.5}}

  def put_content(c, value) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => "drafts." <> c.id,
          "title" => "T0",
          "content" => %{
            "note" => "n0",
            "text" => value,
            "pt" => value,
            "body" => value,
            "meta" => %{
              "label" => "l0",
              "rt" => value,
              "rows" => [%{"_type" => "row", "_key" => "r1", "rt" => value}]
            },
            "items" => [%{"_type" => "item", "_key" => "i1", "rt" => value}]
          }
        },
        "production"
      )
  end

  @doc "B's save, straight to the store, as another editor's or the API's."
  def b_saves(c, fun) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => doc.doc_id, "title" => doc.title, "content" => fun.(doc.content)},
        "production"
      )
  end

  def at(content, path),
    do: Enum.reduce(path, content, &if(is_integer(&1), do: Enum.at(&2, &1), else: &2[&1]))

  def put_at(content, [key], v) when is_integer(key), do: List.replace_at(content, key, v)
  def put_at(content, [key], v), do: Map.put(content, key, v)

  def put_at(content, [key | rest], v) when is_integer(key),
    do: List.update_at(content, key, &put_at(&1, rest, v))

  def put_at(content, [key | rest], v), do: Map.update!(content, key, &put_at(&1, rest, v))

  def value(c, place), do: c |> stored() |> at(path(place))
  def keys(value), do: Enum.map(value, & &1["_key"])
  def html(blocks), do: PortableText.to_html(blocks)

  def page_url(c, :desk), do: "#{c.root}/_desk/#{c.type};#{c.id}"
  def page_url(c, :studio), do: "#{c.root}/#{c.type}/#{c.id}"

  def tab(c, surface), do: connect_page(get(c.conn, page_url(c, surface)))

  @doc "The page's live connection, made from the page `get/2` already drew."
  def connect_page(drawn) do
    {:ok, view, _} = live(drawn)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  @doc """
  One change of the field at `place`, as the page posts it: `html`, and
  `fields` beside it (the numbers and digests a page reports).
  """
  def post_text(view, how, place, html, fields \\ %{}) do
    name = name(place)
    seen = view |> PageSeen.seen() |> Map.put("v", 2) |> Jason.encode!()

    params =
      case Regex.run(~r/\Adoc\[(\w+)\]\z/, name) do
        [_, key] -> %{"doc" => %{"title" => "T0", key => html}}
        nil -> %{"doc" => %{"title" => "T0"}, name => html}
      end
      |> Map.put("_bp_seen", seen)
      |> Map.merge(fields)

    form = element(view, "#editor-form")

    case how do
      "autosave" -> render_change(form, Map.put(params, "_target", [name]))
      "save" -> render_submit(form, params)
    end
  end

  @doc """
  What bp-rich-text-editor posts once the person changed its text: `html`
  behind the editor's mark. `out` is the blocks the person took out, `back`
  those the browser's undo put back; `editor` names the drawn editor.
  """
  def marked(html, out, back \\ [], editor \\ "e1") do
    mark =
      Jason.encode!(%{
        "ed" => editor,
        "out" => Map.new(out, &{&1["_key"], "#{&1["_type"]} #{&1["caption"]}"}),
        "back" => Enum.map(back, & &1["_key"])
      })

    ~s(<i data-pt-out="#{String.replace(mark, "\"", "&quot;")}"></i>) <> html
  end
end
