defmodule BarkparkWeb.Studio.CancelledListDragBrowserTest do
  @moduledoc """
  A row dragged to a new place in a list, in Chrome, when the drag is taken away
  before the finger is lifted (the system does so for a call or a gesture of its
  own). The row is back in its place, on the page and in the store. A drag that
  is let go moves the row, so the same drag is known to move something.
  """
  use BarkparkWeb.ConnCase, async: false

  import BarkparkWeb.StudioPage

  alias Barkpark.Content

  @dataset "production"

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @moduletag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  @moduletag timeout: 120_000, ownership_timeout: 120_000

  @tag :studio_browser
  test "a cancelled drag puts the row back, and a finished one moves it" do
    type = "listdrag_#{System.unique_integer([:positive])}"
    id = "#{type}-doc"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "List drag",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "other", "title" => "Other", "type" => "string"},
            %{
              "name" => "rows",
              "title" => "Rows",
              "type" => "arrayOf",
              "ordered" => true,
              "of" => %{
                "type" => "composite",
                "fields" => [%{"name" => "name", "title" => "Name", "type" => "string"}]
              }
            }
          ]
        },
        @dataset
      )

    rows =
      for {key, name} <- [{"a", "Anchor"}, {"b", "Buoy"}, {"c", "Compass"}],
          do: %{"_key" => key, "name" => name}

    attrs = %{
      "doc_id" => "drafts." <> id,
      "title" => "List drag",
      "content" => %{"other" => "before", "rows" => rows}
    }

    {:ok, _} = Content.upsert_document(type, attrs, @dataset, source: :api)

    browser = start("cancelled_list_drag_browser.mjs")
    path = scoped_studio("/d/#{@dataset}/studio/_desk/#{type};#{id}")
    assert %{"rows" => ~w(a b c)} = act(browser, "open", %{path: path})

    # A late update from the server would take the drag away in the middle.
    BarkparkWeb.QuietPages.wait()
    cancelled = act(browser, "drag", %{how: "touchCancel"})
    assert cancelled["during"] == ~w(b c a)

    # A later save stores the whole document: also a move the page asked for.
    act(browser, "write", %{text: "after the cancelled drag"})
    assert comes?(fn -> stored(type, id)["other"] == "after the cancelled drag" end)

    assert %{shown: cancelled["rows"], stored: keys(type, id)} ==
             %{shown: ~w(a b c), stored: ~w(a b c)}

    assert cancelled["pressed"] == "false"

    BarkparkWeb.QuietPages.wait()
    finished = act(browser, "drag", %{how: "touchEnd"})
    assert finished["during"] == ~w(b c a)
    assert comes?(fn -> keys(type, id) == ~w(b c a) end)
    assert %{"rows" => ~w(b c a)} = act(browser, "look")

    leave(browser)
  end

  defp stored(type, id) do
    {doc, _, _} = Content.fetch_doc_with_draft(type, id, @dataset)
    doc.content
  end

  defp keys(type, id), do: Enum.map(stored(type, id)["rows"], & &1["_key"])
end
