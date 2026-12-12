defmodule BarkparkWeb.MediaShareUnpublishTest do
  @moduledoc """
  Unpublishing a media folder turns its share link off (#36425, item 4).

  The link lived on both rows of the folder. Unpublish deleted the published
  row and kept the draft, link and all, so the public share URL went on
  answering, now with the draft and its unpublished edits.

  Decision (#36425): a share link never serves unpublished draft content.
  Unpublish turns the link off on the draft, in the unpublish transaction, and
  the link answers 410 like a revoked one. It stays off through draft edits and
  a republish, until someone shares the folder again.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures

  alias Barkpark.Content
  alias Barkpark.Content.Writer.CollectionShare
  alias Barkpark.Media.Storage.{Collections, Share}

  @type_name "mediaCollection"
  @id "folder-unpublish"
  @published_title "Published folder"
  @draft_title "Unpublished edit"
  @draft_note "draft-only note"

  setup do
    dataset = "unpub-#{System.unique_integer([:positive])}"

    sides =
      for _ <- 1..2 do
        ws = create_workspace!()
        proj = create_project!(ws)
        %{ws: ws, scope: [workspace_id: ws.id, project_id: proj.id]}
      end

    [a, b] = sides
    %{dataset: dataset, a: a, b: b}
  end

  test "unpublish turns the link off; edits keep it off; a republish keeps it off",
       %{dataset: ds, a: a} do
    token = published_shared_folder!(ds, a.scope)

    # Published and shared: the link serves the published folder.
    assert %{"result" => %{"collection" => %{"title" => @published_title}}} =
             json_response(share_get(ds, token), 200)

    # An unpublished edit made before the unpublish: the draft twin.
    edit!(ds, a.scope)

    assert {:ok, %{doc_id: "drafts." <> @id}} =
             Content.unpublish_document(@id, @type_name, ds, a.scope)

    assert_gone(ds, token)
    assert share_state(ds, a.scope) == false

    # An edit while unpublished, from an editor holding the old, enabled link.
    edit!(ds, a.scope, %{"title" => "Edited again"})
    assert_gone(ds, token)
    assert share_state(ds, a.scope) == false

    # Republish without sharing again: the link stays off.
    assert {:ok, %{doc_id: @id}} = Content.publish_document(@id, @type_name, ds, a.scope)
    assert_gone(ds, token)
    assert share_state(ds, a.scope) == false
  end

  test "unpublish without a draft twin also turns the link off", %{dataset: ds, a: a} do
    token = published_shared_folder!(ds, a.scope)

    assert {:ok, %{doc_id: "drafts." <> @id}} =
             Content.unpublish_document(@id, @type_name, ds, a.scope)

    assert_gone(ds, token)
    assert share_state(ds, a.scope) == false
  end

  test "sharing again makes a new link that works; the old one stays off",
       %{dataset: ds, a: a} do
    token = published_shared_folder!(ds, a.scope)
    edit!(ds, a.scope)
    assert {:ok, _} = Content.unpublish_document(@id, @type_name, ds, a.scope)
    assert_gone(ds, token)

    # A share of a folder that is only a draft serves the draft: the person who
    # shares it chooses that, as for a folder that was never published.
    assert {:ok, %{token: fresh}} = Share.create("drafts." <> @id, ds, a.scope)
    assert fresh != token

    assert %{"result" => %{"collection" => %{"title" => @draft_title}}} =
             json_response(share_get(ds, fresh), 200)

    # Sharing again rotates the token: the old one is unknown now.
    assert_gone(ds, token, 404)
    assert share_state(ds, a.scope) == true

    # Republished, the new link serves the published folder.
    assert {:ok, _} = Content.publish_document(@id, @type_name, ds, a.scope)

    assert %{"result" => %{"collection" => %{"title" => @draft_title, "shareEnabled" => true}}} =
             json_response(share_get(ds, fresh), 200)

    assert_gone(ds, token, 404)
  end

  test "unpublishing a folder leaves another workspace's folder and link alone",
       %{dataset: ds, a: a, b: b} do
    token_a = published_shared_folder!(ds, a.scope)
    token_b = published_shared_folder!(ds, b.scope)
    edit!(ds, b.scope)

    assert {:ok, _} = Content.unpublish_document(@id, @type_name, ds, a.scope)

    assert_gone(ds, token_a)
    assert share_state(ds, a.scope) == false

    assert %{"result" => %{"collection" => %{"title" => @published_title}}} =
             json_response(share_get(ds, token_b), 200)

    assert {:ok, %{content: %{"shareLink" => %{"token" => ^token_b, "enabled" => true}}}} =
             Content.get_document(@id, @type_name, ds, b.scope)

    assert {:ok, %{content: %{"shareLink" => %{"token" => ^token_b, "enabled" => true}}}} =
             Content.get_document("drafts." <> @id, @type_name, ds, b.scope)
  end

  # The helper writes outside LiveWriteGate, so it may only ever touch a draft
  # row: handed the published folder, it refuses and writes nothing.
  test "the unpublish helper refuses a published row and leaves its link on",
       %{dataset: ds, a: a} do
    token = published_shared_folder!(ds, a.scope)
    {:ok, published} = Content.get_document(@id, @type_name, ds, a.scope)
    assert %{"enabled" => true} = published.content["shareLink"]

    assert {:error, :not_a_draft} = CollectionShare.turn_off_at_unpublish(published)

    assert {:ok, after_} = Content.get_document(@id, @type_name, ds, a.scope)
    assert after_.rev == published.rev
    assert after_.content == published.content

    assert %{"result" => %{"collection" => %{"title" => @published_title}}} =
             json_response(share_get(ds, token), 200)
  end

  defp published_shared_folder!(ds, scope) do
    attrs = %{"doc_id" => @id, "title" => @published_title, "content" => %{"kind" => "folder"}}
    assert {:ok, _} = Content.create_document(@type_name, attrs, ds, scope)
    assert {:ok, _} = Content.publish_document(@id, @type_name, ds, scope)
    assert {:ok, %{token: token}} = Share.create(@id, ds, scope)
    token
  end

  # A save carrying the link as the editor loaded it, enabled.
  defp edit!(ds, scope, overrides \\ %{}) do
    {:ok, published_or_draft} = latest(ds, scope)
    stale_link = Map.put(published_or_draft.content["shareLink"] || %{}, "enabled", true)

    attrs =
      Map.merge(
        %{
          "doc_id" => @id,
          "title" => @draft_title,
          "content" =>
            published_or_draft.content
            |> Map.put("description", @draft_note)
            |> Map.put("shareLink", stale_link)
        },
        overrides
      )

    assert {:ok, %{doc_id: "drafts." <> @id}} =
             Content.upsert_document(@type_name, attrs, ds, scope)
  end

  defp latest(ds, scope) do
    case Content.get_document("drafts." <> @id, @type_name, ds, scope) do
      {:ok, draft} -> {:ok, draft}
      {:error, :not_found} -> Content.get_document(@id, @type_name, ds, scope)
    end
  end

  # What the folder list shows for the link (`shareEnabled`), one row per folder.
  defp share_state(ds, scope) do
    assert [row] = Collections.list(ds, scope)
    Collections.render(row).shareEnabled
  end

  # A link that is off answers 410 like a revoked one; a rotated token answers
  # 404 like an unknown one. Neither body names anything from the folder.
  defp assert_gone(ds, token, status \\ 410) do
    conn = share_get(ds, token)
    assert conn.status == status
    if status == 410, do: assert(conn.resp_body =~ "share_expired")

    for secret <- [@draft_title, @draft_note, "Edited again", @published_title] do
      refute conn.resp_body =~ secret
    end
  end

  defp share_get(ds, token), do: scoped_conn() |> get("/v1/media/#{ds}/share/#{token}")
end
