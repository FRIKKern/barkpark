defmodule BarkparkWeb.Studio.FolderShareLinkBrowserTest do
  @moduledoc """
  The share link of a folder in the media library, in Chrome: asked for in one
  folder and answered after another is opened, it is shown in the folder it is
  for and in no other. It is stored on that folder, and it opens that folder.
  """
  use BarkparkWeb.ConnCase, async: false

  import BarkparkWeb.StudioPage

  alias Barkpark.{Content, TenancyFixtures}
  alias Barkpark.Media.Storage.Collections

  @dataset "production"

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @moduletag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  @moduletag timeout: 120_000, ownership_timeout: 120_000

  @tag :studio_browser
  test "a link asked for in one folder is not shown in the next one" do
    {workspace, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: workspace.id, project_id: project.id]
    {:ok, harbour} = Collections.create_folder("Harbour", @dataset, scope)
    {:ok, market} = Collections.create_folder("Market", @dataset, scope)

    browser = start("folder_share_link_browser.mjs", ~w(read write publish))
    act(browser, "open", %{path: scoped_studio("/d/#{@dataset}/studio/media")})

    assert %{"link" => nil} = open_folder(browser, "Harbour")

    assert act(browser, "shareAndGoTo", %{folder: "Market"}) ==
             %{"status" => 200, "folder" => "Market", "link" => nil}

    assert %{"link" => link} = open_folder(browser, "Harbour")
    assert is_binary(link), "Harbour does not show the link that was made for it"
    assert %{"enabled" => true, "token" => token} = share_link(harbour, scope)
    assert link |> String.split("/") |> List.last() == token
    assert share_link(market, scope) in [nil, %{}]

    assert act(browser, "follow", %{link: link}) == %{"status" => 200, "folder" => "Harbour"}

    leave(browser)
  end

  defp open_folder(browser, name), do: act(browser, "folder", %{folder: name})

  defp share_link(folder, scope) do
    id = Content.published_id(folder.doc_id)
    {:ok, doc} = Content.get_document(id, "mediaCollection", @dataset, scope)
    (doc.content || %{})["shareLink"]
  end
end
