defmodule BarkparkWeb.Studio.DeskSearchEnterBrowserTest do
  @moduledoc """
  Enter in the desk's search, in Chrome: it opens the document that is
  highlighted. Pressed while the hits for one more letter are on their way, it
  opens no other document that has come to stand in the highlighted one's place.
  """
  use BarkparkWeb.ConnCase, async: false

  import BarkparkWeb.StudioPage

  alias Barkpark.Content

  @dataset "production"

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @moduletag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  @moduletag timeout: 120_000, ownership_timeout: 120_000

  @harbour "Quiet harbour"
  @ink "Quill and ink"
  @wool "Quilt of wool"

  @tag :studio_browser
  test "Enter opens the highlighted document, also when new hits are on their way" do
    type = "deskenter_#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Search and Enter",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    for {name, title} <- [{"harbour", @harbour}, {"ink", @ink}, {"wool", @wool}] do
      attrs = %{"doc_id" => "drafts.#{type}-#{name}", "title" => title, "content" => %{}}
      {:ok, _} = Content.upsert_document(type, attrs, @dataset, source: :api)
    end

    browser = start("desk_search_enter_browser.mjs")
    act(browser, "open", %{path: scoped_studio("/d/#{@dataset}/studio/_desk/#{type}")})

    found = act(browser, "search", %{text: "qui", titles: [@harbour, @ink, @wool]})
    assert %{"searching" => true, "lit" => [@harbour]} = found
    assert %{"lit" => [@ink]} = act(browser, "press", %{key: "ArrowDown"})

    # "quil" is not in the first title: the wool now stands where the ink stood.
    %{"atEnter" => at_enter, "after" => later} =
      act(browser, "enterBeforeTheNewHits", %{letter: "l"})

    assert %{"hits" => [@harbour, @ink, @wool], "lit" => [@ink]} = at_enter

    assert Map.take(later, ~w(at opened searching hits lit)) ==
             %{
               "at" => found["at"],
               "opened" => nil,
               "searching" => true,
               "hits" => [@ink, @wool],
               "lit" => [@ink]
             }

    assert %{"lit" => [@wool]} = act(browser, "press", %{key: "ArrowDown"})
    opened = act(browser, "enter", %{title: @wool})
    assert %{"opened" => @wool, "searching" => false} = opened
    assert String.ends_with?(opened["at"], "#{type};#{type}-wool")

    leave(browser)
  end
end
