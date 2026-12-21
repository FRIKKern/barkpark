defmodule Barkpark.Media.WhereUsed do
  @moduledoc """
  Which documents (draft or published, task-992eae89fc73b97e) reference a
  media blob by its delivery URL.

  Papers (and every other content type) embed self-hosted media as a RAW URL
  STRING inside their block JSON — `/media/files/<path>` — never as a typed
  reference. So no reference graph can see them: `Media.Storage.Relations.graph/3`
  (the `bp media relations` where-used API) walks `mediaAsset` <-> `mediaAsset`
  `relatedAssets` edges ONLY, and `Content.Expand`/`Reference` resolve `_ref`
  maps. A document that shows a blob on every page is, to both of them, unrelated
  to it.

  That invisibility is what made `DELETE /v1/media/:dataset/:id` (and its legacy
  twin `DELETE /media/:id`) a silent-loss door: `Media.delete_file/2` removes the
  row, the blob, the renditions and the CDN copy irreversibly, the caller gets a
  clean 200 receipt, and the loss surfaces only when a reader opens a live paper
  and finds a broken image. Nothing on either delete path consulted usage.

  This module is the missing lookup: a `content::text` containment scan for the
  blob's delivery path over every draft or published row. It is deliberately
  TEXTUAL rather than structural — the reference IS text, in an arbitrary
  position of a schemaless block tree, so any structural walk would have to
  enumerate shapes and would miss the next one someone invents.

  DRAFTS COUNT (task-992eae89fc73b97e, widening the scope task-5f6e7ae324334044
  already gave the structural half below): a raw URL pasted into a draft-only
  block — a paper draft nobody has published yet, or a draft edit of a
  published paper with a NEW embed not yet live — used to delete clean, because
  the scan's `where: d.status == "published"` excluded it. Nothing about that
  exclusion was ever a reasoned decision; it was the same acknowledged gap the
  moduledoc below used to describe. A draft losing its image is the same
  unrecoverable data loss as a published page losing it, so the scan now reads
  `status in ["published", "draft"]`. Every OTHER status (`archived`,
  `active`, `planning`, `completed` — the task-workflow statuses `Document`
  also carries) stays excluded: this guard is about content that could show a
  blob to a reader or an editor, not every row the `status` column's enum
  happens to cover.

  ## The one shape the textual scan cannot see (task-5f6e7ae324334044)

  A schema `image`/`file` FIELD never stores the delivery-path string: its
  value is `{"asset": {"_ref": assetDocId}, ...}` (docs/contracts/schema-v2.md)
  — a reference to the blob's companion `mediaAsset` DOCUMENT
  (`Media.asset_doc_for_file/3`), whose own `doc_id` is a different string from
  both `MediaFile.id` and `MediaFile.path`. An author who only ever uses the
  schema-managed image/file picker, never pasting a bare URL into a block, is
  therefore invisible to `scan/2` alone — even though the identical reference
  shape is already visible to `Content.Query.list_reference_holders/3` (the
  backlinks query). `referrers/1` now ALSO runs that structural lookup
  (`structural_referrers/1`) and merges its hits into the same census, so an
  image/file field reference is protected exactly like a raw URL embed is.
  Scoped to the blob's OWN dataset (`file.dataset`) — unlike the cross-dataset
  textual scan — because a document can only hold a `_ref` to an asset
  document that lives in its OWN dataset's row space; there is no cross-
  dataset structural case the way there is a cross-dataset URL-string one.

  LIKE the textual scan (as of task-992eae89fc73b97e), the structural lookup
  counts DRAFT references too (a draft edit's `_ref`, or a never-published
  document's). Deleting a blob a draft references is the same unrecoverable
  data loss as deleting one a published page references. So an author editing
  a draft, or one who never published at all, is protected exactly as a live
  page is, through either embed shape.

  ## The census that sets the urgency (measured 2026-09-01, guerrilla prod)

  `GET /v1/data/query/production/paper` over the whole corpus (1050 papers, two
  pages) — 30 of them carry at least one `/media/files/...` URL, referencing 235
  DISTINCT blob paths. Every one of those 235 blobs was, before this module, one
  unguarded `DELETE` away from a silent hole in a live page, and the flagship
  `eight-minute-erasure` paper's two casts are among them. The reproduction is a
  containment grep over the query result:

      curl -sH "Authorization: Bearer $TOKEN" \\
        "$HOST/v1/data/query/production/paper?limit=1000" \\
      | python3 -c 'import sys,json,re;d=json.load(sys.stdin)["result"]["documents"];\\
        print(sum(1 for x in d if re.search(r"/media/files/", json.dumps(x))))'

  ## Scope: every dataset, deliberately

  The blob keyspace is FLAT (`media_files.path` has no dataset in it) and
  `/media/files/<path>` resolves the same from any dataset's document, so a
  reference from `staging` is a real reference to the same bytes. The scan is
  therefore NOT dataset-filtered: a guard that only looked in the deleter's own
  dataset would wave through exactly the cross-dataset case it exists to catch.

  ## What it does NOT claim

  A `false` from `referenced?/1` is not proof the blob is unused — an external
  mirror, or a consumer outside this database, can still hold it. This answers
  one question only, and answers it conservatively: *does a draft or published
  document in this database contain this blob's delivery path, or structurally
  reference its companion asset document?*
  """

  import Ecto.Query, warn: false

  require Logger

  alias Barkpark.Content.Document
  alias Barkpark.Content.Query
  alias Barkpark.Media.Storage.MediaFile
  alias Barkpark.Repo

  # The refusal names referrers so the operator can go fix them. Naming all of
  # them could be thousands of ids on a logo; the count is exact and the list is
  # a sample, and the envelope says which is which.
  @sample_limit 20

  # `textual_rows/2` stops here: a logo on more pages than this is listed from
  # its first 1000 referring rows, by doc_id.
  @rows_limit 1000

  @doc """
  The delivery path a document would carry for this blob: `/media/files/<path>`.

  This is the exact prefix `MediaController.serve/2` is routed on
  (`get("/files/*path", MediaController, :serve)`), so it is the string an author
  or an editor pastes into a block.
  """
  def delivery_path(%MediaFile{path: path}) when is_binary(path), do: "/media/files/" <> path
  def delivery_path(path) when is_binary(path), do: "/media/files/" <> path

  @doc """
  Draft or published documents whose `content` JSON contains this blob's
  delivery path, OR whose schema `image`/`file` field structurally `_ref`s the
  blob's companion `mediaAsset` document (task-5f6e7ae324334044 — see the
  moduledoc's "one shape the textual scan cannot see").

  Returns `%{count: non_neg_integer(), sample: [map()]}` — `count` is the exact
  number of referring documents, `sample` at most #{@sample_limit} of
  them as `%{doc_id:, type:, dataset:, title:}`.

  A blob with no `path` cannot be referenced by URL, but CAN still be
  referenced structurally (its companion asset document exists independently
  of whether the blob's own `path` is set) — so the nil-path arm still runs
  the structural lookup rather than short-circuiting to zero.
  """
  # @canonical capability:media-where-used aka:where-used,media references,orphan blob,referenced?,referrers,silent erasure,media delete guard doc:docs/cards/search-media.md
  def referrers(file_or_path)

  def referrers(%MediaFile{path: nil} = file),
    do: merge_censuses(%{count: 0, sample: []}, structural_referrers(file))

  # A MediaFile carries its tenant: the TEXTUAL census is confined to THAT
  # workspace (plus the shared NULL-workspace layer) — see
  # `scope_to_owner_tenant/2`. The structural census is confined to the blob's
  # own DATASET instead (see the moduledoc) — a different axis, so both run
  # and their hits are merged into one census.
  def referrers(%MediaFile{} = file),
    do:
      merge_censuses(
        file |> delivery_path() |> scan(Map.get(file, :workspace_id)),
        structural_referrers(file)
      )

  # A bare path has no tenant, no blob id and no dataset to resolve a
  # companion asset document from — the legacy all-tenant TEXTUAL-only read.
  def referrers(path) when is_binary(path), do: path |> delivery_path() |> scan(nil)

  @doc """
  `referrers/1` for many blobs in one pass: `%{file.id => census}`, one entry
  per file, each census the shape `referrers/1` answers.

  The media delete-many door asks this (task-597c98acab512fbf). Asked one blob
  at a time, the census cost two sequential scans of every draft and published
  document's content as text plus one query per schema type, and the door and
  the in-transaction recheck each paid it: about 2 s per file over 20,000
  documents locally and 3.6 s per file on a 2 vCPU test VM. Here the textual
  half is one scan per workspace for the whole list (`textual_many/1`) and the
  structural half is one query per schema type per dataset
  (`Content.Query.list_reference_holders_many/3`).
  """
  def referrers_many([]), do: %{}

  def referrers_many(files) when is_list(files) do
    files = Enum.uniq_by(files, & &1.id)
    textual = textual_many(files)
    structural = structural_many(files)
    empty = %{count: 0, sample: []}

    Map.new(files, fn file ->
      {file.id,
       merge_censuses(Map.get(textual, file.id, empty), Map.get(structural, file.id, empty))}
    end)
  end

  # One scan per workspace for every blob in the list. A document matches blob
  # P when its content text contains "/media/files/P", the containment
  # `scan/3` tests with LIKE. Testing one LIKE per blob per row cost one pass
  # over every row's text per blob: 100 blobs over 20,000 documents took
  # 10.8 s. Instead each row's text is split once on "/media/files", and the
  # row holds P when a piece after a split starts with "/P". That is the same
  # test: "/media/files" cannot overlap itself, so the split finds every
  # occurrence, and the piece after an occurrence runs to the next one, which
  # cannot cut P short unless P itself contains "/media/files". Such a path is
  # never minted, and if one exists it takes `scan/3` on its own. The `strpos`
  # filter keeps rows with no delivery URL out of the split. Same row filters
  # and tenant scope as `scan/3`.
  defp textual_many(files) do
    {odd, plain} =
      files
      |> Enum.filter(&is_binary(&1.path))
      |> Enum.split_with(&String.contains?(&1.path, "/media/files"))

    alone = Map.new(odd, &{&1.id, scan(delivery_path(&1), Map.get(&1, :workspace_id))})

    plain
    |> Enum.group_by(&Map.get(&1, :workspace_id))
    |> Enum.reduce(alone, fn {workspace_id, group}, acc ->
      paths = Enum.map(group, &("/" <> &1.path))
      by_index = group |> Enum.with_index(1) |> Map.new(fn {file, i} -> {i, file.id} end)

      candidates =
        from(d in Document,
          where: d.status in ["published", "draft"],
          # The blob's own companion mediaAsset document is not a referrer; see
          # `scan/3`.
          where: d.type != "mediaAsset",
          where: fragment("strpos((?)::text, '/media/files/') > 0", d.content),
          select: %{
            row_id: d.id,
            doc_id: d.doc_id,
            type: d.type,
            dataset: d.dataset,
            title: d.title,
            hits:
              fragment(
                """
                ARRAY(SELECT DISTINCT p.i::int
                      FROM unnest(string_to_array((?)::text, '/media/files')) WITH ORDINALITY AS s(piece, n)
                      JOIN unnest(?::text[]) WITH ORDINALITY AS p(path, i)
                        ON s.n > 1 AND starts_with(s.piece, p.path))
                """,
                d.content,
                type(^paths, {:array, :string})
              )
          }
        )
        |> scope_to_owner_tenant(workspace_id)

      rows =
        from(c in subquery(candidates), where: fragment("cardinality(?) > 0", c.hits))
        |> Repo.all(timeout: :timer.seconds(60))

      Enum.reduce(rows, acc, fn row, acc ->
        doc = Map.delete(row, :hits)

        Enum.reduce(row.hits, acc, fn i, acc ->
          Map.update(acc, Map.fetch!(by_index, i), %{count: 1, sample: [doc]}, fn census ->
            sample =
              if length(census.sample) < @sample_limit,
                do: census.sample ++ [doc],
                else: census.sample

            %{count: census.count + 1, sample: sample}
          end)
        end)
      end)
    end)
  end

  # The structural half of `referrers/1` for many blobs: one pass per dataset
  # and tenancy scope, through `Content.Query.list_reference_holders_many/3`.
  # A blob with neither a companion asset document nor a Sanity id has nothing
  # to match, as in `structural_referrers/1`.
  defp structural_many(files) do
    files
    |> Enum.reject(&is_nil(&1.id))
    |> Enum.group_by(&{&1.dataset, MediaFile.scope_opts(&1)})
    |> Enum.reduce(%{}, fn {{dataset, scope}, group}, acc ->
      asset_docs = Barkpark.Media.asset_docs_for_files(group, dataset, scope)

      targets =
        Enum.flat_map(group, fn file ->
          asset_doc = Map.get(asset_docs, to_string(file.id))
          patterns = sanity_ref_patterns(file)

          case {asset_doc, patterns} do
            {nil, []} ->
              []

            {nil, _} ->
              [{file.id, "asset-" <> to_string(file.id), patterns}]

            {doc, _} ->
              [{file.id, Barkpark.Content.published_id(doc.doc_id), patterns}]
          end
        end)

      ctx = %Barkpark.Content.CallerContext{
        principal_type: :api_token,
        is_admin: true,
        roles: ["admin"]
      }

      targets
      |> Barkpark.Content.Query.list_reference_holders_many(
        dataset,
        [caller_context: ctx] ++ scope
      )
      |> Enum.reduce(acc, fn {file_id, rows}, acc ->
        sample =
          Enum.map(rows, fn row ->
            %{
              row_id: Map.get(row, :id),
              doc_id: row.doc_id,
              type: row.type,
              dataset: dataset,
              title: row.title
            }
          end)

        Map.put(acc, file_id, %{count: length(sample), sample: Enum.take(sample, @sample_limit)})
      end)
    end)
  end

  @doc """
  The textual census of `file` over documents NOT in `leaving`, a query of the
  `documents.id`s about to be deleted with it. A dataset delete asks this: the
  structural half is same-dataset only, so it leaves with the dataset.
  """
  def referrers_outside(%MediaFile{} = file, %Ecto.Query{} = leaving),
    do:
      scan(delivery_path(file), Map.get(file, :workspace_id), fn query ->
        where(query, [d], d.id not in subquery(leaving))
      end)

  @doc """
  True when at least one draft or published document references the blob.
  """
  def referenced?(file_or_path), do: referrers(file_or_path).count > 0

  # TENANT, NOT DATASET (task-00a41cec5455bc91). The scan stays cross-DATASET on
  # purpose (moduledoc: the blob keyspace is flat), but it used to be
  # cross-WORKSPACE too: a `DELETE` from workspace A answered its 409 with the
  # doc ids, types and titles of ANOTHER tenant's pages that hotlinked the blob's
  # public URL, and that tenant's reference counted toward — and blocked — A's
  # delete of its own blob. The census now covers the blob's own workspace plus
  # the shared NULL-workspace layer (`scope_to_workspace_including_global/3`, the
  # canonical clause; a nil workspace keeps the legacy all-tenant read).
  defp scope_to_owner_tenant(query, workspace_id) do
    # global-read: a delete GUARD, not a content read. A blob with a workspace is narrowed to it; a legacy NULL-workspace blob keeps the pre-existing all-tenant census so it can never become LESS guarded than before.
    Barkpark.Content.Scope.scope_to_workspace_including_global(query, workspace_id, nil)
  end

  # A struct with no `id` (e.g. a caller re-probing the textual scan alone
  # after the real row was already deleted — `%MediaFile{path: file.path}`,
  # pre-existing in delete_file_where_used_policy_test.exs) has no blob id to
  # resolve a companion asset document from at all.
  defp structural_referrers(%MediaFile{id: nil}), do: %{count: 0, sample: []}

  # task-5f6e7ae324334044 — the structural half: does any document (draft OR
  # published) in the blob's own dataset hold a schema image/file field whose
  # `{"asset": {"_ref": ...}}` names this blob's companion `mediaAsset`
  # document?
  #
  # Admin/full-visibility context on purpose: this is an internal delete-guard
  # read, not a client-facing one, and it must see a PRIVATE image/file field's
  # reference exactly as readily as a public one — the blob is just as
  # unrecoverable either way.
  #
  # DRAFTS COUNT HERE — and, as of task-992eae89fc73b97e, in `scan/2` too, so
  # this is no longer an asymmetry between the two halves. Deleting a blob a
  # draft references is the SAME unrecoverable data loss as deleting one a
  # published page references.
  #
  # The blob's OWN tenancy scope rides into the backlinks read
  # (task-fe13ea62be4a69e6). Without it `resolve_read_dataset_id/2` falls back
  # to the Default project, and when that project holds a dataset of the same
  # name (guerrilla's `e2e-freeform`) the schema catalog and the documents are
  # both pinned to ITS dataset id: no `post` schema, no referrers, and a scoped
  # delete answered 200 over live `_ref`s.
  defp structural_referrers(%MediaFile{} = file) do
    scope = MediaFile.scope_opts(file)

    case structural_target(file) do
      nil ->
        %{count: 0, sample: []}

      {target, patterns} ->
        ctx = %Barkpark.Content.CallerContext{
          principal_type: :api_token,
          is_admin: true,
          roles: ["admin"]
        }

        rows =
          Barkpark.Content.Query.list_reference_holders(
            target,
            file.dataset,
            [caller_context: ctx, asset_ref_patterns: patterns] ++ scope
          )

        sample =
          rows
          |> Enum.map(fn row ->
            %{
              row_id: Map.get(row, :id),
              doc_id: row.doc_id,
              type: row.type,
              dataset: file.dataset,
              title: row.title
            }
          end)

        %{count: length(sample), sample: Enum.take(sample, @sample_limit)}
    end
  end

  @doc """
  What a schema image/file field holds when it shows this blob:
  `{asset_doc_id, sanity_ref_patterns}`, or `nil` when there is nothing to
  match (no companion asset document and no Sanity id).

  The upload mints the companion as a DRAFT (`drafts.asset-…`) while a field
  holds the bare `asset-…`; `list_reference_holders/3` matches the published
  id, so the id is normalised here. A blob with no companion (a bare import)
  still has its Sanity ids to match. The companion is found under the blob's
  OWN tenancy scope (task-fe13ea62be4a69e6).
  """
  def structural_target(%MediaFile{id: nil}), do: nil

  def structural_target(%MediaFile{} = file) do
    asset_doc =
      Barkpark.Media.asset_doc_for_file(file, file.dataset, MediaFile.scope_opts(file))

    case {asset_doc, sanity_ref_patterns(file)} do
      {nil, []} -> nil
      {nil, patterns} -> {"asset-" <> to_string(file.id), patterns}
      {doc, patterns} -> {Barkpark.Content.published_id(doc.doc_id), patterns}
    end
  end

  # task-bace4f482af160a9 — the Sanity-form ids this blob is ALSO served under
  # (`Media.SanityAsset` resolves `source_id` first, then the sha1 in
  # `image-<sha1>-<w>x<h>-<ext>` / `file-<sha1>-<ext>`), as SQL LIKE patterns.
  # The LiveView save rewrites `asset-<uuid>` into the image form
  # (`ImageMetadata.backfill/3`) and a Sanity import keeps Sanity's ids, so a
  # field holding one of these shows this blob. Any size and extension count:
  # the id names the bytes Sanity saw, not the stored re-encode. Over-matching
  # only makes the guard stricter.
  @doc false
  # Public for `Content.Graph.backlinks/2`, which lists the same holders for
  # the blob's companion asset document (task-bace4f482af160a9, criterion 3).
  def sanity_ref_patterns(%MediaFile{} = file) do
    source =
      if is_binary(file.source_id) and file.source_id != "",
        do: [like_literal(file.source_id)],
        else: []

    sha =
      if is_binary(file.sha1) and Regex.match?(~r/\A[0-9a-f]{40}\z/, file.sha1),
        do: ["image-#{file.sha1}-%", "file-#{file.sha1}-%"],
        else: []

    Enum.uniq(source ++ sha)
  end

  defp like_literal(s), do: String.replace(s, ~r/[\\%_]/, "\\\\\\0")

  # Unions the textual and structural censuses by `doc_id`. Each half's `count`
  # is exact on its OWN query; de-duping a document hit by BOTH (a raw URL
  # pasted into one field while another field also holds a structural `_ref`
  # to the same blob) is only possible within the two capped samples — the
  # same honest-approximation the pre-existing `sampleTruncated` flag already
  # accepts for a count past `@sample_limit`. In practice a document uses one
  # embed style per field, so an overlap big enough to matter is the rare
  # case, not the modeled one.
  defp merge_censuses(%{count: 0, sample: []}, structural), do: structural
  defp merge_censuses(textual, %{count: 0, sample: []}), do: textual

  defp merge_censuses(%{count: c1, sample: s1}, %{count: c2, sample: s2}) do
    merged_sample = (s1 ++ s2) |> Enum.uniq_by(& &1.doc_id) |> Enum.take(@sample_limit)
    overlap = length(s1) + length(s2) - length(Enum.uniq_by(s1 ++ s2, & &1.doc_id))

    %{count: max(c1 + c2 - overlap, length(merged_sample)), sample: merged_sample}
  end

  defp scan(url, workspace_id, narrow \\ & &1) do
    query =
      url
      |> scan_query(workspace_id, narrow)
      |> select([d], %{
        row_id: d.id,
        doc_id: d.doc_id,
        type: d.type,
        dataset: d.dataset,
        title: d.title
      })

    count = Repo.aggregate(query, :count)
    sample = Repo.all(from(q in subquery(query), limit: @sample_limit))

    %{count: count, sample: sample}
  end

  # The textual scan's rows, before any select: `scan/3` counts and samples
  # them, `textual_rows/4` hands the caller's own to `Media.Usage`.
  defp scan_query(url, workspace_id, narrow) do
    # `content::text LIKE '%<url>%'` — a containment test against the rendered
    # JSON. `url` is a server-built string (a literal prefix plus the row's own
    # stored `path`), never caller text, but it is still bound as a PARAMETER so
    # a path containing `%` or `_` cannot widen the match: `like_escape/1` neuters
    # both wildcards and the query declares its own ESCAPE character.
    pattern = "%" <> like_escape(url) <> "%"

    from(d in Document,
      where: d.status in ["published", "draft"],
      # task-992eae89fc73b97e — excludes the blob's OWN companion mediaAsset
      # document. Every upload's `Assets.create_draft/1` stamps
      # `content.fileInfo.url` with this blob's OWN delivery path, and a
      # mediaAsset row is ALWAYS a draft (never published) — so widening
      # this scan to drafts made every blob with a companion asset doc
      # match ITSELF, one false "referrer" that is really just the blob
      # describing its own metadata, never a reader- or editor-visible use.
      where: d.type != "mediaAsset",
      where: fragment("(?)::text LIKE ? ESCAPE '\\'", d.content, ^pattern)
    )
    |> scope_to_owner_tenant(workspace_id)
    |> narrow.()
  end

  @doc "The most textual uses `textual_rows/4` returns."
  def rows_limit, do: @rows_limit

  @doc """
  The textual scan's documents in `dataset` that the caller behind `opts` may
  read and that `keep` accepts, at most #{@rows_limit}: `{documents, truncated}`.

  The caller's read scope (`Content.Query.scope_as_id_read/3`: dataset,
  workspace and project, owner-scoped rows, grants, private schemas) is part of
  the SQL, on top of the blob's own workspace fence, so a row the caller cannot
  read is never fetched. `keep` takes one page of documents and returns the
  ones to count (`Media.Usage` drops a use that sits only in a field the caller
  may not read). The scan reads pages of #{@rows_limit + 1} in `doc_id` order
  and stops once more than #{@rows_limit} rows have passed `keep`, or the
  matches run out. No other bound: a page bound would make `truncated` depend
  on how many rows `keep` dropped. So the cap and `truncated` count only kept
  rows. The delete guard's `scan/3` is not this query: it still counts every
  referrer.
  """
  def textual_rows(%MediaFile{path: path} = file, dataset, opts, keep)
      when is_binary(path) and is_binary(dataset) do
    scoped =
      &(&1
        |> where([d], d.dataset == ^dataset)
        |> Barkpark.Content.Query.scope_as_id_read(dataset, opts))

    query =
      file
      |> delivery_path()
      |> scan_query(Map.get(file, :workspace_id), scoped)
      |> order_by([d], asc: d.doc_id, asc: d.id)
      |> limit(@rows_limit + 1)

    rows = kept_pages(query, nil, keep, [])
    {Enum.take(rows, @rows_limit), length(rows) > @rows_limit}
  end

  def textual_rows(%MediaFile{}, _dataset, _opts, _keep), do: {[], false}

  # Keyset pages on (doc_id, id): `id` breaks a tie should two rows in scope
  # share a doc_id, so no row is skipped or read twice.
  defp kept_pages(query, last, keep, kept) do
    page = query |> after_row(last) |> Repo.all()
    kept = kept ++ keep.(page)

    if length(kept) > @rows_limit or length(page) <= @rows_limit,
      do: kept,
      else: kept_pages(query, List.last(page), keep, kept)
  end

  defp after_row(query, nil), do: query

  defp after_row(query, %{doc_id: doc_id, id: id}),
    do: where(query, [d], d.doc_id > ^doc_id or (d.doc_id == ^doc_id and d.id > ^id))

  # LIKE metacharacters in the blob path would otherwise make the pattern match
  # MORE than the literal path — an over-broad match here means a refusal that
  # names documents which do not actually reference this blob.
  defp like_escape(value) do
    value
    |> String.replace("\\", "\\\\")
    |> String.replace("%", "\\%")
    |> String.replace("_", "\\_")
  end

  @doc """
  The 409 envelope a delete refuses with, naming the referrers the caller
  behind `opts` may read (`visible_census/2`).

  Rendered by the controllers directly (not through `FallbackController`) so the
  referrer census can ride in `details` — the envelope reuses the already-public
  `conflict` code, so no client's error branching changes.
  """
  def refusal_envelope(%MediaFile{} = file, %{count: _, sample: _} = census, opts)
      when is_list(opts) do
    %{count: count, sample: sample} = visible_census(census, opts)
    envelope(file, count, sample)
  end

  @doc """
  `census` as the caller behind `opts` may see it (task-29ef6d1ab344a01b).

  The census is the delete GATE's answer: it counts every document that uses
  the blob, in every project, dataset and for every owner, because a delete
  must refuse on any of them. The refusal hands `sample` back to the caller,
  so it keeps only the rows that caller can read: the same stored row (by its
  primary key, so a hidden row sharing a readable row's `doc_id` is not
  named) comes back from `Content.Query.get_documents_by_ids/3` under the
  caller's read `opts` (dataset, workspace and project, owner-scoped types,
  grants, private schemas), and, for a dataset-bound token
  (`opts[:bound_dataset]`), only rows of that dataset. A row the caller cannot
  read is never named, by title or by id. `count` stays the gate's count: the
  refusal itself already says the file is in use.
  """
  @spec visible_census(%{count: non_neg_integer(), sample: [map()]}, keyword()) ::
          %{count: non_neg_integer(), sample: [map()]}
  def visible_census(%{sample: sample} = census, opts) when is_list(opts) do
    {bound, read_opts} = Keyword.pop(opts, :bound_dataset)

    candidates =
      Enum.filter(sample, fn row ->
        is_binary(row.dataset) and not is_nil(Map.get(row, :row_id)) and
          (is_nil(bound) or row.dataset == bound)
      end)

    docs =
      candidates
      |> Enum.group_by(& &1.dataset, & &1.doc_id)
      |> Enum.flat_map(fn {dataset, ids} ->
        ids |> Query.get_documents_by_ids(dataset, read_opts) |> Map.values()
      end)

    caller = Barkpark.Content.BoundBodyQuery.caller(read_opts[:caller_context])
    titles = Barkpark.Content.Labels.reader_titles(docs, caller)

    sample =
      for row <- candidates, {:ok, title} <- [Map.fetch(titles, row.row_id)] do
        %{row | title: title}
      end

    %{census | sample: sample}
  end

  @doc """
  A census sample as it may leave the server: without the internal row key
  `visible_census/2` matches on.
  """
  @spec public_sample([map()]) :: [map()]
  def public_sample(sample) when is_list(sample), do: Enum.map(sample, &Map.delete(&1, :row_id))

  defp envelope(file, count, sample) do
    %{
      code: "conflict",
      message:
        "refusing to delete #{file.filename}: #{count} " <>
          "#{if count == 1, do: "document references", else: "documents reference"} " <>
          "#{delivery_path(file)}. Deleting it would blank the media in " <>
          "#{if count == 1, do: "that document", else: "those documents"} behind a 200 " <>
          "receipt, and the blob, its renditions and its CDN copy are not recoverable. " <>
          "Remove the reference(s) first, or repeat the request with ?force=true to " <>
          "delete anyway.",
      details: %{
        path: delivery_path(file),
        referencedByCount: count,
        referencedBy: public_sample(sample),
        sampleTruncated: count > length(sample),
        override: "force=true"
      }
    }
  end

  @doc """
  Whether the caller explicitly opted out of the guard (`?force=true`).

  Only the literal strings `"true"` and `"1"` count. Anything else — including
  the mere PRESENCE of the parameter — leaves the guard armed, so a stray
  `?force=` in a copied URL cannot disarm an irreversible delete.
  """
  def forced?(params) when is_map(params), do: Map.get(params, "force") in ["true", "1"]
  def forced?(_), do: false

  @doc """
  The WITNESS an override leaves behind (task-ef676cfc88e71fae).

  `forced?/1` disarms an IRREVERSIBLE delete, and the guard used to answer it by
  skipping the census entirely: nothing logged, and a 200 receipt byte-identical
  to an unforced delete of an unreferenced blob. So the store kept a hole with no
  record that a human was told about the references and proceeded anyway, and
  whoever investigated the broken image later concluded "it was unreferenced when
  it was deleted" — the exact opposite of what happened.

  Called on the forced branch BEFORE `Media.delete_file/2` (the point of no
  return). It runs the same census the unforced branch runs, emits it at WARNING
  level, and returns the receipt fields the controller merges into its 200 so the
  CALLER's own log records the choice too.

  Deliberately logs IDENTIFIERS ONLY — the blob path, the referrer count, the
  sampled `doc_id`s and the actor label. The census is cross-dataset by design
  and includes the shared NULL-workspace layer (see `scan/2`), so logging
  document TITLES or bodies here would still spill content beyond the deleting
  dataset into a shared log file.

  Returns `%{forced: true, referencedByCount: count}`.
  """
  def witness_forced_delete(conn, %MediaFile{} = file),
    do: witness_forced_delete(conn, file, referrers(file))

  @doc """
  `witness_forced_delete/2` with the census already taken, so the delete-many
  door can witness every forced file from one `referrers_many/1` pass.
  """
  def witness_forced_delete(conn, %MediaFile{} = file, %{count: count, sample: sample}) do
    doc_ids = Enum.map(sample, & &1.doc_id)

    Logger.warning(
      "media force-delete override: path=#{delivery_path(file)} " <>
        "filename=#{file.filename} referrers=#{count} " <>
        "doc_ids=#{format_doc_ids(doc_ids, count)} actor=#{actor_label(conn)}"
    )

    %{forced: true, referencedByCount: count}
  end

  defp format_doc_ids([], _count), do: "none"

  defp format_doc_ids(ids, count) do
    joined = Enum.join(ids, ",")
    if count > length(ids), do: joined <> ",…(#{count - length(ids)} more)", else: joined
  end

  # LOG-ONLY attribution, read by the operator, never compared. The lock stamp
  # (`checkedOutBy`) is a different thing: `Media.Storage.Actor`, which names an
  # account by "user:<id>", never by email (task-36a302b2e981d5e1).
  defp actor_label(%{assigns: assigns}) do
    case assigns[:api_token] do
      %{label: label} when is_binary(label) and label != "" ->
        label

      _ ->
        case assigns[:current_user] do
          %{email: email} when is_binary(email) and email != "" -> email
          _ -> "api"
        end
    end
  end

  defp actor_label(_), do: "api"
end
