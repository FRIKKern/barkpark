defmodule Barkpark.Content.StrengthenOnPublishSharedLayerTest do
  @moduledoc """
  task-c9ca767af4337bd7 — the shared-layer branch of strengthen-on-publish
  (task-3fa8b7a435a9ed83). A publish scoped `workspace_id: :shared_only`
  strengthens a waiting reference whose target is published in the shared
  layer, and only there: a target published in a workspace does not count,
  and a workspace's publish does not see the shared target.
  """
  use Barkpark.DataCase, async: true

  import Barkpark.TenancyFixtures

  alias Barkpark.Content
  alias Barkpark.Content.{Document, StrengthenOnPublish}
  alias Barkpark.DocumentFixtures

  @ds "production"
  @shared [workspace_id: :shared_only]

  setup do
    ws = create_workspace!()
    proj = create_project!(ws)
    ws_opts = [workspace_id: ws.id, project_id: proj.id]

    DocumentFixtures.insert_shared!("author", "ann", %{"title" => "Ann"}, @ds,
      status: "published"
    )

    DocumentFixtures.insert_shared!("author", "draft-only", %{"title" => "Draft"}, @ds)

    {:ok, _} = create_document_in!(ws, proj, "author", %{"_id" => "bea", "title" => "Bea"}, @ds)
    {:ok, _} = Content.publish_document("bea", "author", @ds, ws_opts)

    %{ws_opts: ws_opts}
  end

  defp waiting(id),
    do: %{"_ref" => id, "_weak" => true, "_strengthenOnPublish" => %{"type" => "author"}}

  defp draft(content), do: %Document{doc_id: "drafts.p", type: "post", content: content}

  defp strengthened(content, opts),
    do: StrengthenOnPublish.strengthen(draft(content), @ds, opts).content

  test "a target published in the shared layer turns strong" do
    assert strengthened(%{"editor" => waiting("ann")}, @shared) == %{
             "editor" => %{"_ref" => "ann"}
           }
  end

  test "a shared-layer target with only a draft leaves the reference waiting" do
    assert strengthened(%{"editor" => waiting("draft-only")}, @shared) == %{
             "editor" => waiting("draft-only")
           }
  end

  test "control: the shared layer and a workspace never see each other's targets",
       %{ws_opts: ws_opts} do
    content = %{"a" => waiting("ann"), "b" => waiting("bea")}

    assert strengthened(content, @shared) == %{"a" => %{"_ref" => "ann"}, "b" => waiting("bea")}
    assert strengthened(content, ws_opts) == %{"a" => waiting("ann"), "b" => %{"_ref" => "bea"}}
  end
end
