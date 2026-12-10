defmodule Barkpark.Media.Storage.ShareStaleDraftTest do
  use Barkpark.DataCase, async: false

  alias Barkpark.Content
  alias Barkpark.Media.Storage.Share

  @type_name "mediaCollection"
  @id "share-stale-draft"

  setup do
    {workspace, project} = Barkpark.TenancyFixtures.ensure_default_scope!()
    %{dataset: "production", scope: [workspace_id: workspace.id, project_id: project.id]}
  end

  test "a stale save opening a draft after rotation keeps only the new token", %{
    dataset: dataset,
    scope: scope
  } do
    published_folder!(dataset, scope)
    assert {:ok, %{token: old_token}} = Share.create(@id, dataset, scope)
    assert {:ok, stale} = Share.resolve(old_token, dataset)
    assert {:ok, %{token: new_token}} = Share.create(@id, dataset, scope)

    assert %{content: %{"shareLink" => %{"token" => ^new_token}}} =
             save!(stale, dataset, scope)

    assert {:error, :not_found} = Share.resolve(old_token, dataset)
    assert {:ok, %{doc_id: @id}} = Share.resolve(new_token, dataset)
  end

  test "full replacement of a draft keeps a revoked draft-only token disabled", %{
    dataset: dataset,
    scope: scope
  } do
    draft = draft_folder!(dataset, scope)
    assert {:ok, %{token: token}} = Share.create(draft.doc_id, dataset, scope)
    assert {:ok, stale} = Share.resolve(token, dataset)
    assert {:ok, _} = Share.revoke(draft.doc_id, dataset, scope)

    assert {:ok, %{content: %{"description" => "Author edit"}}} =
             Content.create_document(@type_name, edit_attrs(stale), dataset, scope)

    assert {:error, :expired} = Share.resolve(token, dataset)
  end

  test "an ordinary save preserves a legacy link carried only by the draft twin", %{
    dataset: dataset,
    scope: scope
  } do
    draft = published_folder!(dataset, scope) |> save!(dataset, scope)
    assert {:ok, %{token: token}} = Share.create(draft.doc_id, dataset, scope)
    assert {:ok, %{doc_id: id}} = Share.resolve(token, dataset)
    assert id == draft.doc_id

    # This editor loaded the draft before anyone shared it.
    assert %{content: %{"shareLink" => %{"token" => ^token, "enabled" => true}}} =
             save!(draft, dataset, scope)

    assert {:ok, %{doc_id: ^id}} = Share.resolve(token, dataset)
  end

  defp draft_folder!(dataset, scope) do
    attrs = %{"doc_id" => @id, "title" => "Folder", "content" => %{"kind" => "folder"}}
    assert {:ok, draft} = Content.create_document(@type_name, attrs, dataset, scope)
    draft
  end

  defp published_folder!(dataset, scope) do
    draft_folder!(dataset, scope)
    assert {:ok, published} = Content.publish_document(@id, @type_name, dataset, scope)
    published
  end

  defp save!(snapshot, dataset, scope) do
    assert {:ok, %{content: %{"description" => "Author edit"}} = draft} =
             Content.upsert_document(@type_name, edit_attrs(snapshot), dataset, scope)

    draft
  end

  defp edit_attrs(snapshot) do
    %{
      "doc_id" => snapshot.doc_id,
      "title" => "Edited folder",
      "content" => Map.put(snapshot.content, "description", "Author edit")
    }
  end
end

defmodule Barkpark.Media.Storage.ShareDraftRaceTest do
  use Barkpark.ConcurrencyCase, async: false

  alias Barkpark.Content
  alias Barkpark.Content.Broadcast
  alias Barkpark.Media.Storage.Share

  @type_name "mediaCollection"

  test "a draft save waiting on a revoke keeps the old token disabled", %{dataset: dataset} do
    {workspace, project} = Barkpark.TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: workspace.id, project_id: project.id]

    attrs = %{
      "doc_id" => "share-draft-race",
      "title" => "Folder",
      "content" => %{"kind" => "folder"}
    }

    assert {:ok, %{doc_id: id}} = Content.create_document(@type_name, attrs, dataset, scope)
    assert {:ok, %{token: token}} = Share.create(id, dataset, scope)
    assert {:ok, stale} = Share.resolve(token, dataset)
    stale_attrs = %{attrs | "content" => Map.put(stale.content, "description", "Author edit")}

    parent = self()

    race =
      Task.async(fn ->
        run_concurrently(2, fn
          0 ->
            send(parent, {:revoker, self()})
            assert_receive {:writer, writer, backend}, 5_000

            Broadcast.with_deferred_queue(fn ->
              Repo.transaction(fn ->
                assert {:ok, _} = Share.revoke(id, dataset, scope)
                send(writer, :save)
                assert waiting_on_revoke?(backend)
              end)
            end)

          1 ->
            %{rows: [[backend]]} = Repo.query!("SELECT pg_backend_pid()")
            send(parent, {:writer, self(), backend})
            assert_receive :save, 5_000

            assert {:ok, %{content: %{"description" => "Author edit"}}} =
                     Content.upsert_document(@type_name, stale_attrs, dataset, scope)
        end)
      end)

    assert_receive {:revoker, revoker}, 5_000
    assert_receive {:writer, _, _} = writer, 5_000
    send(revoker, writer)

    runs = Task.await(race, 10_000)
    assert_genuinely_concurrent!(runs)
    assert {:error, :expired} = Share.resolve(token, dataset)
  end

  defp waiting_on_revoke?(backend) do
    Enum.any?(1..100, fn _ ->
      case Repo.query!("SELECT pg_backend_pid() = ANY(pg_blocking_pids($1))", [backend]).rows do
        [[true]] ->
          true

        [[false]] ->
          Process.sleep(20)
          false
      end
    end)
  end
end
