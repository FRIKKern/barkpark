defmodule BarkparkWeb.Studio.NestedTicksStoredTest do
  @moduledoc """
  A tick set in a checkbox list is stored wherever the list is drawn: at the top,
  in an object, in a row, and in a row that lies in an object or in another row.

  The post is the drawn form's own inputs with the one box changed, decoded as the
  socket decodes it, so the name is the one the page gave the box. As a browser
  sends it, it has a second name for each box nobody has been in (`_unused_`,
  LiveView's `prependFormDataKey`).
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

      change(page, ["b"], [])
      assert get_in(stored(c), path) == ["a", "b"]

      change(page, [], [])
      assert get_in(stored(c), path) == ["a", "b"]

      change(page, [], ["a"])
      assert get_in(stored(c), path) == ["b"]

      change(page, [], ["b"])
      assert get_in(stored(c), path) == []
    end
  end

  # The page was drawn, and then somebody else took the list's object or its rows
  # away, or emptied the rows and put in a new one the page has no news of. Its next
  # change of the title, or a Save with it, says nothing of the list: no box in it
  # was used.
  for {where, around} <- [
        {"a row in an object", [:object, :rows]},
        {"a row in a row", [:rows, :rows]}
      ],
      theirs <- [:all_gone, :rows_gone, :another_row],
      how <- [:change, :save],
      # Not asked: a Save over an outer list of rows that is gone altogether
      # stores an empty object, as it did before.
      {around, theirs, how} != {[:rows, :rows], :all_gone, :save},
      view <- [:desk, :classic],
      writes <- [false, true] do
    @around around
    @theirs theirs
    @how how
    @view view
    @writes writes

    test "#{view}, canonical writes #{writes}: #{where}, somebody else left #{theirs}, #{how}" do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)
      {field, value, path} = nested(@around, Map.put(@choices, "name", "ticks"), ["a"])
      # Every row has a key, as the Studio gives it.
      c = document(field, keyed(value, "one"))
      page = open(c, @view)
      old = post(page, [], [], "Title typed")

      # The rows around the list, and the object they are in.
      rows = Enum.drop(path, -2)
      was = stored(c)

      left =
        case @theirs do
          :all_gone -> %{}
          :rows_gone -> was |> pop_in(rows) |> elem(1)
          :another_row -> put_in(was, rows, [%{"_key" => "two", "ticks" => ["b"]}])
        end

      save(c, if(@theirs == :another_row, do: put_in(was, rows, []), else: left))
      render(page)
      if @theirs == :another_row, do: unheard(c, left)

      # The Save button names no field.
      if @how == :change,
        do: EditorPost.change(page, old),
        else: EditorPost.submit(page, Map.delete(old, "_target"))

      {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
      assert doc.title == "Title typed"
      assert doc.content == left
    end
  end

  defp keyed(rows, key) when is_list(rows),
    do: Enum.map(rows, &if(is_map(&1), do: &1 |> keyed(key) |> Map.put("_key", key), else: &1))

  defp keyed(%{} = map, key), do: Map.new(map, fn {name, value} -> {name, keyed(value, key)} end)
  defp keyed(value, _key), do: value

  # A save the page is not told of before its post arrives.
  defp unheard(c, content) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)

    doc
    |> Ecto.Changeset.change(content: content, rev: Ecto.UUID.generate())
    |> Barkpark.Repo.update!()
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
    save(%{type: type, id: id}, %{field["name"] => value})

    raw = "ticks-" <> Ecto.UUID.generate()
    workspace_id = Barkpark.TenancyFixtures.default_workspace_id!()
    {:ok, _} = Auth.create_token(raw, "ticks", @dataset, ~w(read write), workspace_id)
    %{type: type, id: id, token: raw}
  end

  defp save(c, content) do
    attrs = %{"doc_id" => "drafts." <> c.id, "title" => "T", "content" => content}
    {:ok, _} = Content.upsert_document(c.type, attrs, @dataset, source: :api)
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

  defp change(page, on, off), do: EditorPost.change(page, post(page, on, off, "T"))

  # The form as the browser posts it with these boxes ticked and unticked. With
  # none, the title is the input changed, and every box is posted as it stands.
  defp post(page, on, off, title) do
    form = page |> render() |> LazyHTML.from_document() |> LazyHTML.query("#editor-form")

    inputs =
      for input <- LazyHTML.query(form, "input[name]"),
          attr(input, "disabled") == nil,
          do: {attr(input, "name"), attr(input, "type") || "text", input}

    boxes = for {name, "checkbox", _input} <- inputs, uniq: true, do: name
    changed = if on == [] and off == [], do: "doc[title]", else: hd(boxes)
    hidden = for({name, "hidden", _} <- inputs, do: name) -- boxes

    pairs =
      for {name, type, input} <- inputs,
          value = if(name == "doc[title]", do: title, else: attr(input, "value") || ""),
          type != "checkbox" or value in on or
            (attr(input, "checked") != nil and value not in off),
          pair <- [{unused(name), ""}, {name, value}],
          elem(pair, 0) == name or (name != changed and name not in hidden),
          do: pair

    Map.put(decoded(pairs), "_target", target(decoded([{changed, "x"}])))
  end

  # LiveView's `prependFormDataKey(key, "_unused_")`.
  defp unused(name) do
    {base, list} =
      if String.ends_with?(name, "[]"),
        do: {String.replace_suffix(name, "[]", ""), "[]"},
        else: {name, ""}

    Regex.replace(~r/([^\[\]]+)(\]?$)/, base, "_unused_\\1\\2") <> list
  end

  defp decoded(pairs), do: pairs |> URI.encode_query() |> Plug.Conn.Query.decode()

  defp target(%{} = posted) do
    [{key, inner}] = Map.to_list(posted)
    [key | target(inner)]
  end

  defp target(_value), do: []

  defp attr(el, name), do: el |> LazyHTML.attribute(name) |> List.first()
end
