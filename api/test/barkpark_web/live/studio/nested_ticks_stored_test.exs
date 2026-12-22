defmodule BarkparkWeb.Studio.NestedTicksStoredTest do
  @moduledoc """
  A tick set in a checkbox list is stored wherever the list is drawn: at the top,
  in an object, in a row, and in a row that lies in an object or in another row.

  The post is the drawn form's own inputs with the one tick added, decoded as the
  socket decodes it, so the name is the one the page gave the box.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content}
  alias BarkparkWeb.EditorPost

  @dataset "production"

  @choices %{"type" => "arrayOf", "of" => %{"type" => "select", "options" => ["a", "b"]}}
  @words %{
    "type" => "arrayOf",
    "of" => %{"type" => "string"},
    "options" => %{"list" => ["a", "b"]}
  }

  # The lists and objects around the checkbox list, outermost first.
  @places [
    {"at the top", []},
    {"in an object", [:object]},
    {"in an object in an object", [:object, :object]},
    {"in a row", [:rows]},
    {"in a row in an object", [:object, :rows]},
    {"in an object in a row", [:rows, :object]},
    {"in a row in a row", [:rows, :rows]}
  ]

  setup do
    was = Application.get_env(:barkpark, :canonical_shape_writes)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, was) end)
  end

  for {kind, list} <- [choices: @choices, words: @words],
      {where, around} <- @places,
      view <- [:desk, :classic],
      writes <- [false, true] do
    @list list
    @around around
    @view view
    @writes writes

    test "#{view}, canonical writes #{writes}: #{kind} #{where}" do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)
      {field, value, path} = nested(@around, Map.put(@list, "name", "ticks"), ["a"])
      c = document(field, value)
      page = open(c, @view)

      tick(page, "b")
      assert get_in(stored(c), path) == ["a", "b"]

      tick(page, nil)
      assert get_in(stored(c), path) == ["a", "b"]
    end
  end

  # {the outermost field, its value, the path to the ticks}
  defp nested(around, list, ticks) do
    around
    |> Enum.reverse()
    |> Enum.reduce({list, ticks, []}, fn
      :object, {field, value, path} ->
        name = field["name"]
        object = %{"name" => "in_" <> name, "type" => "composite", "fields" => [field]}
        {object, %{name => value}, [name | path]}

      :rows, {field, value, path} ->
        name = field["name"]
        row = %{"type" => "composite", "fields" => [field]}

        {%{"name" => "of_" <> name, "type" => "arrayOf", "of" => row}, [%{name => value}],
         [Access.at(0), name | path]}
    end)
    |> then(fn {field, value, path} -> {field, value, [field["name"] | path]} end)
  end

  defp document(field, value) do
    type = "ticks#{System.unique_integer([:positive])}"
    fields = [%{"name" => "title", "type" => "string"}, field]
    schema = %{"name" => type, "title" => "Ticks", "visibility" => "public", "fields" => fields}
    {:ok, _} = Content.upsert_schema(schema, @dataset)

    id = type <> "-1"
    attrs = %{"doc_id" => "drafts." <> id, "title" => "T", "content" => %{field["name"] => value}}
    {:ok, _} = Content.upsert_document(type, attrs, @dataset, source: :api)

    raw = "ticks-" <> Ecto.UUID.generate()
    workspace_id = Barkpark.TenancyFixtures.default_workspace_id!()
    {:ok, _} = Auth.create_token(raw, "ticks", @dataset, ~w(read write), workspace_id)
    %{type: type, id: id, token: raw}
  end

  defp open(c, view) do
    path = if view == :desk, do: "_desk/#{c.type};#{c.id}", else: "#{c.type}/#{c.id}"
    conn = Plug.Test.init_test_session(scoped_conn(), %{"api_token" => c.token})

    {:ok, page, _html} =
      live(conn, scoped_studio("/d/#{@dataset}/studio/#{path}"), on_error: :warn)

    page
  end

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    doc.content
  end

  # The form as the browser posts it when the box of `value` was ticked (nil:
  # the title was changed, and every box is posted as it stands).
  defp tick(page, value) do
    form = page |> render() |> LazyHTML.from_document() |> LazyHTML.query("#editor-form")

    pairs =
      for input <- LazyHTML.query(form, "input[name]"),
          attr(input, "disabled") == nil,
          attr(input, "type") != "checkbox" or attr(input, "checked") != nil or
            (value != nil and attr(input, "value") == value),
          do: {attr(input, "name"), attr(input, "value") || ""}

    changed =
      if value,
        do: Enum.find_value(pairs, fn {name, v} -> v == value && name end),
        else: "doc[title]"

    post = decoded(pairs)

    EditorPost.change(page, Map.put(post, "_target", target(decoded([{changed, "x"}]))))
  end

  defp decoded(pairs), do: pairs |> URI.encode_query() |> Plug.Conn.Query.decode()

  defp target(%{} = posted) do
    [{key, inner}] = Map.to_list(posted)
    [key | target(inner)]
  end

  defp target(_value), do: []

  defp attr(el, name), do: el |> LazyHTML.attribute(name) |> List.first()
end
