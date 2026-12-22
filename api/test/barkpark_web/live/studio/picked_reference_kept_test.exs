defmodule BarkparkWeb.Studio.PickedReferenceKeptTest do
  @moduledoc """
  task-4a756d15b1672d5a, without a browser: the reference picker posts an id,
  and the save writes it into the reference stored there. `_weak`, a row's
  `_key` and a key of the reference's own stay. In the desk and the classic
  view, with `:canonical_shape_writes` on and off: off, a pick in an object or
  a row wrote the bare id over the whole reference.

  `kept_with_a_pick_browser_test.exs` does the same in Chrome, with images.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, Tenancy}

  @moduletag :studio_live
  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "picked_#{n}"
    reference = %{"type" => "reference", "refType" => type}
    field = fn name, decl -> Map.merge(decl, %{"name" => name, "title" => name}) end
    refs = %{"type" => "arrayOf", "of" => reference}

    object = %{
      "type" => "composite",
      "fields" => [field.("ref", reference), field.("refs", refs)]
    }

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Picked",
          "visibility" => "public",
          "fields" => [
            field.("title", %{"type" => "string"}),
            field.("ref", reference),
            field.("refs", refs),
            field.("box", object),
            field.("rows", %{"type" => "arrayOf", "of" => object})
          ]
        },
        @dataset
      )

    for id <- ~w(a b), do: publish!(type, "#{type}-#{id}")

    ref = fn key ->
      stored = %{"_type" => "reference", "_ref" => "#{type}-a", "_weak" => true, "note" => "n"}
      if key, do: Map.put(stored, "_key", key), else: stored
    end

    content = %{
      "ref" => ref.(nil),
      "refs" => [ref.("r1"), ref.("r2")],
      "box" => %{"ref" => ref.(nil), "refs" => [ref.("b1")], "unknown" => "kept"},
      "rows" => [
        %{"_key" => "x", "ref" => ref.(nil), "refs" => []},
        %{"_key" => "y", "ref" => ref.(nil), "refs" => []}
      ]
    }

    id = "#{type}-doc"
    attrs = %{"doc_id" => "drafts." <> id, "title" => "Here", "content" => content}
    {:ok, _} = Content.upsert_document(type, attrs, @dataset, source: :api)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "picked-" <> Ecto.UUID.generate()

    {:ok, _} =
      Auth.create_token(
        raw,
        "picked",
        @dataset,
        ~w(read write admin),
        Tenancy.get_default_workspace().id
      )

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     root: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio",
     type: type,
     id: id,
     a: "#{type}-a",
     b: "#{type}-b"}
  end

  for view <- [:desk, :classic], on? <- [true, false] do
    test "another document is picked: nothing else changes, #{view}, canonical writes #{on?}",
         c do
      before = Application.get_env(:barkpark, :canonical_shape_writes)
      Application.put_env(:barkpark, :canonical_shape_writes, unquote(on?))
      on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, before) end)

      view = open(c, unquote(view))
      want = stored(c)

      want = put_in(want, ["ref", "_ref"], c.b)
      assert post(view, c, ["doc", "ref"], %{"doc" => %{"ref" => c.b}}) == want

      want = put_in(want, ["box", "ref", "_ref"], c.b)
      assert post(view, c, ["doc[box].ref"], %{"doc[box].ref" => c.b}) == want

      want = put_in(want, ["box", "refs", Access.at(0), "_ref"], c.b)
      assert post(view, c, ["doc[box].refs[0]"], %{"doc[box].refs[0]" => c.b}) == want

      row = %{"doc[rows][1]._key" => "y", "doc[rows][1].ref" => c.b}
      want = put_in(want, ["rows", Access.at(1), "ref", "_ref"], c.b)
      assert post(view, c, ["doc[rows][1].ref"], row) == want

      target = ["doc", "refs", "1"]
      want = put_in(want, ["refs", Access.at(1), "_ref"], c.b)
      assert post(view, c, target, %{"doc" => %{"refs" => %{"0" => c.a, "1" => c.b}}}) == want

      # Removed in a row: an empty row, the same row. Then another document.
      empty = %{"_key" => "r2", "_type" => "reference"}
      want = put_in(want, ["refs", Access.at(1)], empty)
      assert post(view, c, target, %{"doc" => %{"refs" => %{"0" => c.a, "1" => ""}}}) == want

      want = put_in(want, ["refs", Access.at(1)], Map.put(empty, "_ref", c.b))
      assert post(view, c, target, %{"doc" => %{"refs" => %{"0" => c.a, "1" => c.b}}}) == want
    end
  end

  defp publish!(type, id) do
    {:ok, _} = Content.create_document(type, %{"doc_id" => id, "title" => id}, @dataset)
    {:ok, _} = Content.publish_document(id, type, @dataset)
  end

  defp open(c, view) do
    path = if view == :desk, do: "_desk/#{c.type};#{c.id}", else: "#{c.type}/#{c.id}"
    {:ok, live, _html} = live(c.conn, "#{c.root}/#{path}")
    render_async(live, 5_000)
    assert Enum.any?(1..300, fn _ -> has_element?(live, "#editor-form") or wait() end)
    live
  end

  defp wait, do: Process.sleep(10) && false

  # The change of one input, as the page posts it, and the document after.
  defp post(view, c, target, params) do
    view
    |> element("#editor-form")
    |> render_change(Map.put(params, "_target", target))

    render_async(view, 5_000)
    stored(c)
  end

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    doc.content
  end
end
