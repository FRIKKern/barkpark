defmodule BarkparkWeb.Studio.DeskCodelistListRemoveTest do
  @moduledoc """
  task-3f76d3ec915ffc08: in the desk, Remove on a row of an `arrayOf` tree
  codelist (`doc[codes][0]`) left the code stored. `unset_at/2` only unset a
  key in an object, so a row of a list of codes was written back as it was.
  Remove now drops that row from the list, as TanStack's Studio does; the
  last Remove leaves `[]`.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.Codelists
  alias Barkpark.Tenancy
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    list_id = "onixedit:list-remove-#{n}"

    # Over the 100-entry threshold, so each row draws the tree.
    {:ok, _} =
      Codelists.register("onixedit", list_id, %{
        issue: "1",
        name: "List remove",
        values: [
          %{
            code: "FB",
            translations: [%{language: "eng", label: "Fiction"}],
            children:
              for(
                i <- 1..101,
                do: %{code: "FB#{i}", translations: [%{language: "eng", label: "F#{i}"}]}
              )
          }
        ]
      })

    type = "lr_book_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "List remove",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{
              "name" => "codes",
              "title" => "Codes",
              "type" => "arrayOf",
              "of" => %{"name" => "code", "type" => "codelist", "codelistId" => list_id}
            }
          ]
        },
        @dataset
      )

    id = "lr-#{n}"

    {:ok, _} =
      Content.create_document(
        type,
        %{"doc_id" => id, "title" => "Book", "content" => %{"codes" => ["FB2", "FB3"]}},
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "list-remove-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "list-remove", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    {:ok,
     conn: conn, root: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio", type: type, id: id}
  end

  defp stored_codes(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    (doc.content || %{})["codes"]
  end

  defp remove(idx),
    do: ~s([data-pane-editing] #tree-f-codes-#{idx} [data-test-id="tree-codelist-remove"])

  test "desk: Remove on a code row drops it from the stored list; the last leaves []", c do
    {:ok, view, _} = live(c.conn, "#{c.root}/_desk/#{c.type};#{c.id}")
    render_async(view, 5_000)
    assert has_element?(view, "[data-pane-editing] #editor-form")
    assert stored_codes(c) == ["FB2", "FB3"]

    EditorPost.press_on(view, element(view, remove(0)))
    render(view)
    assert stored_codes(c) == ["FB3"]

    EditorPost.press_on(view, element(view, remove(0)))
    render(view)
    assert stored_codes(c) == []
  end

  # R1 review of #37020: `parse_path/1` reads `-1` as an index, and
  # `List.delete_at/2` would take it as the last row. A negative index
  # names no row, so nothing is removed.
  test "desk: a Remove at a negative index leaves the stored list as it was", c do
    {:ok, view, _} = live(c.conn, "#{c.root}/_desk/#{c.type};#{c.id}")
    render_async(view, 5_000)
    assert has_element?(view, "[data-pane-editing] #editor-form")

    press = %{PostIdentity.key() => PostIdentity.value(@dataset, c.type, c.id)}
    send(view.pid, {:tree_codelist_pick, %{name: "doc[codes][-1]", value: "", press: press}})
    render(view)

    assert stored_codes(c) == ["FB2", "FB3"]
  end
end
