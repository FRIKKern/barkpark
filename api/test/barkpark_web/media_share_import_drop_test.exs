defmodule BarkparkWeb.MediaShareImportDropTest do
  @moduledoc """
  A bundle import never writes a media folder's share link from the bundle
  (#36444).

  The import writes `documents` by raw COPY, so every folder's
  `content.shareLink` crossed into the target verbatim. One token then named
  two folders, and `Share.resolve/3` (#36425) refused it, so the source's own
  link stopped working. Now the copy has no link, and the source's still
  answers 200.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures

  alias Barkpark.Content
  alias Barkpark.Media.Storage.Share
  alias Barkpark.Repo
  alias Barkpark.Tenancy.WorkspaceBundle
  alias Barkpark.Tenancy.WorkspaceBundle.Archive

  @type_name "mediaCollection"
  @uuid ~r/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/

  setup do
    ws_a = create_workspace!()
    proj_a = create_project!(ws_a)
    dataset = "imp-#{System.unique_integer([:positive])}"
    scope = [workspace_id: ws_a.id, project_id: proj_a.id]
    token = shared_folder!(scope, dataset, "folder-a")

    %{dataset: dataset, ws_a: ws_a, scope: scope, token: token}
  end

  test "a remap into another workspace drops the link; the source's still resolves",
       %{dataset: ds, ws_a: ws_a, token: token} do
    ws_b = create_workspace!()
    proj_b = create_project!(ws_b)
    {:ok, bundle} = WorkspaceBundle.export(ws_a.id, dataset: ds)

    {:ok, _} =
      WorkspaceBundle.import_bundle(bundle,
        into_dataset: [workspace_id: ws_b.id, project_id: proj_b.id, slug: ds]
      )

    assert folder_links(ws_b.id) == [{"drafts.folder-a", nil}, {"folder-a", nil}]
    assert_source_resolves(ds, token, ws_a.id)
  end

  test "a clean import of a copy drops the link; the source's still resolves",
       %{dataset: ds, ws_a: ws_a, token: token} do
    {:ok, bundle} = WorkspaceBundle.export(ws_a.id, dataset: ds)
    {copy, ws_copy} = rekeyed(bundle, "copy-#{System.unique_integer([:positive])}")

    {:ok, _} = WorkspaceBundle.import_bundle(copy, confine: true)

    assert folder_links(ws_copy) == [{"drafts.folder-a", nil}, {"folder-a", nil}]
    assert_source_resolves(ds, token, ws_a.id)
  end

  test "an unconfined file import drops it too", %{dataset: ds, ws_a: ws_a, token: token} do
    {:ok, bundle} = WorkspaceBundle.export(ws_a.id, dataset: ds)
    {copy, ws_copy} = rekeyed(bundle, "copy-#{System.unique_integer([:positive])}")
    path = Path.join(Archive.spill_dir(), "share-drop-#{System.unique_integer([:positive])}.tar")
    File.write!(path, copy)

    try do
      {:ok, _} = WorkspaceBundle.import_bundle_file(path)
    after
      File.rm(path)
    end

    assert folder_links(ws_copy) == [{"drafts.folder-a", nil}, {"folder-a", nil}]
    assert_source_resolves(ds, token, ws_a.id)
  end

  test "a merge keeps the target's own link and takes none from the bundle",
       %{dataset: ds, ws_a: ws_a, scope: scope, token: old} do
    gone = shared_folder!(scope, ds, "folder-gone")
    {:ok, bundle} = WorkspaceBundle.export(ws_a.id)

    # After the export the target rotates one link and loses one folder.
    assert {:ok, %{token: fresh}} = Share.create("folder-a", ds, scope)

    Repo.query!(
      "DELETE FROM documents WHERE workspace_id = $1::text::uuid AND doc_id LIKE '%folder-gone'",
      [ws_a.id]
    )

    {:ok, _} = WorkspaceBundle.import_bundle(bundle, mode: :merge)

    assert folder_links(ws_a.id) == [
             {"drafts.folder-a", fresh},
             {"drafts.folder-gone", nil},
             {"folder-a", fresh},
             {"folder-gone", nil}
           ]

    assert_source_resolves(ds, fresh, ws_a.id)
    assert share_get(ds, old).status == 404
    assert share_get(ds, gone).status == 404
  end

  # A published folder with a link, and a draft of it carrying the same link.
  defp shared_folder!(scope, ds, id) do
    attrs = %{"doc_id" => id, "title" => "Folder", "content" => %{"kind" => "folder"}}
    assert {:ok, _} = Content.create_document(@type_name, attrs, ds, scope)
    assert {:ok, _} = Content.publish_document(id, @type_name, ds, scope)
    assert {:ok, %{token: token}} = Share.create(id, ds, scope)

    edit = %{"doc_id" => id, "title" => "Folder", "content" => %{"kind" => "folder", "n" => 1}}
    assert {:ok, _} = Content.upsert_document(@type_name, edit, ds, scope)

    assert {_, ^token} =
             Enum.find(folder_links(scope[:workspace_id]), &(elem(&1, 0) == "drafts." <> id))

    token
  end

  defp folder_links(ws_id) do
    Repo.query!(
      "SELECT doc_id, content->'shareLink'->>'token' FROM documents " <>
        "WHERE workspace_id = $1::text::uuid AND type = $2 ORDER BY doc_id",
      [ws_id, @type_name]
    ).rows
    |> Enum.map(&List.to_tuple/1)
  end

  defp assert_source_resolves(ds, token, ws_id) do
    assert {:ok, %{workspace_id: ^ws_id}} = Share.resolve(token, ds)
    assert share_get(ds, token).status == 200
  end

  defp share_get(ds, token), do: build_conn() |> get("/v1/media/#{ds}/share/#{token}")

  # The bundle as a copy of its content in a NEW workspace: every row id and
  # the workspace's slug replaced, as an admin could build one by hand. Only
  # the content tables travel; ledgers with integer ids would collide.
  @kept ~w(workspaces projects datasets documents revisions)

  defp rekeyed(bundle, slug) do
    {manifest, dumps} = Archive.unpack(bundle)
    old_ws = manifest["workspace_id"]

    manifest =
      Map.update!(manifest, "tables", fn tables ->
        Enum.map(tables, &if(&1["name"] in @kept, do: &1, else: Map.put(&1, "row_count", 0)))
      end)

    dumps = Map.new(dumps, fn {t, d} -> {t, if(t in @kept, do: d, else: "")} end)

    ids =
      for %{"name" => t, "columns" => cols} <- manifest["tables"],
          i = Enum.find_index(cols, &(&1 == "id")),
          i != nil,
          line <- String.split(dumps[t] || "", "\n", trim: true),
          id = line |> String.split("\t") |> Enum.at(i),
          Regex.match?(@uuid, id),
          uniq: true,
          do: id

    map = Map.new([old_ws | ids], &{&1, Ecto.UUID.generate()})
    swap = fn text -> Regex.replace(@uuid, text, &Map.get(map, &1, &1)) end
    old_slug = manifest["workspace_slug"]

    dumps =
      dumps
      |> Map.new(fn {t, d} -> {t, swap.(d)} end)
      |> Map.update!("workspaces", &String.replace(&1, "\t#{old_slug}\t", "\t#{slug}\t"))

    manifest =
      manifest
      |> Jason.encode!()
      |> then(swap)
      |> Jason.decode!()
      |> Map.put("workspace_slug", slug)

    {repack(manifest, dumps), map[old_ws]}
  end

  defp repack(manifest, dumps) do
    dir = Archive.spill_dir()

    files =
      Map.new(dumps, fn {table, body} ->
        spill = Archive.spill_path(dir, table)
        File.write!(spill, body)
        {table, spill}
      end)

    path = Archive.pack(manifest, files, dir: dir)

    try do
      File.read!(path)
    after
      File.rm(path)
    end
  end
end
