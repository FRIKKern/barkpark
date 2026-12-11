defmodule BarkparkWeb.MediaShareImportDropTest do
  @moduledoc """
  A bundle import never writes a media folder's share link from the bundle
  (#36444).

  The import writes `documents` by raw COPY, so every folder's
  `content.shareLink` crossed into the target verbatim. One token then named
  two folders, and `Share.resolve/3` (#36425) refused it, so the source's own
  link stopped working. Now the copy has no link, and the source's still
  answers 200.

  #36451: the strip read the COPY text one way and Postgres another. A
  member whose rows end in `\\r` or `\\r\\n`, or that splits a value with
  a backslash-newline, carried another workspace's token past it. Two layers
  close that, each proven alone here: `CopyText` refuses such a member, and
  with that refusal off the SQL strip after the write still drops the link.

  #36451 R3: Postgres also reads a backslash before a raw tab as a tab inside
  the value, so a remap row could land with its fields shifted, in another
  workspace. Four layers close it, each proven here with the others off:
  `CopyText` refuses the member, the remap refuses a row whose field count is
  not the member's, refuses rows written outside the destination (by their
  tenancy, or by a reference such as `revisions.document_id`), and strips
  links only from the rows it wrote.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures
  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Auth, Content}
  alias Barkpark.Media.Storage.Share
  alias Barkpark.Repo
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.WorkspaceBundle

  alias Barkpark.Tenancy.WorkspaceBundle.{
    Archive,
    CopyText,
    DatasetRemapError,
    InvalidBundleError,
    ShareLinkStrip
  }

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

  describe "a documents member Postgres reads another way (#36451)" do
    setup %{dataset: ds} do
      ws_v = create_workspace!()
      scope_v = [workspace_id: ws_v.id, project_id: create_project!(ws_v).id]
      victim = shared_folder!(scope_v, ds, "folder-v")

      [link] =
        Repo.query!(
          "SELECT content->'shareLink' FROM documents WHERE workspace_id = $1::text::uuid " <>
            "AND doc_id = 'folder-v'",
          [ws_v.id]
        ).rows
        |> List.flatten()

      on_exit(fn -> Application.delete_env(:barkpark, :copy_text_accept_ambiguous_rows) end)
      %{ws_v: ws_v, victim: victim, victim_link: link}
    end

    for shape <- [:cr, :crlf_type_last, :backslash_newline], mode <- [:clean, :merge] do
      @tag shape: shape, mode: mode
      test "#{shape}, #{mode}: CopyText refuses the member and nothing lands", ctx do
        {bundle, opts, target} = planted(ctx)

        e =
          assert_raise InvalidBundleError, ~r/carriage return|backslash before its newline/, fn ->
            WorkspaceBundle.import_bundle(bundle, opts)
          end

        assert e.code == "copy_rows_unreadable"

        assert holders(ctx.victim) == [ctx.ws_v.id]
        if ctx.mode == :merge, do: assert(link_of(target, "folder-a") == ctx.token)
        assert_source_resolves(ctx.dataset, ctx.victim, ctx.ws_v.id)
      end

      @tag shape: shape, mode: mode
      test "#{shape}, #{mode}: with the refusal off, the strip after the write drops it", ctx do
        Application.put_env(:barkpark, :copy_text_accept_ambiguous_rows, true)
        {bundle, opts, target} = planted(ctx)
        {manifest, dumps} = Archive.unpack(bundle)

        # Postgres reads the victim's link in these rows; the COPY-text strip
        # finds none to drop. Only the strip after the write is left.
        assert postgres_reads(manifest, dumps, ctx.victim) > 0
        docs = %{"tables" => Enum.filter(manifest["tables"], &(&1["name"] == "documents"))}
        assert {_, 0} = ShareLinkStrip.strip(docs, Map.take(dumps, ["documents"]))

        assert {:ok, _} = WorkspaceBundle.import_bundle(bundle, opts)
        assert holders(ctx.victim) == [ctx.ws_v.id]
        assert link_of(target, "folder-a") == if(ctx.mode == :merge, do: ctx.token)
        assert_source_resolves(ctx.dataset, ctx.victim, ctx.ws_v.id)
      end
    end
  end

  describe "a remap row Postgres splits at fewer tabs (#36451 R3)" do
    # The reviewer's repro. Five fields end in one backslash, so Postgres reads
    # each backslash-tab as a tab inside `doc_id` and every later field shifts
    # five places left. The remap rewrites the tenancy columns where CopyText
    # sees them; Postgres loads the row into the victim's workspace with NULL
    # project and dataset, the victim's live token in `document`.
    setup %{dataset: ds} do
      ws_v = create_workspace!()
      scope_v = [workspace_id: ws_v.id, project_id: create_project!(ws_v).id]
      victim = shared_folder!(scope_v, ds, "folder-v")
      ws_b = create_workspace!()
      proj_b = create_project!(ws_b)

      on_exit(fn ->
        Application.delete_env(:barkpark, :copy_text_accept_ambiguous_rows)
        Application.delete_env(:barkpark, :dataset_remap_test_layers_off)
      end)

      %{ws_v: ws_v, victim: victim, victim_scope: scope_v, ws_b: ws_b, proj_b: proj_b}
    end

    test "every layer on: CopyText refuses the member and nothing lands", ctx do
      assert_refused(ctx, [], InvalidBundleError, "copy_rows_unreadable")
    end

    test "CopyText alone refuses it, with every remap layer off", ctx do
      layers_off(~w(field_count destination_assert scoped_strip)a)
      assert_refused(ctx, [], InvalidBundleError, "copy_rows_unreadable")
    end

    test "the field count alone refuses it, with CopyText's refusal off", ctx do
      accept_ambiguous()
      layers_off(~w(destination_assert scoped_strip)a)

      e = assert_refused(ctx, [], DatasetRemapError, "field_count_mismatch")
      assert e.table == "mutation_events"
      n = length(live_columns("mutation_events"))
      assert e.details.fields == n + 5 and e.details.columns == n
    end

    test "the destination assert alone refuses it and rolls back", ctx do
      accept_ambiguous()
      layers_off(~w(field_count scoped_strip)a)

      e = assert_refused(ctx, [], DatasetRemapError, "written_outside_destination")
      assert e.table == "mutation_events"
      assert e.details.count == 1
    end

    test "the scoped strip alone drops the token from the row Postgres wrote", ctx do
      accept_ambiguous()
      layers_off(~w(field_count destination_assert)a)
      before = victim_events(ctx.ws_v.id)

      assert {:ok, _} = remap(ctx, [])

      # Without the assert the row DOES land in the victim's workspace (the
      # hole older than #36451), so this proves only the strip: no token.
      assert [{nil, nil, doc}] = victim_events(ctx.ws_v.id) -- before
      refute Map.has_key?(doc, "shareLink")
      assert holders(ctx.victim) == [ctx.ws_v.id]
      assert_source_resolves(ctx.dataset, ctx.victim, ctx.ws_v.id)
    end

    test "a row with one field too many is refused before Postgres reads it", ctx do
      e = assert_refused(ctx, [extra_field: true], DatasetRemapError, "field_count_mismatch")
      assert e.table == "mutation_events"
      n = length(live_columns("mutation_events"))
      assert e.details.fields == n + 1 and e.details.columns == n
    end

    # A shift that leaves the tenancy columns where they were and moves a
    # reference column instead: `actor_user_id` ends in one backslash and one
    # field is added after it, so Postgres reads `document_id` from the field
    # after the one the remap rewrote, a document in the victim's workspace.
    # The tenancy check alone passes it; the reference check refuses it.
    test "the destination assert alone refuses a revision pointed at another workspace",
         ctx do
      accept_ambiguous()
      layers_off(~w(field_count scoped_strip)a)
      victim_doc = victim_document_id(ctx)
      before = revisions_pointing_at(victim_doc)

      e =
        assert_refused(
          ctx,
          [member: :revisions],
          DatasetRemapError,
          "written_outside_destination"
        )

      assert e.table == "revisions"
      assert e.details.count == 1

      assert revisions_pointing_at(victim_doc) == before
      assert revision_count(ctx.ws_b.id) == 0
    end
  end

  test "put_back! matches the whole row, so a reused id does not carry the link",
       %{dataset: ds, ws_a: ws_a, token: token} do
    kept = ShareLinkStrip.keep(%{"workspace_id" => ws_a.id}, :merge)
    assert length(kept) == 2

    # A merge row that keeps folder-a's id but names another folder.
    Repo.query!(
      "UPDATE documents SET doc_id = 'folder-b', content = content - 'shareLink' " <>
        "WHERE workspace_id = $1::text::uuid AND doc_id = 'folder-a'",
      [ws_a.id]
    )

    ShareLinkStrip.put_back!(kept)

    assert folder_links(ws_a.id) == [{"drafts.folder-a", token}, {"folder-b", nil}]
    assert {:ok, %{workspace_id: _}} = Share.resolve(token, ds)
  end

  test "imported revisions and mutation events carry no share link",
       %{dataset: ds, ws_a: ws_a, token: token} do
    # Not vacuous: the source's own history holds the token.
    assert history_links(ws_a.id) |> Enum.all?(&(&1 > 0))

    {:ok, bundle} = WorkspaceBundle.export(ws_a.id, dataset: ds)
    {copy, ws_copy} = rekeyed(bundle, "copy-#{System.unique_integer([:positive])}")
    {:ok, _} = WorkspaceBundle.import_bundle(copy, confine: true)
    assert [0, 0] = history_links(ws_copy)
    assert revision_count(ws_copy) > 0

    ws_b = create_workspace!()
    proj_b = create_project!(ws_b)

    {:ok, _} =
      WorkspaceBundle.import_bundle(bundle,
        into_dataset: [workspace_id: ws_b.id, project_id: proj_b.id, slug: ds]
      )

    assert [0, 0] = history_links(ws_b.id)
    assert revision_count(ws_b.id) > 0
    assert_source_resolves(ds, token, ws_a.id)
  end

  # The leading columns the crafted rows lay out by hand: each shift counts on
  # these positions. The test reads the full list from the live schema; any
  # column after the head (main's `owner_id`, `owner_recorded`) takes its
  # value from @tail, so a new trailing column needs one entry there.
  @event_head ~w(id dataset type doc_id mutation rev previous_rev document inserted_at
                 workspace_id project_id dataset_id source plugin_managed)

  @revision_head ~w(id doc_id type dataset title status content action inserted_at
                    workspace_id project_id dataset_id actor_user_id document_id rev
                    actor_kind actor_id actor_label plugin_managed)

  @tail %{"owner_id" => "\\N", "owner_recorded" => "f"}

  defp accept_ambiguous,
    do: Application.put_env(:barkpark, :copy_text_accept_ambiguous_rows, true)

  defp layers_off(layers),
    do: Application.put_env(:barkpark, :dataset_remap_test_layers_off, layers)

  defp remap(ctx, opts) do
    {:ok, bundle} = WorkspaceBundle.export(ctx.ws_a.id, dataset: ctx.dataset)
    {manifest, dumps} = Archive.unpack(bundle)

    {table, head, build} =
      cond do
        opts[:member] == :revisions -> {"revisions", @revision_head, &shifted_revision/2}
        opts[:extra_field] -> {"mutation_events", @event_head, &wide_event/2}
        true -> {"mutation_events", @event_head, &shifted_event/2}
      end

    cols = live_columns(table)
    entry = Enum.find(manifest["tables"], &(&1["name"] == table))
    assert entry["columns"] == cols
    assert {^head, tail_cols} = Enum.split(cols, length(head))
    row = build.(ctx, Enum.map(tail_cols, &Map.fetch!(@tail, &1)))

    manifest =
      Map.update!(manifest, "tables", fn tables ->
        Enum.map(tables, fn
          %{"name" => ^table} = e -> Map.update!(e, "row_count", &(&1 + 1))
          e -> e
        end)
      end)

    dumps = Map.update(dumps, table, row, &(&1 <> row))

    WorkspaceBundle.import_bundle(repack(manifest, dumps),
      into_dataset: [workspace_id: ctx.ws_b.id, project_id: ctx.proj_b.id, slug: "dest-r3"]
    )
  end

  # Five fields more to CopyText than to Postgres (19 and 14 before the tail,
  # which both read alike). CopyText reads `dataset_id` (11) as
  # the source dataset, so the remap's checks pass and it overwrites 9..11 with
  # the destination; Postgres reads those as `mutation`, `rev`, `previous_rev`,
  # and takes `workspace_id` from field 14.
  defp shifted_event(ctx, tail) do
    link = victim_link(ctx)
    doc = CopyText.escape(Jason.encode!(%{"kind" => "folder", "shareLink" => link}))

    Enum.join(
      ["1", ctx.dataset, @type_name, "a\\", "b\\", "c\\", "d\\", "e\\", "f"] ++
        ["\\N", "\\N", source_dataset_id(ctx), doc, "2026-01-01 00:00:00", ctx.ws_v.id] ++
        ["\\N", "\\N", "api", "f"] ++ tail,
      "\t"
    ) <> "\n"
  end

  # A well-formed event with one field more than the member has columns.
  defp wide_event(ctx, tail) do
    Enum.join(
      ["1", ctx.dataset, @type_name, "folder-a", "{}", "r1", "\\N", "{}"] ++
        ["2026-01-01 00:00:00", ctx.ws_a.id, ctx.scope[:project_id], source_dataset_id(ctx)] ++
        ["api", "f"] ++ tail ++ ["extra"],
      "\t"
    ) <> "\n"
  end

  # 20 fields to CopyText, 19 to Postgres. CopyText reads `document_id` (14)
  # as NULL, so the remap leaves it NULL and rewrites the tenancy (10..12),
  # which Postgres reads where CopyText does. Postgres joins 13 and 14 into
  # `actor_user_id` and takes `document_id` from 15: the victim's document.
  defp shifted_revision(ctx, tail) do
    Enum.join(
      [Ecto.UUID.generate(), "folder-a", @type_name, ctx.dataset, "Folder", "published"] ++
        ["{}", "publish", "2026-01-01 00:00:00", ctx.ws_a.id, ctx.scope[:project_id]] ++
        [source_dataset_id(ctx), "u\\", "\\N", victim_document_id(ctx), "r1"] ++
        ["\\N", "\\N", "\\N", "f"] ++ tail,
      "\t"
    ) <> "\n"
  end

  # A table's non-generated columns in ordinal order, as the remap's COPY reads
  # them: less the columns a bundle never carries (`LocalOnly`, e.g.
  # `mutation_events.xact_id`).
  defp live_columns(table) do
    Repo.query!(
      "SELECT column_name::text FROM information_schema.columns " <>
        "WHERE table_schema = 'public' AND table_name = $1 AND is_generated <> 'ALWAYS' " <>
        "ORDER BY ordinal_position",
      [table]
    ).rows
    |> List.flatten()
    |> Kernel.--(Barkpark.Tenancy.WorkspaceBundle.LocalOnly.columns(table))
  end

  defp victim_document_id(ctx) do
    Repo.query!(
      "SELECT id::text FROM documents WHERE workspace_id = $1::text::uuid " <>
        "AND doc_id = 'folder-v'",
      [ctx.ws_v.id]
    ).rows
    |> List.flatten()
    |> hd()
  end

  defp revisions_pointing_at(doc_id) do
    [[n]] =
      Repo.query!("SELECT count(*) FROM revisions WHERE document_id = $1::text::uuid", [doc_id]).rows

    n
  end

  defp source_dataset_id(ctx) do
    Repo.one!(
      from d in Barkpark.Tenancy.Dataset,
        where: d.project_id == ^ctx.scope[:project_id] and d.slug == ^ctx.dataset,
        select: d.id
    )
  end

  defp victim_link(ctx) do
    Repo.query!(
      "SELECT content->'shareLink' FROM documents WHERE workspace_id = $1::text::uuid " <>
        "AND doc_id = 'folder-v'",
      [ctx.ws_v.id]
    ).rows
    |> List.flatten()
    |> hd()
  end

  # Refused with `kind`/`code`, and nothing landed: no new dataset, no row in
  # the victim's workspace, the victim's link still its own.
  defp assert_refused(ctx, opts, kind, code) do
    before = victim_events(ctx.ws_v.id)
    e = assert_raise kind, fn -> remap(ctx, opts) end
    assert e.code == code

    assert Repo.all(
             from d in Barkpark.Tenancy.Dataset,
               where: d.project_id == ^ctx.proj_b.id,
               select: d.slug
           ) == []

    assert victim_events(ctx.ws_v.id) == before
    assert holders(ctx.victim) == [ctx.ws_v.id]
    assert_source_resolves(ctx.dataset, ctx.victim, ctx.ws_v.id)
    e
  end

  # The victim workspace's mutation events: project, dataset and document.
  defp victim_events(ws_id) do
    Repo.query!(
      "SELECT project_id::text, dataset_id::text, document FROM mutation_events " <>
        "WHERE workspace_id = $1::text::uuid AND project_id IS NULL ORDER BY id",
      [ws_id]
    ).rows
    |> Enum.map(&List.to_tuple/1)
  end

  # The bundle the test names, with the victim's link planted in every folder
  # row of `documents`, written in the given shape.
  defp planted(%{mode: :clean} = ctx) do
    {:ok, bundle} = WorkspaceBundle.export(ctx.ws_a.id, dataset: ctx.dataset)

    {manifest, dumps, ws_copy} =
      rekeyed_parts(bundle, "copy-#{System.unique_integer([:positive])}")

    {manifest, dumps} = plant(manifest, dumps, ctx.victim_link, ctx.shape)
    {repack(manifest, dumps), [confine: true], ws_copy}
  end

  defp planted(%{mode: :merge} = ctx) do
    importer = admin_token!(ctx.ws_a)
    {:ok, bundle} = WorkspaceBundle.export(ctx.ws_a.id)
    {manifest, dumps} = Archive.unpack(bundle)
    {manifest, dumps} = plant(manifest, dumps, ctx.victim_link, ctx.shape)
    opts = [mode: :merge, confine: true, grant_admin_to: {importer.id, "api_token"}]
    {repack(manifest, dumps), opts, ctx.ws_a.id}
  end

  # `:cr` ends every row in `\\r` with `content` last; `:crlf_type_last` ends
  # them in `\\r\\n` with `type` last; `:backslash_newline` breaks the planted
  # JSON before its closing brace with a backslash and a newline. Postgres
  # reads each one as the rows below; `CopyText` without its refusal does not.
  defp plant(manifest, dumps, link, shape) do
    entry = Enum.find(manifest["tables"], &(&1["name"] == "documents"))
    cols = entry["columns"]

    [type_at, content_at] =
      Enum.map(~w(type content), fn c -> Enum.find_index(cols, &(&1 == c)) end)

    last =
      case shape do
        :cr -> content_at
        :crlf_type_last -> type_at
        :backslash_newline -> nil
      end

    order =
      if last,
        do: (Enum.to_list(0..(length(cols) - 1)) -- [last]) ++ [last],
        else: Enum.to_list(0..(length(cols) - 1))

    eol = %{cr: "\r", crlf_type_last: "\r\n", backslash_newline: "\n"}[shape]

    body =
      [dumps["documents"]]
      |> CopyText.rows()
      |> Enum.map(fn fields ->
        fields =
          if CopyText.value(fields, type_at) == @type_name do
            content = fields |> CopyText.value(content_at) |> Jason.decode!()

            planted =
              content |> Map.put("shareLink", link) |> Jason.encode!() |> CopyText.escape()

            planted =
              if shape == :backslash_newline,
                do: String.replace_suffix(planted, "}", "\\\n}"),
                else: planted

            List.replace_at(fields, content_at, planted)
          else
            fields
          end

        Enum.map_join(order, "\t", &Enum.at(fields, &1)) <> eol
      end)
      |> Enum.join()

    tables =
      Enum.map(manifest["tables"], fn
        %{"name" => "documents"} = e -> Map.put(e, "columns", Enum.map(order, &Enum.at(cols, &1)))
        e -> e
      end)

    {Map.put(manifest, "tables", tables), Map.put(dumps, "documents", body)}
  end

  # How many rows of the documents member Postgres itself reads with `token`
  # as a share link: the member COPYed into a scratch table, as the import would.
  defp postgres_reads(manifest, dumps, token) do
    %{"columns" => cols} = Enum.find(manifest["tables"], &(&1["name"] == "documents"))
    tmp = "_t36451_#{System.unique_integer([:positive])}"
    col_list = Enum.map_join(cols, ", ", &~s("#{&1}"))

    {:ok, n} =
      Repo.transaction(fn ->
        Repo.query!("CREATE TEMP TABLE #{tmp} (LIKE documents) ON COMMIT DROP", [])
        stream = Ecto.Adapters.SQL.stream(Repo, "COPY #{tmp} (#{col_list}) FROM STDIN", [])
        Enum.into([dumps["documents"]], stream)

        [[n]] =
          Repo.query!(
            "SELECT count(*) FROM #{tmp} WHERE content->'shareLink'->>'token' = $1",
            [token]
          ).rows

        Repo.query!("DROP TABLE #{tmp}", [])
        n
      end)

    n
  end

  defp admin_token!(ws) do
    raw = "msi-admin-#{System.unique_integer([:positive])}"
    {:ok, token} = Auth.create_token(raw, "msi", "production", ~w(read write admin))
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, "admin", "api_token")
    token
  end

  # The workspaces whose documents hold this token.
  defp holders(token) do
    Repo.query!(
      "SELECT DISTINCT workspace_id::text FROM documents WHERE content->'shareLink'->>'token' = $1",
      [token]
    ).rows
    |> List.flatten()
  end

  defp link_of(ws_id, doc_id) do
    Repo.query!(
      "SELECT content->'shareLink'->>'token' FROM documents " <>
        "WHERE workspace_id = $1::text::uuid AND doc_id = $2",
      [ws_id, doc_id]
    ).rows
    |> List.flatten()
    |> List.first()
  end

  # Folder rows in revisions and mutation_events that hold a share link.
  defp history_links(ws_id) do
    for {table, col} <- [{"revisions", "content"}, {"mutation_events", "document"}] do
      [[n]] =
        Repo.query!(
          "SELECT count(*) FROM #{table} WHERE workspace_id = $1::text::uuid " <>
            "AND type = $2 AND #{col} ? 'shareLink'",
          [ws_id, @type_name]
        ).rows

      n
    end
  end

  defp revision_count(ws_id) do
    [[n]] =
      Repo.query!(
        "SELECT count(*) FROM revisions WHERE workspace_id = $1::text::uuid AND type = $2",
        [ws_id, @type_name]
      ).rows

    n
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

  defp share_get(ds, token), do: scoped_conn() |> get("/v1/media/#{ds}/share/#{token}")

  # The bundle as a copy of its content in a NEW workspace: every row id and
  # the workspace's slug replaced, as an admin could build one by hand. Only
  # the content tables travel; ledgers with integer ids would collide.
  @kept ~w(workspaces projects datasets documents revisions)

  defp rekeyed(bundle, slug) do
    {manifest, dumps, ws} = rekeyed_parts(bundle, slug)
    {repack(manifest, dumps), ws}
  end

  defp rekeyed_parts(bundle, slug) do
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

    {manifest, dumps, map[old_ws]}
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
