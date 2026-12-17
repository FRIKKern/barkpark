defmodule Barkpark.Content.ReferenceIntegritySharedLayerTest do
  @moduledoc """
  task-c9ca767af4337bd7 — the shared-layer branch of the delete reference
  guard. A request that resolves no workspace reads with
  `workspace_id: :shared_only`, which is the shared layer
  (`workspace_id IS NULL`), never every tenant. The shared layer's referrer
  blocks a shared-layer delete; a workspace's referrer of the same id does
  not, and the shared referrer never shows up in that workspace's list.
  """
  use Barkpark.DataCase, async: true

  import Barkpark.TenancyFixtures

  alias Barkpark.Content.ReferenceIntegrity
  alias Barkpark.DocumentFixtures

  @ds "production"
  @shared [workspace_id: :shared_only]

  setup do
    ws = create_workspace!()
    proj = create_project!(ws)

    DocumentFixtures.insert_shared!("author", "ann", %{"title" => "Ann"}, @ds,
      status: "published"
    )

    DocumentFixtures.insert_shared!("post", "sh-post", %{"author" => %{"_ref" => "ann"}}, @ds)

    DocumentFixtures.insert_shared!(
      "post",
      "sh-weak",
      %{"author" => %{"_ref" => "ann", "_weak" => true}},
      @ds
    )

    {:ok, _} =
      create_document_in!(ws, proj, "author", %{"_id" => "ann", "title" => "Ws Ann"}, @ds)

    {:ok, _} =
      create_document_in!(
        ws,
        proj,
        "post",
        %{"_id" => "ws-post", "title" => "Ws", "author" => %{"_ref" => "ann"}},
        @ds
      )

    %{ws_opts: [workspace_id: ws.id, project_id: proj.id]}
  end

  test "the shared layer's strong referrer counts, the workspace's does not" do
    assert ReferenceIntegrity.referrers("ann", @ds, @shared) == [
             %{id: "drafts.sh-post", type: "post"}
           ]

    assert {:error, {:document_referenced, "ann", [%{id: "drafts.sh-post"}]}} =
             ReferenceIntegrity.check_removal("ann", @ds, @shared)
  end

  test "the batched scan reads the same shared-layer referrers" do
    assert ReferenceIntegrity.referrers_for_ids(["ann", "drafts.nobody"], @ds, @shared) == %{
             "ann" => [%{id: "drafts.sh-post", type: "post"}],
             "nobody" => []
           }
  end

  test "control: a workspace's scan never reads the shared layer", %{ws_opts: ws_opts} do
    assert ReferenceIntegrity.referrers("ann", @ds, ws_opts) == [
             %{id: "drafts.ws-post", type: "post"}
           ]

    assert ReferenceIntegrity.referrers_for_ids(["ann"], @ds, ws_opts) == %{
             "ann" => [%{id: "drafts.ws-post", type: "post"}]
           }
  end
end
