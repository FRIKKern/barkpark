defmodule BarkparkWeb.RowRejoinPage do
  @moduledoc """
  A document with keyed rows of one string subfield (`note`), and A's page
  on it, for the row-string rejoin tests (`RowStringRejoinTest`,
  `RowConfirmedDigestTest`): the store, the page's drawn inputs, its join
  params, and a new socket as a rejoin's first patch reads it.
  """

  import ExUnit.Assertions
  import Phoenix.ConnTest, only: [get: 2]
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText, only: [setup_doc: 1, eventually: 1]

  alias Barkpark.Content
  alias BarkparkWeb.Studio.StudioLive.RejoinForm

  @endpoint BarkparkWeb.Endpoint

  @doc """
  The document, its type's `rows` an `arrayOf` the `row` member, given as a
  list of members or as the one member (`shape: :map`, `SchemaDefinition`).
  """
  def setup_rows(conn, shape) do
    c = setup_doc(conn)

    row = %{
      "type" => "composite",
      "name" => "row",
      "title" => "Row",
      "fields" => [%{"name" => "note", "title" => "Note", "type" => "string"}]
    }

    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      %{
        "name" => "rows",
        "title" => "Rows",
        "type" => "arrayOf",
        "of" => if(shape == :map, do: row, else: [row])
      }
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Rows", "visibility" => "public", "fields" => fields},
        "production"
      )

    c
  end

  def row(key, note), do: %{"_type" => "row", "_key" => key, "note" => note}

  @doc "B's write through the store."
  def store(c, rows) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"rows" => rows}},
        "production"
      )
  end

  @doc "The stored rows, as `{_key, note}`."
  def notes(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    Enum.map(doc.content["rows"], &{&1["_key"], &1["note"]})
  end

  def doc_path(c, :desk), do: "#{c.root}/_desk/#{c.type};#{c.id}"
  def doc_path(c, :studio), do: "#{c.root}/#{c.type}/#{c.id}"
  def list_path(c, :desk), do: "#{c.root}/_desk/#{c.type}"
  def list_path(c, :studio), do: "#{c.root}/#{c.type}"

  def tab(c, surface) do
    {:ok, view, _html} = live(c.conn, doc_path(c, surface), on_error: :warn)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  @doc "The editor form's inputs as the page draws them, by name."
  def drawn(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s(#editor-form input[name^="doc["], #editor-form textarea[name^="doc["]))
    |> Map.new(fn node ->
      [name] = LazyHTML.attribute(node, "name")
      {name, List.first(LazyHTML.attribute(node, "value")) || LazyHTML.text(node)}
    end)
  end

  @doc "The connect params a rejoin of `a`'s page sends."
  def join_params(a) do
    form = a |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("#editor-form")
    [doc] = LazyHTML.attribute(form, "phx-value-_bp_doc")
    [gen] = LazyHTML.attribute(form, "data-bp-form-gen")
    %{"_mounts" => 1, "_bp_form" => %{"doc" => doc, "gen" => gen}}
  end

  @doc "A new socket as a rejoin's first patch reads it (`RejoinFormGenTest`)."
  def rejoined(c, surface, params) do
    {:ok, view, _} = live(c.conn, list_path(c, surface), on_error: :warn)

    flags =
      %{editor_rejoined?: true, editor_rejoin_form: RejoinForm.from_params(params)}
      |> Map.merge(if surface == :desk, do: %{desk_rejoin?: true}, else: %{})

    :sys.replace_state(view.pid, fn state ->
      update_in(state.socket.assigns, &Map.merge(&1, flags))
    end)

    render_patch(view, doc_path(c, surface))
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  def assigns(view), do: :sys.get_state(view.pid).socket.assigns

  @doc "Whether a rejoin hold pauses the `rows` field."
  def held?(view), do: assigns(view)[:editor_text_paused] == ["rows"]
end
