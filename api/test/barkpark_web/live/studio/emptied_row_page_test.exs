defmodule BarkparkWeb.Studio.EmptiedRowPageTest do
  @moduledoc """
  O2-CORE-EMPTIED-IN-LISTS-01: a row emptied in a list inside an object or a row
  is stored as emptied and stays so, as in a list of the document's own. In the
  desk and the classic view, with `:canonical_shape_writes` off and on. The
  whole document is compared, and each post is the page's own form with one
  input changed.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, Tenancy}
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live
  @dataset "production"

  # `{type, two rows}`. A number, a date or an address emptied is "", as a text.
  @types [
    {"string", ["a", "b"]},
    {"text", ["a", "b"]},
    {"url", ["https://a.example", "https://b.example"]},
    {"email", ["a@a.example", "b@b.example"]},
    {"number", [1, 2]},
    {"date", ["2026-01-01", "2026-01-02"]},
    {"datetime", ["2026-01-01T10:00:00Z", "2026-01-02T10:00:00Z"]}
  ]

  @lists [
    {"doc[TYPE_list]", &__MODULE__.own/1},
    {"doc[box].TYPE_list", &__MODULE__.box/1},
    {"doc[rows][1].TYPE_list", &__MODULE__.row/1}
  ]

  def own(name), do: [name]
  def box(name), do: ["box", name]
  def row(name), do: ["rows", Access.at(1), name]

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "emptied_#{n}"
    field = fn name, decl -> Map.merge(decl, %{"name" => name, "title" => name}) end

    lists =
      for {of, _rows} <- @types,
          do: field.("#{of}_list", %{"type" => "arrayOf", "of" => %{"type" => of}})

    object = %{"type" => "composite", "fields" => [field.("name", %{"type" => "string"}) | lists]}

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Emptied",
          "visibility" => "public",
          "fields" =>
            [field.("title", %{"type" => "string"}), field.("box", object)] ++
              [field.("rows", %{"type" => "arrayOf", "of" => object}) | lists]
        },
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "emptied-" <> Ecto.UUID.generate()
    workspace_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "emptied", @dataset, ~w(read write admin), workspace_id)
    before = Application.get_env(:barkpark, :canonical_shape_writes)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, before) end)

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     root: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio",
     type: type}
  end

  for view <- [:desk, :classic], on? <- [false, true] do
    test "#{view}, canonical writes #{on?}: emptied, and still so after the next edit", c do
      Application.put_env(:barkpark, :canonical_shape_writes, unquote(on?))
      id = "#{c.type}-doc"
      lists = Map.new(@types, fn {of, rows} -> {"#{of}_list", rows} end)
      object = Map.put(lists, "name", "Name")
      rows = for key <- ["x", "y"], do: Map.put(object, "_key", key)
      content = Map.merge(lists, %{"box" => object, "rows" => rows})
      attrs = %{"doc_id" => "drafts." <> id, "title" => "Here", "content" => content}
      {:ok, _} = Content.upsert_document(c.type, attrs, @dataset, source: :api)
      page = open(c, unquote(view), id)

      want =
        for {of, _rows} <- @types, {name, path} <- @lists, reduce: content do
          want ->
            name = String.replace(name, "TYPE", of)
            want = put_in(want, path.("#{of}_list") ++ [Access.at(0)], "")
            change(page, "#{name}[0]", "")
            assert stored(c, id) == want, "#{name}[0] emptied"
            want
        end

      want = put_in(want, ["box", "name"], "Another name")
      change(page, "doc[box].name", "Another name")
      assert stored(c, id) == want, "a text beside the lists"

      # A move takes the empty row along, and a row written on is only that row.
      EditorPost.press(page, "array_op", %{
        "action" => "move_down",
        "path" => "doc[box].string_list",
        "index" => "0"
      })

      change(page, "doc[box].string_list[0]", "again")
      assert stored(c, id) == put_in(want, ["box", "string_list"], ["again", ""])
    end
  end

  defp stored(c, id) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, id, @dataset)
    doc.content
  end

  defp open(c, view, id) do
    path = if view == :desk, do: "_desk/#{c.type};#{id}", else: "#{c.type}/#{id}"
    # The classic view gives lists of one name in two places the same ids.
    {:ok, page, _html} = live(c.conn, "#{c.root}/#{path}", on_error: :warn)
    render_async(page, 5_000)

    assert Enum.any?(1..300, fn _ ->
             has_element?(page, "#editor-form") or (Process.sleep(10) && false)
           end)

    page
  end

  defp change(page, name, value) do
    post = Plug.Conn.Query.decode(URI.encode_query([{name, value}]))
    page |> form("#editor-form") |> render_change(Map.put(post, "_target", target(name)))
    render_async(page, 5_000)
  end

  # As LiveView hands it on (`Channel.decode_merge_target/1`).
  defp target(name), do: name |> Plug.Conn.Query.decode() |> steps()
  defp steps(%{} = map), do: with([{key, rest}] <- Map.to_list(map), do: [key | steps(rest)])
  defp steps(_value), do: []
end
