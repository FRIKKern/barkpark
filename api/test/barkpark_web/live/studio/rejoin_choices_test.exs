defmodule BarkparkWeb.Studio.RejoinChoicesTest do
  @moduledoc """
  A switch, a choice, a date and other plain inputs changed while the connection
  was down (`RejoinWords`, task-f52ddf06af07cceb). The page sends one that nobody
  else has changed, alone in its post. Of any other it posts only what the person
  had chosen: nothing is written, and the field says so, never "Saved".

  `rejoin_words_browser_test.exs` has it in Chrome.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.RowRejoinPage, only: [setup_rows: 2, tab: 2, drawn: 1, assigns: 1]

  alias Barkpark.Content
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.RefusedSave

  @moduletag :studio_live
  @content %{
    "kind" => "a",
    "on" => false,
    "day" => "2026-01-01",
    "size" => 1,
    "tags" => ["x", "y"],
    "rows" => [%{"_type" => "row", "_key" => "r1", "on" => false, "note" => "n1"}]
  }

  setup %{conn: conn} do
    c = setup_rows(conn, :list)
    field = &%{"name" => &1, "title" => String.capitalize(&1), "type" => &2}

    row =
      Map.put(field.("row", "composite"), "fields", [
        field.("on", "boolean"),
        field.("note", "string")
      ])

    fields = [
      field.("title", "string"),
      Map.put(field.("kind", "select"), "options", ["a", "b", "c"]),
      field.("on", "boolean"),
      field.("day", "date"),
      field.("size", "number"),
      Map.put(field.("tags", "arrayOf"), "of", %{"type" => "string"}),
      Map.put(field.("rows", "arrayOf"), "of", [row])
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "C", "visibility" => "public", "fields" => fields},
        "production"
      )

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => @content},
        "production"
      )

    c
  end

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    Map.take(doc.content, Map.keys(@content))
  end

  # The page's post of one field: the whole form rides along, with other fields
  # at values it should not write.
  defp posts(view, name, value, mark) do
    # `drawn/1` reads a switch as on.
    rest = %{"doc[on]" => "false", "doc[rows][0].on" => "false"}
    rest = if mark == %{}, do: rest, else: Map.put(rest, "doc[title]", "not mine")

    params =
      view
      |> drawn()
      |> Map.merge(rest)
      |> Map.put(name, value)
      |> URI.encode_query()
      |> Plug.Conn.Query.decode()
      |> Map.merge(mark)
      |> Map.put("_target", target(name))

    EditorPost.hook(view, "autosave", params)
  end

  defp target(name) do
    if name =~ ".", do: [name], else: Regex.scan(~r/\w+/, name) |> List.flatten()
  end

  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: each is stored, alone", c do
      view = tab(c, @surface)

      for {name, value, path, want} <- [
            {"doc[kind]", "b", ["kind"], "b"},
            {"doc[on]", "true", ["on"], true},
            {"doc[day]", "2026-02-02", ["day"], "2026-02-02"},
            {"doc[size]", "2", ["size"], 2},
            {"doc[rows][0].on", "true", ["rows", Access.at(0), "on"], true}
          ] do
        before = stored(c)
        posts(view, name, value, %{"_bp_only" => "1"})
        assert stored(c) == put_in(before, path, want), name
      end

      before = stored(c)
      posts(view, "doc[tags][1]", "z", %{"_bp_only" => "1"})
      assert stored(c) == %{before | "tags" => ["x", "z"]}

      {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
      assert doc.title == "T0"
      assert RefusedSave.status(assigns(view)) == "Saved"
    end

    test "#{surface}: one somebody else changed is not stored, and says so until it is changed",
         c do
      view = tab(c, @surface)
      told = &%{"_bp_told" => Jason.encode!(&1)}
      posts(view, "doc[kind]", "b", told.(%{mine: "Kind b", stored: "Kind a"}))
      posts(view, "doc[rows][0].on", "true", told.(%{}))

      assert stored(c) == @content
      html = render(view)
      assert html =~ "you chose “Kind b”. Somebody else has saved “Kind a” meanwhile"
      assert html =~ "On: changed while the connection was down"
      assert RefusedSave.status(assigns(view)) == "Not saved: Kind, Rows"

      # Another field's save does not write them, and does not say "Saved".
      posts(view, "doc[day]", "2026-02-02", %{})
      assert stored(c) == %{@content | "day" => "2026-02-02"}
      assert RefusedSave.status(assigns(view)) == "Not saved: Kind, Rows"

      posts(view, "doc[kind]", "c", %{})
      assert stored(c)["kind"] == "c"
      assert RefusedSave.status(assigns(view)) == "Not saved: Rows"
    end
  end
end
