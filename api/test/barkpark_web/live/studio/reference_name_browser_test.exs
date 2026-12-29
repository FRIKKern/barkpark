defmodule BarkparkWeb.Studio.ReferenceNameBrowserTest do
  @moduledoc """
  A reference field in the editor, in Chrome: it is changed to another document
  while the name of the first one is still on its way. When that name comes, the
  field goes on showing the name of the document it points at.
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
  test "a late name of the document before does not replace the one that is picked" do
    target = "refnametarget_#{System.unique_integer([:positive])}"
    type = "refname_#{System.unique_integer([:positive])}"
    {harbour, market, id} = {"#{target}-harbour", "#{target}-market", "#{type}-doc"}

    schema(target, [])

    schema(type, [
      %{"name" => "ref", "title" => "Ref", "type" => "reference", "refType" => target}
    ])

    for {doc, title} <- [{harbour, "Harbour notes"}, {market, "Market notes"}] do
      document(target, doc, title, %{})
      {:ok, _} = Content.publish_document(doc, target, @dataset)
    end

    document(type, id, "Points at notes", %{
      "ref" => %{"_type" => "reference", "_ref" => harbour}
    })

    browser = start("reference_name_browser.mjs")
    path = scoped_studio("/d/#{@dataset}/studio/#{type}/#{id}")
    opening = %{path: path, id: harbour, title: "Harbour notes"}

    # Its name is not in: the field shows the document's id.
    assert act(browser, "openOnASlowLine", opening) == %{"name" => harbour}

    assert %{"name" => "Market notes"} =
             act(browser, "change", %{words: "Market", title: "Market notes"})

    assert comes?(fn -> stored(type, id) == market end)

    assert %{"name" => "Market notes"} = act(browser, "firstAnswerComes")
    assert stored(type, id) == market

    BarkparkWeb.QuietPages.wait()
    assert %{"name" => "Market notes"} = act(browser, "openAgain", %{title: "Market notes"})

    leave(browser)
  end

  defp schema(name, fields) do
    title = %{"name" => "title", "title" => "Title", "type" => "string"}

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => name,
          "title" => name,
          "visibility" => "public",
          "fields" => [title | fields]
        },
        @dataset
      )
  end

  defp document(type, id, title, content) do
    attrs = %{"doc_id" => "drafts." <> id, "title" => title, "content" => content}
    {:ok, _} = Content.upsert_document(type, attrs, @dataset, source: :api)
  end

  # The field stores the id alone or a reference object with it.
  defp stored(type, id) do
    {doc, _, _} = Content.fetch_doc_with_draft(type, id, @dataset)

    case doc.content["ref"] do
      %{"_ref" => ref} -> ref
      ref -> ref
    end
  end
end
