defmodule Barkpark.Content.Query do
  @moduledoc """
  Document read surface — list / fetch / filter / order / perspective.

  The heaviest read fan-in in `Barkpark.Content`: `list_documents/3`,
  `get_document/4`, `get_documents_by_ids/3`, and `fetch_doc_with_draft/4` plus
  the private filter-op / order / perspective query builders. All reads are
  scoped by the P0 leak guard — `scope_to_dataset/3` + `scope_to_workspace*` —
  so a query can never surface another workspace's row even when two workspaces
  share a dataset string.

  Extracted from `Barkpark.Content` (concern B); the parent keeps a thin
  delegating facade for the four public reads so every external caller still
  calls `Barkpark.Content.<fn>` unchanged.

  Reads `Repo` + `Document`. Scope resolution (`resolve_read_dataset_id/2`) is
  borrowed through the facade until the scope concern (K) is itself extracted —
  the private `scope_to_dataset/3` query helper below is byte-identical to the
  facade's private copy, so behaviour is unchanged.
  """

  import Ecto.Query
  alias Barkpark.Repo
  alias Barkpark.Content.{Document, DraftId, Query.DraftShadow, Schema, TagDocsPage, Today}

  import Barkpark.Content.Scope,
    only: [
      scope_to_workspace_or_global: 3,
      scope_to_owner: 2,
      maybe_scope_to_grants: 2
    ]

  # The public page bounds, named so `list_documents/3`, `list_documents_page/3`
  # and the HTTP layer that echoes them back cannot drift apart.
  @max_limit 1000

  # Whole-corpus bound for `collect_corpus_documents/3` — the in-memory fold
  # read behind the drafts graph. Twenty times the `@max_limit` page, matching
  # the (page_size 1000 x max_pages 20) budget the per-type OFFSET walk it
  # replaces carried, but applied ONCE to the whole corpus rather than to each
  # type: peak memory is now bounded by one number instead of by
  # (types x pages).
  @corpus_limit 20_000
  @max_offset 100_000

  @doc """
  List documents by type and dataset.

  Options:
    - `:perspective`  — `:published`, `:drafts`, or `:raw` (default `:raw`)
    - `:filter_map`   — map of field=>value filters, e.g. `%{"status" => "draft"}`
    - `:limit`        — max rows returned (default 100, max 1000, min 1)
    - `:offset`       — rows to skip (default 0, max 100_000 — beyond the cap the page is empty)
    - `:order`        — `:updated_at_desc` (default), `:updated_at_asc`,
                        `:created_at_desc`, `:created_at_asc`
    - `:collation`    — `nil` (default: the database collation) or one of
                        `order_collations/0`; applies to text field order terms
    - `:content_keys` — `nil` (default: all of `content`) or the top-level
                        content keys to read; each document's `content` then
                        holds only those of them it has. `{:named_in, text}`
                        reads every top-level key whose name occurs anywhere
                        in `text`, for a caller that knows which text names
                        the keys it reads but not the keys a document holds

  `:drafts` merges draft/published pairs in SQL (`DISTINCT ON`) before `limit`
  and `offset`, and judges a filter on the draft when there is one (`DraftShadow`).

  Tenancy scoping (Wave 1 hard boundary):
    - `:workspace_id` — scope reads to a single workspace (nil = unscoped /
                        pre-tenancy back-compat).
    - `:project_id`   — further narrow to a single project (requires
                        `:workspace_id`; nil = workspace-wide).

  The workspace/project filter is applied IN ADDITION TO the dataset-string
  filter via `Barkpark.Content.Scope.scope_to_workspace_or_global/3` — the
  function this actually calls. A real workspace id narrows by equality, and an
  empty scope from an HTTP conn (`:shared_only`, the
  `ScopeHelpers.scope_opts/1` sentinel) narrows to the shared
  `workspace_id IS NULL` layer, because the `_or_global` catch-all delegates to
  `scope_to_workspace/3`, which owns both of those arms.

  The `nil` arm is the one that differs and the reason the name matters: on
  `_or_global` a nil `:workspace_id` is an EXPLICIT global read (every tenant),
  NOT the fail-closed `where: false` of `scope_to_workspace/3` — which is
  exactly the back-compat the `nil = unscoped` note above describes.

  The sentinel covers LESS than its name suggests:
  `BarkparkWeb.ScopeHelpers.scope_opts/1` picks its mode by CARRIER, so a
  `%Plug.Conn{}` gets `:shared_only` but a `%Phoenix.LiveView.Socket{}` /
  `%Phoenix.Socket{}` gets `:legacy`, whose `put_workspace_scope/3` clause
  OMITS the key and lands on the nil arm above. A socket-borne read is
  therefore NOT covered by the sentinel and must be cleared on its own.
  """
  def list_documents(type, dataset, opts \\ []) do
    limit = opts |> Keyword.get(:limit, 100) |> min(@max_limit) |> max(1)

    run_page(type, dataset, opts, limit)
  end

  @doc """
  One page of `list_documents/3`, plus an EXACT answer to "is there more?".

  Returns `{documents, has_more}`. `documents` is the same page
  `list_documents/3` returns for the same opts; `has_more` is `true` when at
  least one further row exists past this page.

  WHY IT EXISTS. `list_documents/3` returns a bare list, so an exhausted page
  and a truncated one are indistinguishable — a caller reading `count == limit`
  cannot tell a type holding exactly `limit` rows from one holding a million.
  Since the default page is 100 rows, every type past 100 documents silently
  truncated for every consumer that did not know to ask for a separate count.

  HOW. It reads `limit + 1` rows and reports whether the extra one
  materialised, then drops it. That is an exact answer for the price of one
  extra row — no `COUNT` over the filtered set (`count_documents/3` remains the
  right call when the caller wants the actual total, which is strictly more
  expensive). The probe reads `limit + 1` through the internal path
  deliberately, so a caller can still ask for the full @max_limit page and get
  a truthful `has_more` — clamping the probe would pin `has_more` to false at
  exactly the page size where truncation is most likely.
  """
  @spec list_documents_page(String.t(), String.t(), keyword()) :: {[struct()], boolean()}
  def list_documents_page(type, dataset, opts \\ []) do
    limit = opts |> Keyword.get(:limit, 100) |> min(@max_limit) |> max(1)

    rows = run_page(type, dataset, opts, limit + 1)

    {Enum.take(rows, limit), length(rows) > limit}
  end

  # The shared body of `list_documents/3` and `list_documents_page/3`. `limit`
  # arrives ALREADY resolved so the probe read can exceed the public @max_limit
  # by exactly one row; every other bound is applied here.
  defp run_page(type, dataset, opts, limit) do
    perspective = Keyword.get(opts, :perspective, :raw)
    filter_map = Keyword.get(opts, :filter_map, %{})
    offset = opts |> Keyword.get(:offset, 0) |> max(0) |> min(@max_offset)
    order = opts |> Keyword.get(:order, :updated_at_desc) |> with_collation(opts[:collation])

    keys = Keyword.get(opts, :content_keys)
    base = base_query(type, dataset, filter_map, opts)

    cond do
      field = opts[:collapse] ->
        type
        |> collapsed_query(dataset, opts, field)
        |> list_linear(:raw, order, limit, offset, keys)

      perspective == :drafts ->
        list_with_drafts_merged(base, order, limit, offset, keys)

      true ->
        list_linear(base, perspective, order, limit, offset, keys)
    end
  end

  # `:content_keys` reads only the named top-level keys of `content`, from one
  # decompressed copy of the stored value, so Postgres sends and Postgrex
  # decodes only them. A product on the gyldendal-no catalogue holds about
  # 6 kB of content; a page of 200 cost about 1 ms a row to read and render
  # whatever `?fields=` kept, 0.07 ms a row for a 0.5 kB themaCode.
  #
  # The select names every column but `content`. A `select_merge` of `content`
  # over the whole row kept `d.content` in the select list as well, so
  # Postgres still sent each whole value and Postgrex still decoded it, and
  # then the projection replaced it.
  @row_fields_but_content Document.__schema__(:fields) -- [:content]

  defp select_content_keys(query, nil), do: query

  # `{:named_in, text}`: every top-level key whose name is a substring of
  # `text`. A Studio desk row reads only the paths its schema's `list_preview`
  # names, and every key such a path starts from is spelled out in that spec,
  # so the spec's text keeps every key the row reads, and maybe a few more.
  # A long article holds about 17 kB of content; a desk page of 100 read and
  # decoded all of it to show a title and a date.
  # A stored value that is not an object comes back as stored, as a full read
  # returns it.
  defp select_content_keys(query, {:named_in, text}) when is_binary(text) do
    select(query, [d], %{
      struct(d, ^@row_fields_but_content)
      | content:
          type(
            fragment(
              "(SELECT CASE WHEN jsonb_typeof(s.c) = 'object' THEN (SELECT coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) FROM jsonb_each(s.c) AS e WHERE strpos(?, e.key) > 0) ELSE s.c END FROM (SELECT ? #> '{}' AS c OFFSET 0) AS s)",
              type(^text, :string),
              d.content
            ),
            :map
          )
    })
  end

  defp select_content_keys(query, keys) when is_list(keys) do
    select(query, [d], %{
      struct(d, ^@row_fields_but_content)
      | content:
          type(
            fragment(
              "(SELECT coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) FROM (SELECT ? #> '{}' AS c OFFSET 0) AS s, jsonb_each(CASE WHEN jsonb_typeof(s.c) = 'object' THEN s.c ELSE '{}'::jsonb END) AS e WHERE e.key = ANY(?))",
              d.content,
              type(^keys, {:array, :string})
            ),
            :map
          )
    })
  end

  @doc """
  Walk EVERY document matching the query, paging past the 1000-row `:limit`
  cap that `list_documents/3` clamps to, and say out loud when the walk was
  cut short.

  `list_documents/3` clamps `:limit` to 1000 and returns a BARE LIST, so a
  caller holding 1000 rows cannot tell "that is the whole corpus" from "there
  are 3,000 more". Every corpus-walker that must see the WHOLE corpus — a
  rebuild, a backfill, an export, a graph fold — needs this instead.

  Returns `{documents, truncated}`:

    - `{docs, nil}`  — the walk terminated on a SHORT page: the corpus is
                       exhausted and `docs` is all of it.
    - `{docs, :cap}` — every page came back full and `:max_pages` stopped the
                       loop. `docs` is a PREFIX of the corpus, honestly
                       labelled; the caller must not report it as complete.

  Options are `list_documents/3`'s, plus:

    - `:page_size` — rows per page (default 1000, the server cap).
    - `:max_pages` — bound on the walk (default 1000 pages = 1M rows). The
                     loop is bounded on purpose: an unbounded walk over a
                     corpus that grows during the walk cannot terminate.

  THE LAW (mirrors `web/lib/paginate.ts` `collectAllPages`, the canonical
  remedy on the JS side — same shape, deliberately):

    - request pages of `page_size` rows, advancing `offset` by the RAW page
      length, so the cursor never stalls;
    - a SHORT page (fewer than `page_size` rows) terminates the walk — that is
      the honest end of the corpus;
    - the walk is BOUNDED by `max_pages`; if every page comes back full the cap
      stops the loop and `:cap` says so, rather than a silent prefix.

  Paging is sound to page over: both `list_linear/5` and
  `list_with_drafts_merged/4` append `asc: d.id` as a final unique tiebreaker,
  so the sort is TOTAL and LIMIT/OFFSET pages neither skip nor duplicate rows.
  """
  @spec collect_all_documents(String.t(), String.t(), keyword()) :: {[struct()], nil | :cap}
  def collect_all_documents(type, dataset, opts \\ []) do
    {page_size, opts} = Keyword.pop(opts, :page_size, @max_limit)
    {max_pages, opts} = Keyword.pop(opts, :max_pages, 1000)

    page_size = page_size |> min(@max_limit) |> max(1)
    list_opts = Keyword.drop(opts, [:limit, :offset])

    collect_pages(type, dataset, list_opts, page_size, max_pages, 0, 0, [])
  end

  # `list_documents/3` CLAMPS `:offset` to @max_offset (it does not error and it
  # does not return an empty page), so a walk that marched past the cap would
  # re-read the SAME page forever — full every time, so never short-circuiting —
  # and hand the caller duplicates. Stop at the cap instead and label it `:cap`:
  # ~101k rows is the real server ceiling for an offset walk, and a caller that
  # hits it must know its corpus is a prefix.

  defp collect_pages(_type, _dataset, _opts, _page_size, max_pages, page, _offset, acc)
       when page >= max_pages do
    {finish(acc), :cap}
  end

  defp collect_pages(type, dataset, opts, page_size, max_pages, page, offset, acc) do
    batch = list_documents(type, dataset, opts ++ [limit: page_size, offset: offset])
    acc = [batch | acc]
    next_offset = offset + length(batch)

    cond do
      # Short page — the honest end of the corpus.
      length(batch) < page_size -> {finish(acc), nil}
      # The next read would be clamped back onto a page we have already taken.
      next_offset > @max_offset -> {finish(acc), :cap}
      # RAW advance: never advance by a post-filtered count.
      true -> collect_pages(type, dataset, opts, page_size, max_pages, page + 1, next_offset, acc)
    end
  end

  defp finish(acc), do: acc |> Enum.reverse() |> Enum.concat()

  @doc """
  Read a WHOLE dataset corpus for an in-memory fold — every document of every
  named `types`, drafts-merged, in ONE query per ACL class instead of one
  OFFSET page per type.

  ## Why this exists and `collect_all_documents/3` does not serve it

  `collect_all_documents/3` pages with `LIMIT/OFFSET` over
  `list_with_drafts_merged/4`, and that query is a `DISTINCT ON
  (regexp_replace(doc_id, '^drafts\.', ''))` subquery re-sorted by `updated_at
  DESC, id`. Neither sort key is indexed, so EVERY page re-sorts the ENTIRE
  type corpus TWICE, carrying the full `content` jsonb through the sort tuple.
  Total work is therefore QUADRATIC in the corpus (pages x corpus), and the
  outer sort spills to disk. Measured on an 8,000-document corpus
  (`EXPLAIN (ANALYZE, BUFFERS)`, page 6 of 8):

      Limit (actual time=70.158..70.255 rows=1000)
        Sort (actual time=69.764..70.122 rows=6000)
          Sort Key: s0.updated_at DESC, s0.id
          Sort Method: external merge  Disk: 2336kB
          -> Unique (actual rows=8001)
             -> Sort (actual rows=8001) Sort Method: quicksort  Memory: 2747kB

  — 8,001 rows sorted to return 1,000, once per page. The whole-request cost
  of `GET /v1/graph/:id?drafts=true` was 47 such reads (`Content.Graph`'s fold
  walked every schema in the dataset), 1,046 ms of 1,264 ms.

  A fold does not need ORDER and does not need OFFSET: it needs the set, once.
  So this reads it as ONE bounded `DISTINCT ON` — a single sort, no outer
  re-sort, no offset walk, no per-type multiplication.

  ## Options

    * `:limit` — hard bound on documents returned (default #{@corpus_limit}).
      Unlike `collect_all_documents/3`'s per-TYPE `max_pages` bound this is a
      WHOLE-CORPUS bound, so the caller's peak memory is bounded by one number
      rather than by (types x pages).
    * `:doc_ids` — read only rows whose `doc_id` is in this list, through
      the `(doc_id, type, dataset_id)` index. A caller that pages a large
      corpus reads its ids with `collect_corpus_slugs/3` and then one page of
      documents at a time, instead of holding every document at once.
    * `:owner_scoped` — when `true`, appends the row-ownership ACL
      (`scope_to_owner/2`) exactly as `base_query/4` does for an
      `owner_scoped: true` type. Callers holding the schema list MUST split
      their types by that flag and make one call per class; a mixed call would
      apply one type's ACL to another's rows.
    * `:perspective` — `:published` applies the SAME `doc_id NOT LIKE
      'drafts.%'` clause `list_linear/5` applies (`apply_perspective/2`), so a
      published-perspective corpus read is row-identical to the walk it
      replaces. Any other value (default) leaves the draft-preferred
      `DISTINCT ON` in place. The two are mutually exclusive by construction:
      with drafts excluded there is no draft twin left to prefer.
    * `:workspace_id` / `:project_id` / `:caller_context` — as `list_documents/3`.

  ## Identity

  `DISTINCT ON (type, regexp_replace(doc_id, '^drafts\.', ''))` — the `type`
  leg is LOAD-BEARING. Row identity is `(doc_id, type, dataset_id)`, so two
  different types may legitimately carry the same `doc_id`; distinct-ing on the
  slug alone would silently collapse `task/foo` and `paper/foo` into one row.
  The per-type reads this replaces could not make that mistake; this one must
  not either.

  Draft-preferred, same as `list_with_drafts_merged/4`: the `CASE WHEN doc_id
  LIKE 'drafts.%' THEN 0 ELSE 1 END` tiebreaker puts the draft twin first, so
  `DISTINCT ON` keeps it over its published twin.

  Returns `{documents, nil | :cap}` with the same contract as
  `collect_all_documents/3`: `nil` means the corpus is exhausted and `docs` is
  all of it; `:cap` means the bound stopped the read and `docs` is a PREFIX
  that must not be reported as complete.
  """
  @spec collect_corpus_documents([String.t()], String.t(), keyword()) ::
          {[Document.t()], nil | :cap}
  def collect_corpus_documents(types, dataset, opts \\ [])

  def collect_corpus_documents([], _dataset, _opts), do: {[], nil}

  def collect_corpus_documents(types, dataset, opts) when is_list(types) do
    types
    |> corpus_query(dataset, opts)
    |> corpus_read(opts)
  end

  @doc """
  The LIVE-EXTRACT SET: the documents whose edges cannot be trusted to the
  materialised `content_edges` table, and therefore must be re-extracted from
  their `content` on this request.

  Two clauses, and both are PREDICATES rather than lists — a list of "the
  special documents" is a snapshot that goes wrong the moment the corpus moves.

    1. `doc_id LIKE 'drafts.%'` — a draft twin. `content_edges` is
       published-only by construction (`EdgeProjector.Lifecycle` projects at
       `perspective: :published`), so a draft's edges are NOWHERE in it. This
       is the clause that makes the hybrid correct.

    2. `updated_at > :live_since` — THE PROJECTOR-LAG WINDOW. Projection is
       asynchronous and debounced: `ProjectorWorker` enqueues with
       `schedule_in: 5` seconds, dedups on `unique: [period: 30]` across
       `:available`/`:scheduled`/`:executing` (so a save inside that window
       rides an already-scheduled job that may predate it), runs on a
       concurrency-2 queue, and the DEFAULT op is a full per-scope REBUILD
       under a `timeout: 60_000` transaction. A document saved moments ago can
       therefore have stale edges, or none, and NOTHING in the schema says so —
       `content_edges` carries no per-document projection marker and
       `documents` has no `edges_projected_at`. A `doc.updated_at > max(its
       edges' updated_at)` detector would not close the hole either: a rebuild
       is delete-then-insert, so a document that SHOULD have edges and has none
       yet is indistinguishable from one that genuinely has none. The window is
       the honest instrument: it needs no marker and no migration, and it is a
       strict superset of "possibly not yet projected".

  Pass `:live_since` as a `DateTime`; omit it (or pass `nil`) to take clause 1
  alone. Same `{documents, nil | :cap}` contract, same identity model and same
  draft-preferred `DISTINCT ON` as `collect_corpus_documents/3`.
  """
  @spec collect_live_extract_documents([String.t()], String.t(), keyword()) ::
          {[Document.t()], nil | :cap}
  def collect_live_extract_documents(types, dataset, opts \\ [])

  def collect_live_extract_documents([], _dataset, _opts), do: {[], nil}

  def collect_live_extract_documents(types, dataset, opts) when is_list(types) do
    drafts_prefix = DraftId.drafts_prefix() <> "%"

    base = corpus_query(types, dataset, opts)

    base =
      case Keyword.get(opts, :live_since) do
        %DateTime{} = since ->
          where(base, [d], like(d.doc_id, ^drafts_prefix) or d.updated_at > ^since)

        _ ->
          where(base, [d], like(d.doc_id, ^drafts_prefix))
      end

    corpus_read(base, opts)
  end

  @doc """
  The corpus SLUG SET — every logical document id in scope, and NOT ONE BYTE OF
  `content`.

  The drafts graph needs this set to decide whether a plugin edge's target is a
  real document or a phantom, and that question is answered by MEMBERSHIP
  alone. Selecting `content` for it cost 810 ms over a 9,646-document corpus
  (241 MB decoded); selecting `doc_id` and `type` costs 56 ms. Measured, same
  corpus, same `DISTINCT ON`.

  Returns `{[%{doc_id: String.t(), type: String.t()}], nil | :cap}`.
  """
  @spec collect_corpus_slugs([String.t()], String.t(), keyword()) ::
          {[%{doc_id: String.t(), type: String.t()}], nil | :cap}
  def collect_corpus_slugs(types, dataset, opts \\ [])

  def collect_corpus_slugs([], _dataset, _opts), do: {[], nil}

  def collect_corpus_slugs(types, dataset, opts) when is_list(types) do
    types
    |> corpus_query(dataset, opts)
    |> select([d], %{doc_id: d.doc_id, type: d.type})
    |> corpus_read(opts)
  end

  @doc """
  The `documents.id` PKs of a scoped corpus, as a QUERY for use in a
  `subquery/1`.

  `content_edges` carries no tenancy columns — an edge is scoped by its
  endpoints — so the drafts graph's materialised arm scopes its read by asking
  "is this edge's SOURCE one of the documents this caller may read". Handing it
  this query rather than a hand-written `where` keeps ONE scoping pipeline:
  dataset, workspace/project, grants and (per class) the row-ownership ACL are
  applied by exactly the code every other corpus read uses.
  """
  @spec corpus_scope_ids_query([String.t()], String.t(), keyword()) :: Ecto.Query.t()
  def corpus_scope_ids_query(types, dataset, opts \\ []) when is_list(types) do
    types
    |> corpus_query(dataset, opts)
    |> select([d], d.id)
  end

  # The scoped, un-distincted base every corpus read shares. Mirrors
  # `base_query/4` minus the single-type `where` and the filter map: one type
  # list, the tenancy scope, the grant scope, and the row-ownership ACL when the
  # caller says this class of types opts into it.
  defp corpus_query(types, dataset, opts) do
    base =
      Document
      |> where([d], d.type in ^types)
      |> scope_to_dataset(dataset, opts)
      # global-read: corpus_query/3 is the corpus twin of base_query/4 (same module, line ~465, baselined fail-open) and MUST keep that nil-posture. Its three public callers — collect_live_extract_documents/3, collect_corpus_slugs/3 and corpus_scope_ids_query/3 — are reached only from Content.Graph.build_drafts_index/1, which threads :workspace_id straight out of BarkparkWeb.ScopeHelpers.scope_opts/1. Over HTTP that is ALWAYS a binary workspace id or the :shared_only sentinel (never nil), so this arm is unreachable from a request; nil arrives only from an internal caller or a Studio LiveView socket (ScopeHelpers' :legacy arm OMITS the key, and Studio.PaneBuilder then hands Graph.traverse/2 an empty scope keyword). Failing closed here would return zero rows to the Studio GraphView pane while its un-batched sibling base_query/4 kept reading globally over the very same opts.
      |> scope_to_workspace_or_global(
        Keyword.get(opts, :workspace_id),
        Keyword.get(opts, :project_id)
      )
      |> maybe_scope_to_grants(opts)

    base =
      if Keyword.get(opts, :owner_scoped, false),
        do: scope_to_owner(base, Keyword.get(opts, :caller_context)),
        else: base

    base =
      case Keyword.get(opts, :doc_ids) do
        ids when is_list(ids) -> where(base, [d], d.doc_id in ^ids)
        _ -> base
      end

    apply_perspective(base, Keyword.get(opts, :perspective, :raw))
  end

  # One read of `limit + 1`: the extra row is the honest truncation probe — it
  # is present exactly when the set is larger than the bound.
  defp corpus_read(base, opts) do
    limit = opts |> Keyword.get(:limit, @corpus_limit) |> max(1)

    rows =
      from(d in base,
        distinct: [
          d.type,
          fragment("regexp_replace(?, '^drafts\\.', '')", d.doc_id)
        ],
        order_by: [
          asc: d.type,
          asc: fragment("regexp_replace(?, '^drafts\\.', '')", d.doc_id),
          asc: fragment("CASE WHEN ? LIKE 'drafts.%' THEN 0 ELSE 1 END", d.doc_id)
        ],
        limit: ^(limit + 1)
      )
      |> Repo.all()

    if length(rows) > limit,
      do: {Enum.take(rows, limit), :cap},
      else: {rows, nil}
  end

  @doc """
  Count documents matching the same type / scope / filter / perspective as
  `list_documents`, ignoring `limit`/`offset` — the total a paginator needs.
  For `:drafts` the draft/published twins are merged (counted once), matching
  the list. Heavier than a page read (a `COUNT` over the filtered set), so the
  HTTP layer only runs it when the caller opts in via `?count=true`.
  """
  def count_documents(type, dataset, opts \\ []) do
    perspective = Keyword.get(opts, :perspective, :raw)
    filter_map = Keyword.get(opts, :filter_map, %{})
    base = base_query(type, dataset, filter_map, opts)

    case if(is_binary(opts[:collapse]), do: :collapse, else: perspective) do
      :collapse ->
        type |> collapsed_query(dataset, opts, opts[:collapse]) |> Repo.aggregate(:count)

      :drafts ->
        inner =
          from(d in base,
            distinct: fragment("regexp_replace(?, '^drafts\\.', '') COLLATE \"C\"", d.doc_id)
          )

        Repo.aggregate(from(d in subquery(inner)), :count)

      other ->
        base |> apply_perspective(other) |> Repo.aggregate(:count)
    end
  end

  @facet_value_limit 100

  @doc """
  Value counts and numeric range buckets over the set `count_documents/3`
  counts: same type, scope, filter and perspective, no limit or offset
  (task-8af256dcd8f17902).

    - `:facet_fields` — top-level content fields. A string, number or boolean
      counts its value, a reference its `_ref`, an array each distinct element
      once per document. At most #{@facet_value_limit} values per field,
      biggest first, ties by label.
    - `:facet_ranges` — `[{field, edges}]`, edges ascending `Decimal`s. A
      numeric value lands in `(-inf, e1)`, `[e1, e2)` … `[en, +inf)`; every
      bucket is listed, an empty one as 0. Non-numeric values are not counted.

  Returns `%{fields: %{field => [{label, count}]}, ranges: %{field => [count]}}`,
  the range counts in bucket order (`length(edges) + 1` of them).
  """
  @spec facet_counts(String.t(), String.t(), keyword()) :: %{fields: map(), ranges: map()}
  def facet_counts(type, dataset, opts \\ []) do
    fields = Keyword.get(opts, :facet_fields, [])
    ranges = Keyword.get(opts, :facet_ranges, [])

    # One spec per facet: the field, and for a range its edges as text.
    specs =
      Enum.map(fields, &{&1, nil}) ++
        Enum.map(ranges, fn {f, edges} -> {f, Enum.map_join(edges, ",", &Decimal.to_string/1)} end)

    rows = if specs == [], do: [], else: Repo.all(facet_query(type, dataset, opts, specs))

    %{
      fields:
        Map.new(fields, fn f -> {f, for({^f, false, label, n} <- rows, do: {label, n})} end),
      ranges:
        Map.new(ranges, fn {f, edges} ->
          counts = for {^f, true, b, n} <- rows, into: %{}, do: {String.to_integer(b), n}
          {f, for(i <- 0..length(edges), do: Map.get(counts, i, 0))}
        end)
    }
  end

  # ONE read of the matched set for every facet. Each matched row's `content`
  # is decompressed once and cut to the faceted keys, in a MATERIALIZED CTE:
  # every `content->key` on the stored value decompresses all of it again, and
  # an inlined cut is evaluated once per reference. Each spec then turns the
  # cut into labels: a value facet its distinct values, a range facet its
  # bucket number. A query per facet kind ran the filtered match once each.
  # `title` and `status` live in their own columns, not in `content` (the
  # writer promotes them), so the cut reads those two from the columns.
  defp facet_query(type, dataset, opts, specs) do
    keys = Enum.map(specs, &elem(&1, 0))

    cut =
      type
      |> matched_query(dataset, opts)
      |> select([d], %{
        c:
          fragment(
            "(SELECT coalesce(jsonb_object_agg(k, s.c -> k) FILTER (WHERE jsonb_exists(s.c, k)), '{}'::jsonb) FROM (SELECT ? #> '{}' AS c OFFSET 0) AS s, unnest(?::text[]) AS k) || jsonb_strip_nulls(jsonb_build_object('title', CASE WHEN 'title' = ANY(?) THEN ? END, 'status', CASE WHEN 'status' = ANY(?) THEN ? END))",
            d.content,
            type(^Enum.uniq(keys), {:array, :string}),
            type(^keys, {:array, :string}),
            d.title,
            type(^keys, {:array, :string}),
            d.status
          )
      })

    # One branch per spec over the cut, so a scalar value never pays for the
    # per-row array walk: scalars group directly, only array values go
    # through jsonb_array_elements, and a range groups its bucket number.
    # Measured on 10,200 products of ~7 kB: 76 ms p50 against 107 ms for one
    # lateral walk over every (row, spec) pair. The value and array branches
    # of one field are summed before the top values are kept.
    [first | rest] =
      Enum.flat_map(specs, fn
        {k, nil} -> [facet_scalar_branch(k), facet_array_branch(k)]
        {k, e} -> [facet_range_branch(k, e)]
      end)

    combined = Enum.reduce(rest, first, fn branch, acc -> union_all(acc, ^branch) end)

    ranked =
      from(u in subquery(combined),
        group_by: [u.field, u.range, u.label],
        select: %{
          field: u.field,
          range: u.range,
          label: u.label,
          count: type(sum(u.count), :integer),
          rank:
            over(row_number(),
              partition_by: [u.field, u.range],
              order_by: [desc: sum(u.count), asc: u.label]
            )
        }
      )

    from(r in subquery(ranked),
      where: r.rank <= @facet_value_limit,
      order_by: [asc: r.field, asc: r.range, asc: r.rank],
      select: {r.field, r.range, r.label, r.count}
    )
    |> with_cte("facet_rows", as: ^cut, materialized: true)
  end

  # A string, number or boolean value counts as itself, a reference its `_ref`.
  defp facet_scalar_branch(k) do
    labels =
      from(r in "facet_rows",
        where:
          fragment("jsonb_typeof(?->?) IN ('string', 'number', 'boolean', 'object')", r.c, ^k),
        select: %{
          x:
            fragment(
              "CASE jsonb_typeof(?->?) WHEN 'object' THEN ?->?->>'_ref' ELSE ?->>? END",
              r.c,
              ^k,
              r.c,
              ^k,
              r.c,
              ^k
            )
        }
      )

    from(s in subquery(labels),
      where: not is_nil(s.x),
      group_by: s.x,
      select: %{field: type(^k, :string), range: false, label: s.x, count: count()}
    )
  end

  # Each distinct element of an array once per document, labelled as above.
  defp facet_array_branch(k) do
    from(r in "facet_rows",
      where: fragment("jsonb_typeof(?->?) = 'array'", r.c, ^k),
      inner_lateral_join:
        t in fragment(
          """
          SELECT DISTINCT CASE jsonb_typeof(a.j)
            WHEN 'string' THEN a.j #>> '{}' WHEN 'number' THEN a.j #>> '{}'
            WHEN 'boolean' THEN a.j #>> '{}' WHEN 'object' THEN a.j ->> '_ref' END AS x
          FROM jsonb_array_elements(?->?) AS a(j)
          """,
          r.c,
          ^k
        ),
      on: true,
      where: not is_nil(t.x),
      group_by: t.x,
      select: %{field: type(^k, :string), range: false, label: t.x, count: count()}
    )
  end

  # The bucket number of a numeric value; `e` is the edges as "e1,e2,…".
  defp facet_range_branch(k, e) do
    buckets =
      from(r in "facet_rows",
        where: fragment("jsonb_typeof(?->?) = 'number'", r.c, ^k),
        select: %{
          b:
            fragment(
              "width_bucket((?->>?)::numeric, string_to_array(?, ',')::numeric[])::text",
              r.c,
              ^k,
              ^e
            )
        }
      )

    from(s in subquery(buckets),
      group_by: s.b,
      select: %{field: type(^k, :string), range: true, label: s.b, count: count()}
    )
  end

  # The rows `count_documents/3` counts. Under `:drafts` one row per logical
  # document, the draft when there is one, as the merged list reads it.
  defp matched_query(type, dataset, opts) do
    base = base_query(type, dataset, Keyword.get(opts, :filter_map, %{}), opts)

    perspective = Keyword.get(opts, :perspective, :raw)

    case if(is_binary(opts[:collapse]), do: :collapse, else: perspective) do
      :collapse ->
        collapsed_query(type, dataset, opts, opts[:collapse])

      :drafts ->
        from(d in base,
          distinct: fragment("regexp_replace(?, '^drafts\\.', '') COLLATE \"C\"", d.doc_id),
          order_by: [
            fragment("regexp_replace(?, '^drafts\\.', '') COLLATE \"C\"", d.doc_id),
            fragment("CASE WHEN ? LIKE 'drafts.%' THEN 0 ELSE 1 END", d.doc_id)
          ]
        )

      other ->
        apply_perspective(base, other)
    end
  end

  # ── Collapse (task-3fbfafa3d1035ec2) ─────────────────────────────────────
  #
  # `:collapse` names a field; the matched set keeps one row per value of it,
  # the first by the list's own order (the id breaks ties). A row with no value
  # is its own group, so nothing without the field disappears. `title` and
  # `status` are columns, not content keys, and are read there.

  # The matched rows, one per logical document, as a plain `Document` query.
  defp collapse_rows(type, dataset, opts) do
    case Keyword.get(opts, :perspective, :raw) do
      :drafts ->
        merged = matched_query(type, dataset, Keyword.delete(opts, :collapse))
        from(d in Document, where: d.id in subquery(select(merged, [m], m.id)))

      _ ->
        matched_query(type, dataset, Keyword.delete(opts, :collapse))
    end
  end

  # The group representatives. `distinct` on an expression makes Ecto emit
  # DISTINCT ON (key) and prepend the same key, with the same parameter, to the
  # ORDER BY, so the first row of each group by `order` is the one kept.
  defp collapsed_query(type, dataset, opts, field) do
    order = opts |> Keyword.get(:order, :updated_at_desc) |> with_collation(opts[:collation])

    reps =
      type
      |> collapse_rows(dataset, opts)
      |> apply_order(order)
      |> order_by([d], asc: d.id)
      |> distinct(
        [d],
        fragment(
          "coalesce(CASE ? WHEN 'title' THEN ? WHEN 'status' THEN ? ELSE ? ->> ? END, ?::text)",
          ^field,
          d.title,
          d.status,
          d.content,
          ^field,
          d.id
        )
      )
      |> select([d], d.id)

    from(d in Document, where: d.id in subquery(reps))
  end

  @doc """
  How many matched documents each of `ids` stands for under `:collapse`: its
  group's size over the same type, scope, filter and perspective. A document
  with no value for the field counts 1. Returns `%{id => count}`.
  """
  @spec collapse_counts(String.t(), String.t(), keyword(), [Ecto.UUID.t()]) :: %{
          optional(Ecto.UUID.t()) => non_neg_integer()
        }
  def collapse_counts(_type, _dataset, _opts, []), do: %{}

  def collapse_counts(type, dataset, opts, ids) do
    field = Keyword.fetch!(opts, :collapse)

    keyed =
      type
      |> collapse_rows(dataset, opts)
      |> select([d], %{
        key:
          fragment(
            "coalesce(CASE ? WHEN 'title' THEN ? WHEN 'status' THEN ? ELSE ? ->> ? END, ?::text)",
            ^field,
            d.title,
            d.status,
            d.content,
            ^field,
            d.id
          )
      })

    from(p in Document,
      where: p.id in ^ids,
      join: r in subquery(keyed),
      on:
        r.key ==
          fragment(
            "coalesce(CASE ? WHEN 'title' THEN ? WHEN 'status' THEN ? ELSE ? ->> ? END, ?::text)",
            ^field,
            p.title,
            p.status,
            p.content,
            ^field,
            p.id
          ),
      group_by: p.id,
      select: {p.id, count()}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  Every stored row (draft and published — no perspective overlay) of `type`
  whose `field` is a JSON array holding `target_id`, in EITHER reference shape:
  the bare id (`["ada"]`) or the `{"_ref": id}` object
  (`[%{"_ref" => "ada"}]`). Scoped exactly like `list_documents/3` (dataset,
  workspace/project, owner and grant fences ride `base_query/4`).

  Exists for `Edges.disconnect_references/3`: arrayOf-of-reference holders
  used to be found ONLY through the materialised edge table, which the async
  projector fills after the write — so a referrer written moments before the
  disconnect (or before the projector ever ran) kept its reference. This scan
  reads the documents themselves, like the scalar `find_referencing_docs/3`.
  Capped at `limit` (default 1000); the disconnect drains it in passes.
  """
  @spec list_array_reference_holders(String.t(), String.t(), String.t(), String.t(), keyword()) ::
          [Document.t()]
  def list_array_reference_holders(type, dataset, field, target_id, opts \\ [])
      when is_binary(field) and is_binary(target_id) do
    type
    |> base_query(dataset, %{}, opts)
    |> where(
      [d],
      fragment(
        "jsonb_typeof(?->?) = 'array' AND (?->? @> jsonb_build_array(?::text) OR ?->? @> jsonb_build_array(jsonb_build_object('_ref', ?::text)))",
        d.content,
        ^field,
        d.content,
        ^field,
        ^target_id,
        d.content,
        ^field,
        ^target_id
      )
    )
    |> order_by([d], asc: d.doc_id)
    |> limit(^Keyword.get(opts, :limit, 1000))
    |> Repo.all()
  end

  @doc false
  # Edges re-reads each candidate under its type's owner scope and checks
  # the stored field shapes against its schema before rewriting it.
  def structural_reference_candidates(pub_id, dataset, opts) do
    ids = [pub_id, DraftId.draft_id(pub_id)]

    scoped =
      Document
      |> scope_to_dataset(dataset, opts)
      |> scope_to_workspace_or_global(opts[:workspace_id], opts[:project_id])
      |> maybe_scope_to_grants(opts)
      |> where([d], d.doc_id not in ^ids)
      |> select([d], {d.doc_id, d.type})

    # Keep the indexed GROQ expressions together so Postgres can use both indexes.
    indexed =
      where(
        scoped,
        [d],
        fragment(
          "jsonb_path_query_array(?, 'strict $.** \\? (exists(@._ref))._ref') \\?| ?",
          d.content,
          type(^ids, {:array, :string})
        ) or
          fragment(
            "jsonb_path_query_array(?, 'strict $.** \\? (@.type == \"wikilink\").keyvalue() \\? (@.key == \"docId\" || @.key == \"target\").value') \\?| ?",
            d.content,
            type(^ids, {:array, :string})
          )
      )

    # A custom block's declared reference field can also hold a bare id. Its
    # discriminator narrows this probe, and the schema check confirms the field.
    additional =
      where(
        scoped,
        [d],
        fragment(
          ~S"""
          jsonb_path_exists(?, 'strict $.** \? (
            (@.type == "wikilink" && (
              @.doc_id == $ids[*] || @.attrs.docId == $ids[*] ||
              @.attrs.doc_id == $ids[*] || @.attrs.target == $ids[*]
            )) ||
            ((exists(@._type) || exists(@.type)) &&
              exists(@.keyvalue() \? (@.value == $ids[*])))
          )', jsonb_build_object('ids', ?::text[]))
          """,
          d.content,
          type(^ids, {:array, :string})
        )
      )

    indexed
    |> union(^additional)
    |> Repo.all()
  end

  @doc """
  Live reference holders for the authenticated backlinks read, including both
  stored versions. SQL selects matching rows only; no projected edges are needed.
  Row/grant scope and reference-field visibility apply before a source is emitted.

  `opts[:require_published]` (default `false`) restricts the result to
  `status == "published"` rows — the backlinks LiveView read wants both
  versions (the default), but `Media.WhereUsed`'s structural delete guard
  (task-5f6e7ae324334044) wants the SAME "does a published document hold
  this?" question `WhereUsed.referrers/1`'s textual scan already answers, so a
  draft-only `_ref` cannot trigger a refusal the textual scan itself would
  never raise for the equivalent raw-URL embed.
  """
  def list_reference_holders(target_id, dataset, opts) do
    pub_id = Barkpark.Content.published_id(target_id)
    draft_id = Barkpark.Content.draft_id(pub_id)
    ids = [pub_id, draft_id]
    ctx = Keyword.get(opts, :caller_context) || Barkpark.Content.CallerContext.anonymous()
    # Extra `_ref` LIKE patterns an image/file asset also answers to: the media
    # delete guard passes the blob's Sanity ids (task-bace4f482af160a9).
    patterns = Keyword.get(opts, :asset_ref_patterns, [])

    dataset
    |> link_fields_by_schema(ctx, opts)
    |> Enum.flat_map(fn {schema, fields} ->
      {predicate, via_field} = holder_match(fields, pub_id, draft_id, patterns)

      schema.name
      |> base_query(dataset, %{}, opts)
      |> Barkpark.Content.Scope.scope_to_owner(Keyword.get(opts, :caller_context))
      |> restrict_to_visible_types(dataset, opts)
      |> where([d], d.doc_id not in ^ids)
      |> where(^predicate)
      |> maybe_require_published(opts)
      |> order_by([d], desc: fragment("? LIKE 'drafts.%'", d.doc_id), asc: d.doc_id)
      # Return only card fields, not every matching document's content payload.
      |> select([d], %{
        id: d.id,
        doc_id: d.doc_id,
        title: d.title,
        type: d.type,
        rev: d.rev,
        updated_at: d.updated_at,
        description: fragment("?->'description'", d.content),
        event_type: fragment("?->'event_type'", d.content)
      })
      |> select_merge(^%{via_field: via_field})
      |> Repo.all()
    end)
  end

  @doc """
  `list_reference_holders/3` for many targets in one pass:
  `%{key => [holder]}` for `targets`, a list of `{key, target_id, patterns}`.

  One query per schema type for the whole list instead of one per type per
  target. The media delete-many guard asks this for up to 100 blobs at once;
  asked one blob at a time it ran every type's query 100 times
  (task-597c98acab512fbf). Each row names the targets it holds in `hits`, and a
  target's own document never counts as its holder. Every key is present in the
  result, with `[]` when nothing holds it. The rows carry the card fields of
  `list_reference_holders/3` except `via_field`.
  """
  @spec list_reference_holders_many([{term(), String.t(), [String.t()]}], String.t(), keyword()) ::
          %{term() => [map()]}
  def list_reference_holders_many(targets, dataset, opts) do
    ctx = Keyword.get(opts, :caller_context) || Barkpark.Content.CallerContext.anonymous()
    empty = Map.new(targets, fn {key, _id, _patterns} -> {key, []} end)

    indexed =
      targets
      |> Enum.with_index()
      |> Enum.map(fn {{key, target_id, patterns}, i} ->
        pub_id = Barkpark.Content.published_id(target_id)
        {i, key, pub_id, Barkpark.Content.draft_id(pub_id), patterns}
      end)

    keys =
      Map.new(indexed, fn {i, key, _pub, _draft, _patterns} -> {Integer.to_string(i), key} end)

    pub_ids = Enum.map(indexed, &elem(&1, 2))
    asset_ids = pub_ids ++ Enum.map(indexed, &elem(&1, 3))
    all_patterns = indexed |> Enum.flat_map(&elem(&1, 4)) |> Enum.uniq()

    if indexed == [] do
      empty
    else
      dataset
      |> link_fields_by_schema(ctx, opts)
      |> Enum.flat_map(fn {schema, fields} ->
        # PASS 1: the rows of this type that may hold ANY target. Each link
        # field is read once per row and compared with every id at once. One
        # exact match per target, OR-ed, read every field once per target per
        # row, and 20 targets over 20,000 documents took 1.6 s (task-597c98acab512fbf).
        # This pass may match more than the exact test; pass 2 decides.
        candidates =
          schema.name
          |> base_query(dataset, %{}, opts)
          |> Barkpark.Content.Scope.scope_to_owner(Keyword.get(opts, :caller_context))
          |> restrict_to_visible_types(dataset, opts)
          |> where(^holder_match_any(fields, pub_ids, asset_ids, all_patterns))
          |> maybe_require_published(opts)
          |> select([d], d.id)
          |> Repo.all()

        if candidates == [] do
          []
        else
          exact_holders(schema, fields, candidates, indexed, dataset, opts)
        end
      end)
      |> Enum.reduce(empty, fn row, acc ->
        row.hits
        |> String.split(",", trim: true)
        |> Enum.reduce(acc, fn i, acc ->
          key = Map.fetch!(keys, i)
          Map.update!(acc, key, &[Map.delete(row, :hits) | &1])
        end)
      end)
      |> Map.new(fn {key, rows} -> {key, Enum.reverse(rows)} end)
    end
  end

  # PASS 2 of `list_reference_holders_many/3`: over the candidate rows only,
  # the exact `holder_match/4` test per target, naming each target a row holds.
  defp exact_holders(schema, fields, candidates, indexed, dataset, opts) do
    {predicate, hits} =
      Enum.reduce(indexed, {dynamic(false), dynamic(fragment("''"))}, fn
        {i, _key, pub_id, draft_id, patterns}, {any, hits} ->
          {match, _via} = holder_match(fields, pub_id, draft_id, patterns)
          own = [pub_id, draft_id]
          holds = dynamic([d], ^match and d.doc_id not in ^own)

          {dynamic([d], ^any or ^holds),
           dynamic(
             [d],
             fragment("? || CASE WHEN ? THEN ? ELSE '' END", ^hits, ^holds, ^",#{i}")
           )}
      end)

    schema.name
    |> base_query(dataset, %{}, opts)
    |> where([d], d.id in ^candidates)
    |> where(^predicate)
    |> order_by([d], desc: fragment("? LIKE 'drafts.%'", d.doc_id), asc: d.doc_id)
    |> select([d], %{
      id: d.id,
      doc_id: d.doc_id,
      title: d.title,
      type: d.type,
      rev: d.rev,
      updated_at: d.updated_at,
      description: fragment("?->'description'", d.content),
      event_type: fragment("?->'event_type'", d.content)
    })
    |> select_merge(^%{hits: hits})
    |> Repo.all()
  end

  # A superset of `holder_match/4` for many targets: each field is read once
  # and compared with every id or pattern. `pub_ids` are the targets'
  # published ids, `asset_ids` adds their draft ids, as an image or file field
  # matches either.
  defp holder_match_any(fields, pub_ids, asset_ids, patterns) do
    Enum.reduce(fields, dynamic(false), fn field, acc ->
      name = field["name"]

      matches =
        case field["type"] do
          "reference" ->
            dynamic(
              [d],
              fragment(
                "?->>? = ANY(?) OR ?->?->>'_ref' = ANY(?)",
                d.content,
                ^name,
                type(^pub_ids, {:array, :string}),
                d.content,
                ^name,
                type(^pub_ids, {:array, :string})
              )
            )

          type when type in ["image", "file"] ->
            dynamic(
              [d],
              fragment(
                "?->?->'asset'->>'_ref' = ANY(?) OR ?->?->'asset'->>'_ref' LIKE ANY(?)",
                d.content,
                ^name,
                type(^asset_ids, {:array, :string}),
                d.content,
                ^name,
                type(^patterns, {:array, :string})
              )
            )

          # Any member shape an array can hold: a bare id, `{_ref}`, or
          # `{asset: {_ref}}` by id or Sanity pattern.
          "arrayOf" ->
            dynamic(
              [d],
              fragment(
                """
                jsonb_typeof(?->?) = 'array' AND EXISTS (
                  SELECT 1 FROM jsonb_array_elements(?->?) AS e
                  WHERE e #>> '{}' = ANY(?) OR e->>'_ref' = ANY(?)
                     OR e->'asset'->>'_ref' = ANY(?) OR e->'asset'->>'_ref' LIKE ANY(?))
                """,
                d.content,
                ^name,
                d.content,
                ^name,
                type(^pub_ids, {:array, :string}),
                type(^pub_ids, {:array, :string}),
                type(^asset_ids, {:array, :string}),
                type(^patterns, {:array, :string})
              )
            )

          _ ->
            dynamic(false)
        end

      dynamic([d], ^acc or ^matches)
    end)
  end

  # Each schema of `dataset` with the fields `ctx` may read that can hold a
  # link. A type with no such field would run a query whose predicate is
  # `false`, so it is left out (one query per such type per backlinks read).
  defp link_fields_by_schema(dataset, ctx, opts) do
    opts
    |> Keyword.get_lazy(:schemas, fn -> Barkpark.Content.list_schemas(dataset, opts) end)
    |> Enum.map(fn schema ->
      {schema,
       Enum.filter(
         schema.fields || [],
         &(is_binary(&1["name"]) and link_field?(&1) and
             Barkpark.Content.Envelope.field_readable?(schema, &1["name"], ctx))
       )}
    end)
    |> Enum.reject(fn {_schema, fields} -> fields == [] end)
  end

  # The match for one target over one schema's link fields: the `where`
  # predicate and the `via_field` expression naming the first field that holds
  # it. Shared by `list_reference_holders/3` and
  # `list_reference_holders_many/3` so the two cannot drift.
  defp holder_match(fields, pub_id, draft_id, patterns) do
    fields
    |> Enum.reverse()
    |> Enum.reduce({dynamic(false), dynamic(nil)}, fn field, {acc, selected_field} ->
      name = field["name"]
      # Match the two core reference shapes without treating ordinary text
      # or hidden fields as links. Nested plugin links stay on the graph arm.
      matches =
        cond do
          field["type"] == "reference" ->
            dynamic(
              [d],
              fragment(
                "?->>? = ? OR ?->?->>'_ref' = ?",
                d.content,
                ^name,
                ^pub_id,
                d.content,
                ^name,
                ^pub_id
              )
            )

          # One arm for every array. A multi-type array can allow a
          # reference AND an image member, so each member kind it allows
          # adds its own match (task-e7a8f98e6924df10).
          field["type"] == "arrayOf" ->
            array_holder_match(name, array_member_types(field), pub_id, draft_id)
            |> or_array_asset_patterns(name, array_member_types(field), patterns)

          # An `image` field's stored shape is `{asset: {_ref}, hotspot:
          # {...}, crop: {...}}` (docs/contracts/schema-v2.md) — one level
          # deeper than a `reference` field's bare `{_ref}`, so it needs
          # its own path rather than falling through to the `true` arm
          # below (task-94891b81179a0855: an image field's asset ref was
          # invisible to backlinks and media relations entirely).
          # The `_ref` matches the asset's bare OR draft id: the upload
          # receipt's `assetDocId` is `drafts.asset-…`, and a client that
          # stores it verbatim holds the same asset (task-fe13ea62be4a69e6).
          field["type"] == "image" ->
            dynamic(
              [d],
              fragment(
                "?->?->'asset'->>'_ref' IN (?, ?)",
                d.content,
                ^name,
                ^pub_id,
                ^draft_id
              )
            )
            |> or_field_asset_patterns(name, patterns)

          # A `file` field's stored shape is the SAME `{asset: {_ref}}`
          # wrapper an `image` field uses, minus the image-only hotspot/
          # crop subfields (`Validation.walk_field/4`'s own "same split as
          # image... no image-only concept applies" comment) — so its
          # backlinks arm is #22042's image arm, unchanged, matched on
          # `"file"` instead (task-7150f77eb6fbc640: a post's `file` field
          # asset ref was invisible to backlinks/media-delete-protection
          # entirely, while the `image` arm already covered the same
          # shape for an `image` field).
          field["type"] == "file" ->
            dynamic(
              [d],
              fragment(
                "?->?->'asset'->>'_ref' IN (?, ?)",
                d.content,
                ^name,
                ^pub_id,
                ^draft_id
              )
            )
            |> or_field_asset_patterns(name, patterns)

          true ->
            dynamic(false)
        end

      {dynamic([d], ^acc or ^matches),
       dynamic(
         [d],
         fragment("CASE WHEN ? THEN ?::text ELSE ? END", ^matches, ^name, ^selected_field)
       )}
    end)
  end

  @ref_target "__bp_ref_target__"
  @ref_target_draft "__bp_ref_target_draft__"

  @doc """
  How many documents reference each of `ids` through a field the schema
  declares (task-881bbea8c99b1599): `%{id => count}`, every id present.

  The same rule as `list_reference_holders/3` — row, grant and owner scope,
  visible types, fields the caller may read, `:require_published` — widened
  to declared reference positions inside objects and object arrays. A
  document counts once per target, whether it holds the target through
  several fields, a draft and a published version, or both. Projected
  plugin edges are not counted.

  Every declared position becomes a containment probe, `content @> {path:
  id}`, for each stored shape: a bare id, `{_ref}`, an array of either, and
  `{asset: {_ref}}` for an image or file. One probe per target id per type,
  so the GIN `documents_content_path_idx` answers it and the cost follows the
  number of referrers, not the size of the type. `opts[:type]` narrows to one
  type.
  """
  @spec count_reference_holders([String.t()], String.t(), keyword()) :: %{
          optional(String.t()) => non_neg_integer()
        }
  def count_reference_holders(ids, dataset, opts) do
    ctx = Keyword.get(opts, :caller_context) || Barkpark.Content.CallerContext.anonymous()
    zero = Map.new(ids, &{&1, 0})

    opts
    |> Keyword.get_lazy(:schemas, fn -> Barkpark.Content.list_schemas(dataset, opts) end)
    |> Enum.filter(&(opts[:type] in [nil, &1.name]))
    |> Enum.reduce(zero, fn schema, acc ->
      case ref_probe_templates(schema, schema.fields || [], [], ctx) do
        [] ->
          acc

        templates ->
          schema
          |> count_holders_of_type(ids, dataset, templates, opts)
          |> Enum.reduce(acc, fn {id, n}, acc -> Map.update(acc, id, n, &(&1 + n)) end)
      end
    end)
  end

  defp count_holders_of_type(schema, ids, dataset, templates, opts) do
    probe =
      Enum.reduce(templates, dynamic(false), fn template, acc ->
        dynamic(
          [d],
          ^acc or
            fragment(
              "? @> replace(replace(?, ?, to_jsonb(?::text)::text), ?, to_jsonb('drafts.' || ?::text)::text)::jsonb",
              d.content,
              ^template,
              ^~s("#{@ref_target}"),
              parent_as(:target).id,
              ^~s("#{@ref_target_draft}"),
              parent_as(:target).id
            )
        )
      end)

    holders =
      schema.name
      |> base_query(dataset, %{}, opts)
      |> Barkpark.Content.Scope.scope_to_owner(Keyword.get(opts, :caller_context))
      |> restrict_to_visible_types(dataset, opts)
      |> maybe_require_published(opts)
      |> where(
        [d],
        fragment("regexp_replace(?, '^drafts\\.', '')", d.doc_id) != parent_as(:target).id
      )
      |> where(^probe)
      |> select([d], %{doc: fragment("regexp_replace(?, '^drafts\\.', '')", d.doc_id)})

    from(t in fragment("SELECT id FROM unnest(?::text[]) AS t(id)", ^ids),
      as: :target,
      inner_lateral_join: h in subquery(holders),
      on: true,
      group_by: t.id,
      select: {t.id, count(h.doc, :distinct)}
    )
    # Unnamed, so Postgres plans each run for the probes it is sent. A named
    # statement turns generic on its sixth run, cannot see which index entries
    # a containment value selects, and scans the type: over 18,000 products
    # 100 ids went from 45 ms to past the 45 s pool timeout.
    |> Repo.all(prepare: :unnamed)
  end

  # The containment JSON of every declared reference position the caller may
  # read, as text with the target id as a placeholder. Objects (`composite`,
  # `object`) and object arrays are walked; a position inside an array is
  # wrapped in a one-element array, which `@>` matches against any element.
  defp ref_probe_templates(schema, fields, path, ctx) do
    Enum.flat_map(fields, fn
      %{"name" => name} = field when is_binary(name) ->
        dotted = Enum.join(Enum.map(path, &elem(&1, 0)) ++ [name], ".")

        if Barkpark.Content.Envelope.field_readable?(schema, dotted, ctx),
          do: field_probes(schema, field, path ++ [{name, false}], ctx),
          else: []

      _ ->
        []
    end)
  end

  defp field_probes(schema, field, path, ctx) do
    target = @ref_target
    draft = @ref_target_draft
    asset = fn id -> %{"asset" => %{"_ref" => id}} end

    case field["type"] do
      "reference" ->
        Enum.map([target, %{"_ref" => target}], &probe_json(path, &1))

      t when t in ["image", "file"] ->
        Enum.map([asset.(target), asset.(draft)], &probe_json(path, &1))

      "arrayOf" ->
        array_path = List.update_at(path, -1, fn {n, _} -> {n, true} end)
        members = array_member_types(field)

        refs =
          if "reference" in members,
            do: Enum.map([target, %{"_ref" => target}], &probe_json(array_path, &1)),
            else: []

        assets =
          if Enum.any?(members, &(&1 in ["image", "file"])),
            do: Enum.map([asset.(target), asset.(draft)], &probe_json(array_path, &1)),
            else: []

        nested =
          case field["of"] do
            %{"fields" => sub} when is_list(sub) ->
              ref_probe_templates(schema, sub, array_path, ctx)

            _ ->
              []
          end

        refs ++ assets ++ nested

      t when t in ["composite", "object"] ->
        ref_probe_templates(schema, field["fields"] || [], path, ctx)

      _ ->
        []
    end
  end

  # `[{"seo", false}, {"reviewer", false}]` and a leaf → `{"seo":{"reviewer":leaf}}`;
  # an array step wraps what is below it in a one-element array.
  defp probe_json(path, leaf) do
    path
    |> Enum.reverse()
    |> Enum.reduce(leaf, fn
      {name, true}, acc -> %{name => [acc]}
      {name, false}, acc -> %{name => acc}
    end)
    |> Jason.encode!()
  end

  # Matches a document whose array field `name` holds the target, for each
  # member kind the field allows: a bare `_ref` or id string for a reference
  # member, `{asset: {_ref}}` for an image or file member.
  defp array_holder_match(name, member_types, pub_id, draft_id) do
    ref_match =
      if "reference" in member_types do
        dynamic(
          [d],
          fragment(
            "jsonb_typeof(?->?) = 'array' AND (?->? @> jsonb_build_array(?::text) OR ?->? @> jsonb_build_array(jsonb_build_object('_ref', ?::text)))",
            d.content,
            ^name,
            d.content,
            ^name,
            ^pub_id,
            d.content,
            ^name,
            ^pub_id
          )
        )
      else
        dynamic(false)
      end

    asset_match =
      if Enum.any?(member_types, &(&1 in ["image", "file"])) do
        dynamic(
          [d],
          fragment(
            "jsonb_typeof(?->?) = 'array' AND (?->? @> jsonb_build_array(jsonb_build_object('asset', jsonb_build_object('_ref', ?::text))) OR ?->? @> jsonb_build_array(jsonb_build_object('asset', jsonb_build_object('_ref', ?::text))))",
            d.content,
            ^name,
            d.content,
            ^name,
            ^pub_id,
            d.content,
            ^name,
            ^draft_id
          )
        )
      else
        dynamic(false)
      end

    dynamic([d], ^ref_match or ^asset_match)
  end

  # An image/file field (or an array allowing one) whose `asset._ref` matches
  # one of `patterns` (SQL LIKE). Nothing added when there are none, so every
  # other caller's query is unchanged.
  defp or_array_asset_patterns(match, _name, _types, []), do: match

  defp or_array_asset_patterns(match, name, member_types, patterns) do
    if Enum.any?(member_types, &(&1 in ["image", "file"])) do
      dynamic(
        [d],
        ^match or
          fragment(
            "jsonb_typeof(?->?) = 'array' AND EXISTS (SELECT 1 FROM jsonb_array_elements(?->?) AS e WHERE e->'asset'->>'_ref' LIKE ANY(?))",
            d.content,
            ^name,
            d.content,
            ^name,
            type(^patterns, {:array, :string})
          )
      )
    else
      match
    end
  end

  defp or_field_asset_patterns(match, _name, []), do: match

  defp or_field_asset_patterns(match, name, patterns) do
    dynamic(
      [d],
      ^match or
        fragment(
          "?->?->'asset'->>'_ref' LIKE ANY(?)",
          d.content,
          ^name,
          type(^patterns, {:array, :string})
        )
    )
  end

  # A field `list_reference_holders/3` can match: a reference, an image or file
  # (its `asset._ref`), or an array allowing one of those. Any other field's
  # arm is `false`.
  defp link_field?(%{"type" => type}) when type in ["reference", "image", "file"], do: true

  defp link_field?(%{"type" => "arrayOf"} = field),
    do: Enum.any?(array_member_types(field), &(&1 in ["reference", "image", "file"]))

  defp link_field?(_field), do: false

  # The member types an `arrayOf` field allows. A single-type array stores `of`
  # as one map, a multi-type array as a list of member maps. `get_in/2` with a
  # string key raises on a list, so the where-used check used to crash on any
  # schema with a multi-type array (task-e7a8f98e6924df10).
  defp array_member_types(%{"of" => %{"type" => type}}), do: [type]

  defp array_member_types(%{"of" => members}) when is_list(members),
    do: for(%{"type" => type} <- members, do: type)

  defp array_member_types(_field), do: []

  defp base_query(type, dataset, filter_map, opts) do
    Document
    |> where([d], d.type == ^type)
    |> scope_to_dataset(dataset, opts)
    |> scope_to_workspace_or_global(
      Keyword.get(opts, :workspace_id),
      Keyword.get(opts, :project_id)
    )
    |> maybe_scope_to_owner(type, dataset, opts)
    |> maybe_scope_to_grants(opts)
    |> maybe_only_doc_ids(Keyword.get(opts, :only_doc_ids))
    |> DraftShadow.filter(filter_map, opts, &apply_filter_map(&1, &2, type, dataset, opts))
  end

  # A preview token that names documents (owner ruling #17) lists only those,
  # draft twin included: the ids are PUBLISHED ids, compared against the row's
  # id with its `drafts.` prefix removed.
  defp maybe_only_doc_ids(query, [_ | _] = ids) do
    where(
      query,
      [d],
      fragment(
        "regexp_replace(?, '^drafts\\.', '') = ANY(?)",
        d.doc_id,
        type(^ids, {:array, :string})
      )
    )
  end

  defp maybe_only_doc_ids(query, _), do: query

  # Row/ownership ACL (Phase 4, core-auth). Appends `scope_to_owner/2` ONLY when
  # the type opts into `owner_scoped` — a non-owner_scoped read is byte-identical
  # to today (no extra clause, no behavioural change). The caller_context is
  # threaded from the HTTP/LiveView surface via
  # `BarkparkWeb.ScopeHelpers.scope_opts/1`; a caller that omits it now FAILS
  # CLOSED — `scope_to_owner/2`'s nil clause restricts to unowned rows
  # (`owner_id IS NULL`) only, never another owner's rows. A trusted internal
  # caller that needs owned rows must pass an admin / api_token caller_context.
  defp maybe_scope_to_owner(query, type, dataset, opts) do
    if Barkpark.Content.owner_scoped?(type, dataset, opts) do
      scope_to_owner(query, Keyword.get(opts, :caller_context))
    else
      query
    end
  end

  defp list_linear(query, perspective, order, limit, offset, keys) do
    query
    |> apply_perspective(perspective)
    |> apply_order(order)
    # Stable pagination: append the binary_id PK as a final unique tiebreaker so
    # the sort is TOTAL. Without it, rows that tie on the primary sort key (common
    # for low-cardinality sorts — status, a category, even title) have an
    # undefined relative order, so LIMIT/OFFSET pages can skip or duplicate rows
    # across page boundaries. order_by accumulates, so this runs after apply_order.
    |> order_by([d], asc: d.id)
    |> limit(^limit)
    |> offset(^offset)
    |> select_content_keys(keys)
    |> Repo.all()
  end

  # The merge key sorts under the "C" collation (task-cca3c6d48e57097e). It is
  # a grouping key, never shown, and byte order groups the same rows: equality
  # is byte equality under every deterministic collation. The database's
  # locale collation made this sort the slow step of a Studio list over 18,020
  # products (150 to 190 ms against 35 to 75 ms with "C" on the gyldendal-no
  # copy). The outer order below is unchanged.
  #
  # The merge and the page sort carry only the columns they read
  # (task-cca3c6d48e57097e). Both sorts used to carry every column of every row
  # of the type, the `content` jsonb included, to keep 101 of them: on the
  # gyldendal-no copy a product list page sorted 18,020 wide rows and spilled
  # the merge sort to disk. Now the merge selects the sort columns, the page
  # picks its ids, and the same statement reads the full rows of those ids
  # alone and orders them by the same keys. One statement, so the ids and the
  # rows come from one snapshot.
  defp list_with_drafts_merged(query, order, limit, offset, keys) do
    inner =
      from(d in query,
        distinct: fragment("regexp_replace(?, '^drafts\\.', '') COLLATE \"C\"", d.doc_id),
        order_by: [
          fragment("regexp_replace(?, '^drafts\\.', '') COLLATE \"C\"", d.doc_id),
          fragment("CASE WHEN ? LIKE 'drafts.%' THEN 0 ELSE 1 END", d.doc_id)
        ],
        select: struct(d, ^merge_sort_fields(order))
      )

    page_ids =
      from(d in subquery(inner))
      |> apply_order(order)
      # Stable pagination — same total-order tiebreaker as list_linear. The inner
      # DISTINCT collapses each logical doc to a single row, so its `id` is unique
      # here; appending it makes the outer sort total so LIMIT/OFFSET pages never
      # skip or duplicate a row when the primary sort key ties.
      |> order_by([d], asc: d.id)
      |> limit(^limit)
      |> offset(^offset)
      |> select([d], d.id)

    from(d in Document, where: d.id in subquery(page_ids))
    |> apply_order(order)
    |> order_by([d], asc: d.id)
    |> select_content_keys(keys)
    |> Repo.all()
  end

  # The columns the merged page's sort reads: the id and merge key always, the
  # promoted sort columns, the dataset the view-count join matches on, and
  # `content` only when the order names a content field.
  @merge_sort_base [:id, :doc_id, :dataset_id, :updated_at, :inserted_at, :title, :status]

  defp merge_sort_fields(order) do
    if order |> List.wrap() |> Enum.any?(&content_order?/1),
      do: [:content | @merge_sort_base],
      else: @merge_sort_base
  end

  defp content_order?({:field, field, _dir}), do: field not in ["title", "status"]
  defp content_order?({:field, field, _dir, _collation}), do: field not in ["title", "status"]
  defp content_order?(_), do: false

  @doc """
  Orders `query` by a parsed `?order=` spec and `?collation=`, exactly as a
  list read orders (task-5ddc3e08684f0d48: search sorted by a field). The
  caller adds its own tiebreak.
  """
  def apply_list_order(query, order, collation),
    do: apply_order(query, with_collation(order, collation))

  defp apply_perspective(query, :published) do
    prefix = DraftId.drafts_prefix() <> "%"
    where(query, [d], not like(d.doc_id, ^prefix))
  end

  defp apply_perspective(query, _), do: query

  # The documented public filter operators (docs/api-v1.md §4).
  @valid_filter_ops ~w(eq neq in nin has hasStrong contains startsWith endsWith gt gte lt lte is
                       notContains nhas countEq countNeq countGt countGte countLt countLte nbetween
                       neqOrMissing)

  # Array-length ops (task-aaf4d51bf8a51aec): Sanity's search-filter "count"
  # family. The value is an INTEGER; `parse_count/1` is the one parser the door
  # and the SQL arm share, so a non-integer is a 400 rather than a silent no-op.
  @count_ops ~w(countEq countNeq countGt countGte countLt countLte)

  # Builder-only spellings: `apply_field_op/4` has clauses for these on the
  # `doc_id`/`_id` column ONLY (prefix matching for id-space queries). They have
  # no public wire form — `QueryController`'s door rejects them — but internal
  # callers and `Content.Query` tests use them, so validation must accept them
  # exactly where a clause exists and nowhere else. Accepting them field-wide
  # would let a desk chip pass write-validation and then raise at render.
  # `referencedBy` / `notReferencedBy` join the same list (Gyldendal parity E9).
  # They are BUILDER-ONLY on purpose: their clause is a correlated EXISTS over
  # `content_edges`, not a column compare, and the public wire door has no
  # vocabulary for it. The desk structure is the caller.
  @doc_id_only_ops ~w(starts_with not_starts_with referencedBy notReferencedBy)

  # The two ops above bind the REFERENCING side (a type, a comma list of types,
  # `*`, or `type.field`), not a value of the id column. A blank or non-binary
  # value has no clause and would otherwise fall to the catch-all and return
  # every row, the same silent-unfiltered-set shape `hasStrong` refuses.
  @reference_count_ops ~w(referencedBy notReferencedBy)

  # `in`/`nin` are the ONLY ops with an `is_list` clause in `apply_field_op/4`;
  # every other op binds a SCALAR param. Array-bracket syntax
  # (`?filter[price][gt][]=1`, `?filter[tags][has][]=x`) delivers a LIST, which
  # `parse_number/1` cannot read and Postgrex cannot bind into a scalar SQL
  # compare — a bare 500 rather than a refusal. Stating the rule from the LIST
  # side rather than enumerating the scalar ops is deliberate: an op added later
  # is scalar-checked by default, and enumerating gt/gte/lt/lte was exactly how
  # `has` kept its 500 after the range ops were fixed.
  @list_value_ops ~w(in nin nbetween)

  # The columns the prefix ops above are spelled against.
  @id_fields ~w(doc_id _id)

  # ── THE PER-FIELD CAPABILITY TABLE (gfr-w1-per-field-op-table) ────────────
  #
  # A PROMOTED COLUMN only supports the ops `apply_field_op/4` has a clause for.
  # Every other op used to fall through to the generic JSONB arm and read
  # `content->>'<name>'` — a key that does not exist on a column-backed field —
  # so the query ran happily and returned 0 rows at 200 OK. Strictness could
  # never catch it: the op IS in @valid_filter_ops and a legitimate generic
  # clause DOES exist. Only a per-field table can.
  #
  # THE BOUNDARY, STATED HERE BECAUSE GETTING IT WRONG BREAKS ONE SIDE OR THE
  # OTHER: this table is consulted ONLY for the names below. `content` is
  # schemaless JSONB, so "unknown field" can never be an error in general —
  # an arbitrary content field keeps running through the generic arm untouched.
  # Widen this table only alongside a real clause; the table and the clauses are
  # pinned to each other by `per_field_op_table_test.exs`, which drives EVERY
  # pair through a live query and reds if a declared pair reads the wrong
  # column.
  #
  # WIDENED vs REFUSED, per field:
  #   * `title`   — already carried the full string+comparison set; unchanged.
  #   * `status`  — WIDENED with contains/startsWith/endsWith (meaningful on a
  #     text column, and the customer-visible half of this defect). Comparison
  #     ops are REFUSED: lexicographic `status > "d"` is not a question anyone
  #     asked, and a refusal is honest where a silent 0 was not.
  #   * `doc_id`/`_id` — WIDENED with neq/contains/startsWith/endsWith. This is
  #     the worst case in the class: prefix filtering was unreachable by ANY
  #     spelling. Comparison ops and `is` are REFUSED (doc_id is NOT NULL by
  #     construction, so `is null` could only ever mean "no rows").
  #   * `_createdAt`/`_updatedAt` — comparison ops only. String ops on a
  #     timestamp column are REFUSED rather than widened: `contains` on a
  #     timestamp is a category error, not a missing feature.
  #   * `type`/`_type` — the LAST member of this class to be found
  #     (task-20c081f70cb8d85e), and the only one that had NO clause at all
  #     rather than a partial set. `type` is a promoted column
  #     (`documents.type`, NOT NULL by construction) that every response echoes
  #     back as `_type`, so `filter[_type][eq]=post` reads like the most
  #     ordinary query there is — and BOTH spellings fell to the generic JSONB
  #     arm, read `content->>'type'`, and returned 0 rows at 200 OK for every
  #     value including the correct one. Same op set as `doc_id`/`_id`:
  #     comparison ops are a category error on a type name, and `is` could only
  #     ever mean "no rows" on a NOT NULL column.
  @column_field_ops %{
    "title" =>
      ~w(eq neq in nin contains notContains startsWith endsWith gt gte lt lte is has hasStrong
         neqOrMissing),
    "status" => ~w(eq neq in nin contains startsWith endsWith is),
    "doc_id" => ~w(eq neq in nin contains startsWith endsWith),
    "_id" => ~w(eq neq in nin contains startsWith endsWith),
    "type" => ~w(eq neq in nin contains startsWith endsWith),
    "_type" => ~w(eq neq in nin contains startsWith endsWith),
    "_createdAt" => ~w(eq neq gt gte lt lte nbetween),
    "_updatedAt" => ~w(eq neq gt gte lt lte nbetween),
    # `references(id)` — not a column, the whole document: it references `id`
    # anywhere in its content (task-aaf4d51bf8a51aec).
    "_references" => ~w(eq)
  }

  @doc """
  The ops a COLUMN-BACKED field supports, or `nil` for a schemaless content
  field (which supports the whole documented set through the generic arm).

  One owner for the per-field answer: the refusal message, the door and any
  future reader all read it here rather than re-spelling it.
  """
  @spec supported_ops_for(String.t()) :: [String.t()] | nil
  def supported_ops_for(field), do: Map.get(@column_field_ops, field)

  # THE ENUMERATION QUESTION, DELIBERATELY LEFT SHUT. The row asked the refusal
  # message to name the supported ops FOR THAT FIELD. It must not: naming the
  # field (or printing a narrower, field-shaped list) tells an unauthorised
  # caller the field EXISTS. `query_test.exs` pins it — "The MESSAGE names the
  # op and the vocabulary, and NEVER the field ... at internal doors that gate
  # never ran at all" — and charter D13 Tier B lists this surface as
  # existence-hiding. So the TABLE decides accept-vs-refuse; the MESSAGE keeps
  # printing the documented global set. Settling D13 is a lead ruling, not a
  # builder's call.

  @doc """
  The documented public filter operators (docs/api-v1.md §4). An op outside this
  set has no `apply_field_op/4` clause.
  """
  @spec valid_filter_ops() :: [String.t()]
  def valid_filter_ops, do: @valid_filter_ops

  @doc """
  The ops whose VALUE is a LIST rather than a scalar (`in`, `nin`,
  `nbetween`) — the single source of truth `QueryController`'s own door-level
  guard derives from, same as `valid_filter_ops/0` above. A second,
  independently-maintained copy of this set at the door is exactly how
  `nbetween` first shipped unable to pass its own list value through: the
  builder accepted it, the door's OWN hardcoded `@list_value_ops` did not.
  """
  @spec list_value_ops() :: [String.t()]
  def list_value_ops, do: @list_value_ops

  # ── `?id_prefix=` — THE ONE DERIVATION OF A STABLE-ID PREFIX FILTER ───────
  #
  # `GET /v1/data/query/:dataset/:type?id_prefix=<p>` used to return the
  # UNFILTERED default page at 200: no door read the parameter, so a sweep that
  # asked for one id family was answered with ~100 unrelated documents in
  # default order and had no way to tell. That is the silent-passthrough class
  # this module already fails closed on for a typo'd operator
  # (`invalid_filter_op/1`), an unparseable flat filter (`{:invalid_flat_filter,
  # _}`) and an unrecognised `?order=` — `id_prefix` was the one input still
  # discarded as noise.
  #
  # THE CONTRACT IS THE FILTER, NOT A REFUSAL. `_id startsWith` is already a
  # documented, per-field-allowlisted operator with an `apply_field_op/4` clause
  # on the `doc_id` COLUMN (escaped LIKE, so `%`/`_` in the prefix are literal),
  # so honouring `id_prefix` adds no query semantics — it is exactly
  # `?filter[_id][startsWith]=<p>`, reachable by a caller that cannot spell
  # Plug's bracket syntax. A 400 was the alternative, but it would have refused
  # ONE name while every other unrecognised query key stays ignored, and it
  # would have left the caller's actual question unanswerable at this door.
  #
  # IT STILL FAILS CLOSED, on the two shapes that would rebuild the bug:
  #   * blank/whitespace — a "prefix" that matches every row is the full-page
  #     fallback this closes, so it is a 400 rather than a silent no-op;
  #   * non-binary (`?id_prefix[]=a`, `?id_prefix[k]=v`) — a list/map can never
  #     be a prefix, and it would reach `escape_like/1`'s `to_string/1` as
  #     garbage.
  # A CONFLICT with a caller-supplied `_id`/`doc_id` filter clause is refused
  # too: silently clobbering one of the two constraints is the same lie in a
  # smaller box. Both refusals reuse the registered `invalid_filter` envelope
  # (`{:invalid_filter_clause, message, details}` -> 400), so no new error code
  # enters `Errors.known_codes/0`, the served OpenAPI `Error.code` enum, or
  # docs/api-v1.md §9.
  #
  # Callers: `BarkparkWeb.QueryController.query_index!/4` and
  # `BarkparkWeb.LegacyController.index/2` — the two document-LIST doors. It
  # lives here, not in either controller, because the filing's own note is that
  # this surface's emitters are duplicated and a fix in one leaves the other
  # lying.
  @doc """
  Merge a caller's `?id_prefix=` into `filter_map` as an `_id startsWith` clause.

  `{:ok, filter_map}` unchanged when `id_prefix` is absent (`nil`), otherwise
  `{:ok, map}` with the clause added — or `{:error, {:invalid_filter_clause,
  message, details}}` (a 400 `invalid_filter`) for a blank prefix, a non-string
  prefix, or a prefix that would collide with an `_id`/`doc_id` filter the
  caller already sent.
  """
  @spec merge_id_prefix(map(), term()) ::
          {:ok, map()} | {:error, {:invalid_filter_clause, String.t(), map()}}
  def merge_id_prefix(filter_map, id_prefix)

  def merge_id_prefix(filter_map, nil) when is_map(filter_map), do: {:ok, filter_map}

  def merge_id_prefix(filter_map, prefix) when is_map(filter_map) and is_binary(prefix) do
    conflict = Enum.find(@id_fields, &Map.has_key?(filter_map, &1))

    cond do
      String.trim(prefix) == "" ->
        {:error,
         {:invalid_filter_clause,
          "id_prefix must be a non-empty document-id prefix; an empty value would " <>
            "match every document, which is what an ignored id_prefix already did",
          %{param: "id_prefix", field: "_id", op: "startsWith"}}}

      is_binary(conflict) ->
        {:error,
         {:invalid_filter_clause,
          "id_prefix conflicts with the #{inspect(conflict)} filter clause in the same " <>
            "request; send one or the other (id_prefix is filter[_id][startsWith])",
          %{param: "id_prefix", field: conflict, op: "startsWith"}}}

      true ->
        {:ok, Map.put(filter_map, "_id", %{"startsWith" => prefix})}
    end
  end

  def merge_id_prefix(filter_map, prefix) when is_map(filter_map) do
    {:error,
     {:invalid_filter_clause,
      "id_prefix must be a string document-id prefix; a list or map value " <>
        "(e.g. ?id_prefix[]=a or ?id_prefix[k]=v) is not a prefix — got " <>
        inspect(prefix, limit: 5, printable_limit: 100),
      %{param: "id_prefix", field: "_id", op: "startsWith"}}}
  end

  @doc """
  Check a filter map WITHOUT building a query — `:ok`, or `{:error, {field, op}}`
  naming the FIRST clause that has no SQL arm.

  Same knowledge, same answer as the refusal `apply_filter_map/2` raises; this is
  the LOOK-BEFORE-YOU-LEAP form, for callers that must not let an exception reach
  their surface. Two of them ship with this function:

    * `Barkpark.Content.SchemaDefinition.changeset/2` — a desk-group chip with a
      typo'd op is refused at schema WRITE, so it never reaches the DB to detonate
      later at render;
    * `BarkparkWeb.Studio.PaneBuilder` — a chip stored BEFORE that validation
      existed renders as an empty list plus an explicit pane notice, instead of
      crashing the Studio LiveView.

  A non-map filter is `{:error, {nil, :not_a_map}}` — fail closed, never `:ok`.
  """
  @spec validate_filter_map(term()) :: :ok | {:error, {term(), term()}}
  def validate_filter_map(map) when is_map(map) do
    {groups, rest} = Map.pop(map, "$or")

    with :ok <- validate_or_groups(groups) do
      case Enum.find_value(rest, &offending_clause/1) do
        nil -> :ok
        {_field, _op} = bad -> {:error, bad}
      end
    end
  end

  def validate_filter_map(_other), do: {:error, {nil, :not_a_map}}

  # `$or` (task-02d4488c460185c0): absent, or a non-empty list of at most
  # `@max_or_branches` non-empty filter maps with no `$or` of their own, each
  # valid as a top-level map. Every branch is one id subquery, so the cap
  # bounds the SQL a single request can build.
  @max_or_branches 16

  @doc "The most branches one `$or` group may hold."
  @spec max_or_branches() :: pos_integer()
  def max_or_branches, do: @max_or_branches

  defp validate_or_groups(nil), do: :ok

  defp validate_or_groups(groups) when is_list(groups) and length(groups) > @max_or_branches,
    do: {:error, {"$or", :too_many_branches}}

  defp validate_or_groups([_ | _] = groups) do
    Enum.find_value(groups, :ok, fn
      %{"$or" => _} -> {:error, {"$or", :nested}}
      %{} = branch when map_size(branch) > 0 -> validate_filter_map(branch) |> or_error()
      _ -> {:error, {"$or", :malformed}}
    end)
  end

  defp validate_or_groups(_groups), do: {:error, {"$or", :malformed}}

  defp or_error(:ok), do: nil
  defp or_error(error), do: error

  @doc """
  Check a filter map for a list of `type` without reading any documents:
  every op has an SQL arm (`validate_filter_map/1`) and every `referencedBy` /
  `notReferencedBy` term names a document type, or a field of one, that the
  dataset's schemas declare. Returns `:ok` or `{:error, reason}`, the reason
  naming the field, the op and what is wrong.

  The declared desk (`Barkpark.Structure`) runs this per item, so an item whose
  filter cannot run is reported on that item instead of failing at render.
  """
  @spec check_filter(String.t(), String.t(), term(), keyword()) :: :ok | {:error, String.t()}
  def check_filter(type, dataset, filter_map, opts \\ []) do
    case validate_filter_map(filter_map) do
      :ok ->
        {groups, rest} = Map.pop(filter_map, "$or")

        for map <- [rest | List.wrap(groups)],
            do: resolve_reference_count_ops(map, type, dataset, opts)

        :ok

      {:error, {nil, :not_a_map}} ->
        {:error, "the filter is not a map of field => operators"}

      {:error, {field, op}} ->
        {:error,
         "filter on #{inspect(to_string(field))}: operator #{inspect(op)} is not supported there"}
    end
  rescue
    e in Barkpark.Content.InvalidFilterError ->
      {:error, "filter on #{inspect(to_string(e.field))}: #{Exception.message(e)}"}
  end

  # THE CHOKEPOINT. Every read reaches this through `base_query/4`, so validating
  # here — before a single clause is applied — is what makes the refusal total:
  # a door added later inherits it by construction rather than having to remember
  # its own guard. `QueryController` still pre-guards so the HTTP surface keeps
  # its field-naming envelope (and its ordering behind `forbidden_query_field/4`);
  # this is the floor under every OTHER door.
  @doc """
  Apply a query-API filter map (the `?filter[...]` grammar of
  `/v1/data/query`) to a document search query, so the search endpoint's
  filters run before its limit, count and facets (task-c7395e0d27e1121b). Same
  chokepoint, same refusal, same operators as a query read.
  """
  @spec apply_search_filters(Ecto.Queryable.t(), map(), String.t() | nil, String.t(), keyword()) ::
          Ecto.Query.t()
  def apply_search_filters(query, filter_map, type, dataset, opts) when is_map(filter_map),
    do: apply_filter_map(query, filter_map, type, dataset, opts)

  defp apply_filter_map(query, map, _type, _dataset, _opts) when map_size(map) == 0, do: query

  defp apply_filter_map(query, map, type, dataset, opts) do
    case validate_filter_map(map) do
      :ok -> :ok
      {:error, {field, op}} -> raise Barkpark.Content.InvalidFilterError.new(field, op)
    end

    {groups, map} = Map.pop(map, "$or")
    query = apply_or_groups(query, groups, type, dataset, opts)

    map =
      Today.in_filter(map, opts)
      |> resolve_reference_count_ops(type, dataset, opts)
      |> resolve_references_eq(type, dataset, opts)
      |> resolve_reference_id_text_ops(type, dataset, opts)

    Enum.reduce(map, query, fn
      {field, %{} = ops}, q -> apply_field_ops(q, field, ops)
      {field, value}, q -> apply_field_op(q, field, "eq", value)
    end)
  end

  # `$or` (task-02d4488c460185c0): a row matches when ANY branch matches. Each
  # branch is an ordinary filter map applied to its own id subquery of the
  # same type and dataset, so every op keeps its one SQL arm; the outer query
  # keeps all its scoping (workspace, owner, grants, perspective), so a group
  # can only narrow what the caller may already read.
  defp apply_or_groups(query, nil, _type, _dataset, _opts), do: query

  defp apply_or_groups(query, groups, type, dataset, opts) do
    condition =
      groups
      |> Enum.map(fn branch ->
        Document
        |> where([b], b.type == ^type)
        |> scope_to_dataset(dataset, opts)
        |> apply_filter_map(branch, type, dataset, opts)
        |> select([b], b.id)
      end)
      |> Enum.reduce(dynamic(false), fn branch_ids, acc ->
        dynamic([d], ^acc or d.id in subquery(branch_ids))
      end)

    where(query, ^condition)
  end

  # task-cecd2cb193365b71 — `filter[_references]=<id>` needs THIS type's own
  # reference-shaped field names (same `reference_field_names/1` the
  # `referencedBy`-family ops above already resolve through), so its SQL arm
  # can ALSO match a scalar reference field stored as a bare id string — the
  # shape `jsonb_path_exists`'s `{"_ref": id}` structural check alone can
  # never see. Scoped to fields the schema actually declares as references, so
  # an ordinary string field holding the same value as the probed id is never
  # mistaken for one. Same chokepoint, same two-arg schema lookup
  # `resolve_reference_count_ops/3` already runs for `referencedBy`.
  defp resolve_references_eq(%{"_references" => %{} = ops} = map, type, dataset, opts) do
    case Map.fetch(ops, "eq") do
      {:ok, id} when is_binary(id) ->
        ref_fields = type_reference_field_names(type, dataset, opts)
        Map.put(map, "_references", Map.put(ops, "eq", {id, ref_fields}))

      _ ->
        map
    end
  end

  # `filter[_references]=<id>` with NO bracketed op is `eq` SUGAR (the bare
  # scalar form every field supports) — reaches here as `"_references" => id`
  # directly, never the `%{"eq" => id}` shape the clause above matches. This
  # is the form the live report's own repro actually used.
  defp resolve_references_eq(%{"_references" => id} = map, type, dataset, opts)
       when is_binary(id) do
    ref_fields = type_reference_field_names(type, dataset, opts)
    Map.put(map, "_references", {id, ref_fields})
  end

  defp resolve_references_eq(map, _type, _dataset, _opts), do: map

  # `contains` and `notContains` on a field THIS type's schema declares as an
  # array of references (`arrayOf` whose members are all references, at any
  # depth of declared object fields: `bokbasen.themaCodes`) read the
  # references' ids, not the text of the array. Marked here, where the schema
  # is at hand, as `{:reference_ids, text}`; the schemas are read only when
  # such an op is asked.
  @reference_id_text_ops ["contains", "notContains"]

  defp resolve_reference_id_text_ops(map, type, dataset, opts) when is_binary(type) do
    asked =
      for {field, %{} = ops} <- map,
          not Map.has_key?(@column_field_ops, field),
          Enum.any?(@reference_id_text_ops, &is_binary(ops[&1])),
          do: field

    schema =
      asked != [] &&
        Enum.find(
          Barkpark.Content.Schema.list_schemas(dataset, tenancy_opts(opts)),
          &(&1.name == type)
        )

    if schema do
      for field <- asked,
          reference_array?(schema.fields, nested_segments(field)),
          reduce: map do
        acc ->
          Map.update!(acc, field, fn ops ->
            Map.new(ops, fn
              {op, v} when op in @reference_id_text_ops and is_binary(v) ->
                {op, {:reference_ids, v}}

              pair ->
                pair
            end)
          end)
      end
    else
      map
    end
  end

  defp resolve_reference_id_text_ops(map, _type, _dataset, _opts), do: map

  defp reference_array?(fields, [name | rest]) when is_list(fields) do
    Enum.any?(fields, fn
      %{"name" => ^name} = f when rest == [] -> pure_reference_array?(f)
      %{"name" => ^name, "fields" => inner} -> reference_array?(inner, rest)
      _ -> false
    end)
  end

  defp reference_array?(_fields, _segs), do: false

  defp pure_reference_array?(%{"type" => "arrayOf", "of" => %{"type" => "reference"}}), do: true

  defp pure_reference_array?(%{"type" => "arrayOf", "of" => [_ | _] = members}),
    do: Enum.all?(members, &match?(%{"type" => "reference"}, &1))

  defp pure_reference_array?(_field), do: false

  defp type_reference_field_names(type, dataset, opts) do
    schemas = Barkpark.Content.Schema.list_schemas(dataset, tenancy_opts(opts))

    case Enum.find(schemas, &(&1.name == type)) do
      nil -> []
      schema -> reference_field_names(schema)
    end
  end

  # The placeholder the SQL swaps for the candidate's published id, JSON-quoted.
  # A field with this name is never probed, so the swap cannot hit a key.
  @pid_slot_name "#pid#"
  @pid_slot "\"#pid#\""

  # `referencedBy` / `notReferencedBy` name the REFERENCING side. The value is a
  # comma list of terms, resolved once here against the schemas, at the
  # chokepoint that already has `dataset` and `opts`, so `apply_field_op/4`
  # stays a pure query builder:
  #
  #   * `product`          a document of that type references this one
  #   * `article,event`    a document of any of those types does
  #   * `*`                a document of any type does
  #   * `tag.parentTags`   a document of that type does, through that one field
  #
  # Sanity writes these as `count(*[_type == "product" && references(^._id)]) > 0`,
  # `_type in [...]`, `*[references(^._id)]` and `^._id in parentTags[]._ref`.
  # A list value (`["article", "event"]`) is the same as the comma form.
  #
  # READ THE DOCUMENTS, NOT `content_edges`. The edge table is a MATERIALISED
  # projection refreshed by `Barkpark.EdgeProjector`, correct for the graph
  # view and wrong for a desk list: an editor who has just linked a category
  # would keep seeing it under «Kategorier uten utgivelser» until the projector
  # next ran. The clause reads the referencing documents' own `content`.
  #
  # AN UNKNOWN TYPE OR FIELD IS A REFUSAL, not an empty list. A desk node with a
  # typo'd type would otherwise render an empty «med utgivelser» and a complete
  # «uten utgivelser»: two plausible-looking lists, both lies.
  defp resolve_reference_count_ops(map, type, dataset, opts) do
    Map.new(map, fn
      {field, %{} = ops} ->
        {field, Map.new(ops, &resolve_one_op(&1, field, type, dataset, opts))}

      other ->
        other
    end)
  end

  defp resolve_one_op({op, value}, field, type, dataset, opts)
       when op in @reference_count_ops do
    case reference_terms(value) do
      {:ok, terms} ->
        schemas = Barkpark.Content.Schema.list_schemas(dataset, tenancy_opts(opts))
        {op, {:referencing, reference_spec(terms, schemas, type, field, op)}}

      :error ->
        raise Barkpark.Content.InvalidFilterError.new(field, op)
    end
  end

  defp resolve_one_op(pair, _field, _type, _dataset, _opts), do: pair

  # The value as a list of trimmed, non-blank terms, or :error.
  defp reference_terms(value) when is_binary(value),
    do: value |> String.split(",") |> reference_terms()

  defp reference_terms([_ | _] = values) do
    if Enum.all?(values, &is_binary/1) do
      terms = Enum.map(values, &String.trim/1)
      if Enum.any?(terms, &(&1 == "")), do: :error, else: {:ok, Enum.uniq(terms)}
    else
      :error
    end
  end

  defp reference_terms(_), do: :error

  # The resolved clause, as two arms the SQL ORs:
  #
  #   * The `_ref` arm: a `{"_ref": id}` at ANY depth of a referencing document
  #     whose type is in `ref_types` (or any type, `any: true`), or at any depth
  #     under one named field (`ref_fields`, `{type, field}` pairs). This is
  #     Sanity's `references()`, and the GIN index `documents_content_refs_idx`
  #     answers it: one index probe per candidate row instead of a scan of the
  #     whole referencing type.
  #   * The probe arm: `{referencing type, JSON containment template}` pairs for
  #     the shape the `_ref` index cannot see. Studio stores a reference as a
  #     BARE id string (task-fcb752b43e11df9b), so for each reference field that
  #     can point at the candidate type the arm asks `content @> {"field": id}`
  #     (or `[id]` for an array field). The GIN index
  #     `documents_content_path_idx` answers these.
  defp reference_spec(terms, schemas, candidate_type, field, op) do
    by_name = Map.new(schemas, &{&1.name, &1})
    empty = %{any: false, ref_types: [], ref_fields: [], probes: []}

    Enum.reduce(terms, empty, fn term, acc ->
      case String.split(term, ".", parts: 2) do
        ["*"] ->
          probes =
            for s <- schemas, probe <- bare_probes(s, candidate_type), do: {s.name, probe}

          %{acc | any: true, probes: acc.probes ++ probes}

        [ref_type] ->
          schema = Map.get(by_name, ref_type) || refuse_reference(field, op, ref_type)
          probes = for probe <- bare_probes(schema, candidate_type), do: {ref_type, probe}
          %{acc | ref_types: acc.ref_types ++ [ref_type], probes: acc.probes ++ probes}

        [ref_type, ref_field] ->
          schema = Map.get(by_name, ref_type) || refuse_reference(field, op, ref_type)

          unless Enum.any?(schema.fields || [], &(&1["name"] == ref_field)) and
                   ref_field != @pid_slot_name do
            raise %{
              Barkpark.Content.InvalidFilterError.new(field, op)
              | message:
                  "filter #{op} names no field #{inspect(ref_field)} on document type " <>
                    "#{inspect(ref_type)}"
            }
          end

          probes = for probe <- field_probes(ref_field), do: {ref_type, probe}

          %{
            acc
            | ref_fields: acc.ref_fields ++ [{ref_type, ref_field}],
              probes: acc.probes ++ probes
          }
      end
    end)
    |> Map.update!(:ref_types, &Enum.uniq/1)
    |> Map.update!(:ref_fields, &Enum.uniq/1)
    |> Map.update!(:probes, &Enum.uniq/1)
  end

  defp refuse_reference(field, op, ref_type) do
    # The op is fine; the TYPE is unknown. Say that, not "unsupported operator".
    raise %{
      Barkpark.Content.InvalidFilterError.new(field, op)
      | message: "filter #{op} names no document type in this dataset: #{inspect(ref_type)}"
    }
  end

  # Bare-id templates for the schema's reference fields that can point at the
  # candidate type. A field whose targets are not declared can point anywhere.
  defp bare_probes(schema, candidate_type) do
    for {name, shape, targets} <- reference_fields(schema),
        name != @pid_slot_name,
        targets == :any or candidate_type == nil or candidate_type in targets do
      case shape do
        :scalar -> Jason.encode!(%{name => @pid_slot_name})
        :array -> Jason.encode!(%{name => [@pid_slot_name]})
      end
    end
  end

  # One named field, bare-id shapes. The `{"_ref": id}` shapes, at any depth
  # under the field, are the `_ref` arm's.
  defp field_probes(name),
    do: [Jason.encode!(%{name => @pid_slot_name}), Jason.encode!(%{name => [@pid_slot_name]})]

  # `{name, :scalar | :array, targets}` for every reference-shaped field:
  # a `reference`, or an `arrayOf` whose `of` is a reference or a LIST of
  # member types one of which is a reference (product.tilleggsressurser,
  # page.landingPageSections). `targets` is the list of type names the field
  # may point at, or `:any` when the schema does not say.
  defp reference_fields(schema) do
    for f <- schema.fields || [],
        is_binary(f["name"]),
        shape = reference_shape(f),
        shape != nil,
        do: {f["name"], elem(shape, 0), elem(shape, 1)}
  end

  defp reference_shape(%{"type" => "reference"} = f), do: {:scalar, ref_targets([f])}

  defp reference_shape(%{"type" => "arrayOf", "of" => %{} = of}) do
    if of["type"] == "reference", do: {:array, ref_targets([of])}
  end

  defp reference_shape(%{"type" => "arrayOf", "of" => members}) when is_list(members) do
    case Enum.filter(members, &(is_map(&1) and &1["type"] == "reference")) do
      [] -> nil
      refs -> {:array, ref_targets(refs)}
    end
  end

  defp reference_shape(_field), do: nil

  # A field's `to` (type names or `%{"type" => name}` maps) and `refType`.
  # Empty means undeclared, which is `:any`.
  defp ref_targets(specs) do
    targets =
      Enum.flat_map(specs, fn spec ->
        to =
          spec
          |> Map.get("to")
          |> List.wrap()
          |> Enum.map(fn
            %{"type" => t} -> t
            t -> t
          end)

        to ++ List.wrap(spec["refType"])
      end)
      |> Enum.filter(&is_binary/1)

    cond do
      targets == [] -> :any
      Enum.any?(specs, &(target_count(&1) == 0)) -> :any
      true -> Enum.uniq(targets)
    end
  end

  defp target_count(spec), do: length(List.wrap(spec["to"])) + length(List.wrap(spec["refType"]))

  # The `{name, type}` pairs `filter[_references]` reads (scalar fields stored
  # as a bare id). Same field walk as `referencedBy`, so a multi-type `arrayOf`
  # never crashes it either.
  defp reference_field_names(schema) do
    for {name, shape, _targets} <- reference_fields(schema),
        do: {name, if(shape == :scalar, do: "reference", else: "arrayOf")}
  end

  # The SQL. `d` is the candidate row; its PUBLISHED id (the `drafts.` prefix
  # dropped) is what every reference holds. `f` is a referencing document in
  # the same dataset, workspace and project. DRAFTS COUNT, like Sanity's desk:
  # a referencing draft twin is its own row.
  #
  # The `_ref` arm repeats `documents_content_refs_idx`'s expression word for
  # word (see `Barkpark.Groq.DocumentSource.references_any/1`), because
  # Postgres uses an expression index only for the same expression. The probe
  # arm builds its containment probes from text templates with `replace` and
  # `string_to_array` (no subquery), so the array is an index key and
  # `documents_content_path_idx` serves `@> ANY(...)`. The inner `unnest`
  # pairs each probe with its own type, so a probe from one type's schema
  # never matches a row of another type.
  defp reference_exists(query, spec, negate?) do
    # Every term adds to the `_ref` arm, so it is never empty; the probe arm is
    # empty when no reference field can hold a bare id of the candidate.
    %{any: any?, ref_types: types, ref_fields: ref_fields, probes: probes} = spec
    field_types = Enum.map(ref_fields, &elem(&1, 0))
    field_keys = Enum.map(ref_fields, &elem(&1, 1))
    templates = probes |> Enum.map(&elem(&1, 1)) |> Enum.join(<<30>>)
    probe_types = Enum.map(probes, &elem(&1, 0))

    cond =
      cond do
        probes == [] ->
          dynamic(
            [d],
            fragment(
              "EXISTS (SELECT 1 FROM documents f WHERE f.dataset IS NOT DISTINCT FROM ? AND f.dataset_id IS NOT DISTINCT FROM ? AND f.workspace_id IS NOT DISTINCT FROM ? AND f.project_id IS NOT DISTINCT FROM ? AND jsonb_path_query_array(f.content, 'strict $.** \\? (exists(@._ref))._ref') \\? (CASE WHEN ? LIKE 'drafts.%' THEN substring(? from 8) ELSE ? END)::text AND (?::boolean OR f.type = ANY(?::text[]) OR EXISTS (SELECT 1 FROM unnest(?::text[], ?::text[]) u(t, k) WHERE u.t = f.type AND jsonb_path_exists(f.content -> u.k, '$.** \\? (@._ref == $id)', jsonb_build_object('id', (CASE WHEN ? LIKE 'drafts.%' THEN substring(? from 8) ELSE ? END)::text)))))",
              d.dataset,
              d.dataset_id,
              d.workspace_id,
              d.project_id,
              d.doc_id,
              d.doc_id,
              d.doc_id,
              ^any?,
              type(^types, {:array, :string}),
              type(^field_types, {:array, :string}),
              type(^field_keys, {:array, :string}),
              d.doc_id,
              d.doc_id,
              d.doc_id
            )
          )

        true ->
          dynamic(
            [d],
            fragment(
              "EXISTS (SELECT 1 FROM documents f WHERE f.dataset IS NOT DISTINCT FROM ? AND f.dataset_id IS NOT DISTINCT FROM ? AND f.workspace_id IS NOT DISTINCT FROM ? AND f.project_id IS NOT DISTINCT FROM ? AND ((jsonb_path_query_array(f.content, 'strict $.** \\? (exists(@._ref))._ref') \\? (CASE WHEN ? LIKE 'drafts.%' THEN substring(? from 8) ELSE ? END)::text AND (?::boolean OR f.type = ANY(?::text[]) OR EXISTS (SELECT 1 FROM unnest(?::text[], ?::text[]) u(t, k) WHERE u.t = f.type AND jsonb_path_exists(f.content -> u.k, '$.** \\? (@._ref == $id)', jsonb_build_object('id', (CASE WHEN ? LIKE 'drafts.%' THEN substring(? from 8) ELSE ? END)::text))))) OR (f.content @> ANY(string_to_array(replace(?::text, ?::text, to_jsonb((CASE WHEN ? LIKE 'drafts.%' THEN substring(? from 8) ELSE ? END)::text)::text), chr(30))::jsonb[]) AND f.type = ANY(?::text[]) AND EXISTS (SELECT 1 FROM unnest(string_to_array(replace(?::text, ?::text, to_jsonb((CASE WHEN ? LIKE 'drafts.%' THEN substring(? from 8) ELSE ? END)::text)::text), chr(30))::jsonb[], ?::text[]) u(p, t) WHERE u.t = f.type AND f.content @> u.p))))",
              d.dataset,
              d.dataset_id,
              d.workspace_id,
              d.project_id,
              d.doc_id,
              d.doc_id,
              d.doc_id,
              ^any?,
              type(^types, {:array, :string}),
              type(^field_types, {:array, :string}),
              type(^field_keys, {:array, :string}),
              d.doc_id,
              d.doc_id,
              d.doc_id,
              ^templates,
              ^@pid_slot,
              d.doc_id,
              d.doc_id,
              d.doc_id,
              type(^probe_types, {:array, :string}),
              ^templates,
              ^@pid_slot,
              d.doc_id,
              d.doc_id,
              d.doc_id,
              type(^probe_types, {:array, :string})
            )
          )
      end

    if negate?,
      do: where(query, ^dynamic([d], not (^cond))),
      else: where(query, ^cond)
  end

  # `{field, ops}` -> the first {field, op} with no SQL arm, or nil.
  #
  # A bare `filter[field]=value` scalar carries no op (it is `eq` sugar) and is
  # always accepted. Two ops need their VALUE checked as well, because their
  # clauses are value-matched and a wrong value falls THROUGH to the catch-all:
  # `is` has clauses only for "null"/"notnull" (so `[is]=published`, a plausible
  # equality typo, would silently match everything), and `hasStrong` parses its
  # `<tag>:<min>` value with `parse_has_strong/1`.
  defp offending_clause({field, %{} = ops}) do
    cond do
      op = Enum.find(Map.keys(ops), fn op -> unsupported_op?(field, op) end) ->
        {field, op}

      Map.has_key?(ops, "is") and Map.get(ops, "is") not in ["null", "notnull"] ->
        {field, "is"}

      Map.has_key?(ops, "hasStrong") and parse_has_strong(Map.get(ops, "hasStrong")) == :error ->
        {field, "hasStrong"}

      # `nbetween` binds exactly TWO bounds (task-cecd2cb193365b71); any other
      # length has no clause and would fall to the catch-all and return every
      # row unfiltered — the same silent-unfiltered-set shape `hasStrong`
      # refuses. The list-shape-at-all check lives in the `@list_value_ops`
      # clause below; this is the length check ON TOP of it.
      Map.has_key?(ops, "nbetween") and not match?([_, _], Map.get(ops, "nbetween")) ->
        {field, "nbetween"}

      op = Enum.find(@reference_count_ops, fn op -> blank_type_value?(ops, op) end) ->
        {field, op}

      op =
          Enum.find(Map.keys(ops), fn op ->
            op not in @list_value_ops and op not in @reference_count_ops and
                non_scalar_op_value?(ops, op)
          end) ->
        {field, op}

      # `in`/`nin`/`nbetween` bind a LIST (the HTTP door splits their comma
      # form into one via `normalize_filter_op/1`); a scalar has no clause and
      # would fall to the catch-all.
      op = Enum.find(@list_value_ops, fn op -> non_list_op_value?(ops, op) end) ->
        {field, op}

      true ->
        nil
    end
  end

  defp offending_clause({_field, _scalar}), do: nil

  # An op is supported for THIS field when a clause exists for the pair. The
  # `doc_id`-only prefix ops are the one field-sensitive case; everything else is
  # field-generic.
  defp unsupported_op?(field, op) when is_binary(op) do
    cond do
      # The builder-only prefix spellings, on the id columns only. Checked FIRST
      # so the capability table below never has to carry a non-public spelling.
      op in @doc_id_only_ops ->
        field not in @id_fields

      # A promoted column answers from its own table, NOT from the global set:
      # an op with no clause for THIS column would otherwise read a JSONB key
      # that does not exist and return 0 rows at 200 OK.
      ops = Map.get(@column_field_ops, field) ->
        op not in ops

      # Schemaless content field — the generic arm handles the whole set.
      true ->
        op not in @valid_filter_ops
    end
  end

  defp unsupported_op?(_field, _op), do: true

  # `referencedBy` takes a comma list of terms, or a list of them; a blank term
  # anywhere is a refusal (`reference_terms/1` is the one parser).
  defp blank_type_value?(ops, op) do
    case Map.fetch(ops, op) do
      {:ok, v} -> reference_terms(v) == :error
      :error -> false
    end
  end

  defp non_scalar_op_value?(ops, op) do
    case Map.fetch(ops, op) do
      {:ok, v} -> is_list(v) or is_map(v)
      :error -> false
    end
  end

  defp non_list_op_value?(ops, op) do
    case Map.fetch(ops, op) do
      {:ok, v} -> not is_list(v)
      :error -> false
    end
  end

  # Some element of the array at the path is a reference whose id is LIKE the
  # pattern. The field is read once, as `in` reads it.
  @reference_id_match "EXISTS (SELECT 1 FROM (SELECT jsonb_extract_path(?, VARIADIC ?) AS v OFFSET 0) AS f, jsonb_array_elements(CASE WHEN jsonb_typeof(f.v) = 'array' THEN f.v ELSE '[]'::jsonb END) AS e WHERE e->>'_ref' ILIKE ?)"

  defp apply_field_ops(query, field, ops) do
    Enum.reduce(ops, query, fn {op, value}, q ->
      apply_field_op(q, field, op, value)
    end)
  end

  defp apply_field_op(query, "title", "eq", v), do: where(query, [d], d.title == ^v)

  defp apply_field_op(query, "title", "in", vs) when is_list(vs),
    do: where(query, [d], d.title in ^vs)

  defp apply_field_op(query, "title", "nin", vs) when is_list(vs),
    do: where(query, [d], d.title not in ^vs)

  defp apply_field_op(query, "title", "contains", v),
    do: where(query, [d], ilike(d.title, ^like_contains(v)))

  defp apply_field_op(query, "title", "notContains", v),
    do: where(query, [d], not ilike(fragment("coalesce(?, '')", d.title), ^like_contains(v)))

  # `references(id)`: some `_ref` anywhere in the content names `id` (the
  # structural {"_ref": id} shape, unscoped — unchanged), OR `id` is held as a
  # BARE STRING by a field THIS type's schema declares reference-shaped
  # (task-cecd2cb193365b71; task-da600cdc8482d1ca's ruling that both storage
  # shapes count, already honored by `reference_exists/4`'s referencedBy arm,
  # extended here). `ref_fields` is resolved by `resolve_references_eq/4`
  # before this clause ever runs, so the match stays schema-scoped: an
  # ordinary non-reference string field holding the same value as `id` is
  # never mistaken for a reference, because its name is never in `scalars` or
  # `arrays`.
  defp apply_field_op(query, "_references", "eq", {id, ref_fields})
       when is_binary(id) and is_list(ref_fields) do
    scalars = for {name, "reference"} <- ref_fields, do: name
    arrays = for {name, "arrayOf"} <- ref_fields, do: name

    where(
      query,
      [d],
      fragment(
        "jsonb_path_exists(?, '$.** \\? (@._ref == $id)', jsonb_build_object('id', ?::text))",
        d.content,
        ^id
      ) or
        fragment(
          "EXISTS (SELECT 1 FROM unnest(?::text[]) k WHERE ?->>k = ?)",
          ^scalars,
          d.content,
          ^id
        ) or
        fragment(
          "EXISTS (SELECT 1 FROM unnest(?::text[]) k WHERE jsonb_typeof(?->k) = 'array' AND ?->k @> to_jsonb(?::text))",
          ^arrays,
          d.content,
          d.content,
          ^id
        )
    )
  end

  # No type/schema resolved `ref_fields` for (an internal caller that never
  # ran `resolve_references_eq/4`, or a type with no schema at all) — degrade
  # to the original structural-only check rather than raising.
  defp apply_field_op(query, "_references", "eq", v) when is_binary(v),
    do:
      where(
        query,
        [d],
        fragment(
          "jsonb_path_exists(?, '$.** \\? (@._ref == $id)', jsonb_build_object('id', ?::text))",
          d.content,
          ^v
        )
      )

  defp apply_field_op(query, "title", "startsWith", v),
    do: where(query, [d], ilike(d.title, ^like_starts_with(v)))

  defp apply_field_op(query, "title", "endsWith", v),
    do: where(query, [d], ilike(d.title, ^like_ends_with(v)))

  defp apply_field_op(query, "title", "gt", v), do: where(query, [d], d.title > ^v)
  defp apply_field_op(query, "title", "gte", v), do: where(query, [d], d.title >= ^v)
  defp apply_field_op(query, "title", "lt", v), do: where(query, [d], d.title < ^v)
  defp apply_field_op(query, "title", "lte", v), do: where(query, [d], d.title <= ^v)
  defp apply_field_op(query, "title", "neq", v), do: where(query, [d], d.title != ^v)

  defp apply_field_op(query, "title", "neqOrMissing", v),
    do: where(query, [d], fragment("? IS DISTINCT FROM ?", d.title, ^v))

  defp apply_field_op(query, "title", "is", "null"), do: where(query, [d], is_nil(d.title))

  defp apply_field_op(query, "title", "is", "notnull"),
    do: where(query, [d], not is_nil(d.title))

  # `_createdAt` / `_updatedAt` filter on the timestamp COLUMNS (inserted_at /
  # updated_at). The response envelope exposes both reserved keys and `order`
  # already supports them, but filtering silently fell through to the generic
  # JSONB handler (no `content->>'_createdAt'` key → empty result). Map the
  # reserved key to its column and compare against the parsed ISO8601 value.
  # Comparison ops only; an unparseable value is a no-op so a bad date can never
  # raise. Must precede the generic `field` clauses below.
  defp apply_field_op(query, "_createdAt", op, v) when op in ~w(gt gte lt lte eq neq),
    do: apply_ts_op(query, :inserted_at, op, v)

  defp apply_field_op(query, "_updatedAt", op, v) when op in ~w(gt gte lt lte eq neq),
    do: apply_ts_op(query, :updated_at, op, v)

  # task-cecd2cb193365b71 — Sanity's "is not [that day]" needs the EXCLUSION
  # of a range, which the filter grammar had no op for at all (not an
  # inversion of an existing `between`; there was none). Inclusive on both
  # bounds, matching how `gte`/`lte` already read.
  defp apply_field_op(query, "_createdAt", "nbetween", [a, b]),
    do: apply_ts_nbetween(query, :inserted_at, a, b)

  defp apply_field_op(query, "_updatedAt", "nbetween", [a, b]),
    do: apply_ts_nbetween(query, :updated_at, a, b)

  defp apply_field_op(query, "status", "eq", v), do: where(query, [d], d.status == ^v)

  defp apply_field_op(query, "status", "in", vs) when is_list(vs),
    do: where(query, [d], d.status in ^vs)

  defp apply_field_op(query, "status", "nin", vs) when is_list(vs),
    do: where(query, [d], d.status not in ^vs)

  defp apply_field_op(query, "status", "neq", v), do: where(query, [d], d.status != ^v)
  defp apply_field_op(query, "status", "is", "null"), do: where(query, [d], is_nil(d.status))

  defp apply_field_op(query, "status", "is", "notnull"),
    do: where(query, [d], not is_nil(d.status))

  # WIDENED (gfr-w1-per-field-op-table). `status` is a PROMOTED COLUMN, so these
  # three fell through to the generic JSONB arm and read `content->>'status'` —
  # a key that does not exist on a column-backed field — returning 0 rows at
  # 200 OK. Same `ilike` idiom as `title`, which has carried the full set all
  # along; widening beats refusing here because the op is meaningful on the
  # column and a working filter is what the caller asked for.
  defp apply_field_op(query, "status", "contains", v),
    do: where(query, [d], ilike(d.status, ^like_contains(v)))

  defp apply_field_op(query, "status", "startsWith", v),
    do: where(query, [d], ilike(d.status, ^like_starts_with(v)))

  defp apply_field_op(query, "status", "endsWith", v),
    do: where(query, [d], ilike(d.status, ^like_ends_with(v)))

  # doc_id operators — desk-group filters (e.g. drafts. prefix) need this.
  defp apply_field_op(query, "doc_id", "eq", v), do: where(query, [d], d.doc_id == ^v)

  defp apply_field_op(query, "doc_id", "in", vs) when is_list(vs),
    do: where(query, [d], d.doc_id in ^vs)

  defp apply_field_op(query, "doc_id", "nin", vs) when is_list(vs),
    do: where(query, [d], d.doc_id not in ^vs)

  defp apply_field_op(query, "doc_id", "starts_with", v),
    do: where(query, [d], like(d.doc_id, ^like_starts_with(v)))

  defp apply_field_op(query, "doc_id", "not_starts_with", v),
    do: where(query, [d], not like(d.doc_id, ^like_starts_with(v)))

  # WIDENED (gfr-w1-per-field-op-table). The worst case of the class: doc_id
  # PREFIX filtering was unreachable by ANY spelling. The column clause is
  # `starts_with` (snake, builder-only, no public wire form), while the public
  # allowlist carries only `startsWith` (camel) — which fell through to JSONB
  # and matched nothing. `startsWith` now hits the column.
  #
  # This does NOT put `starts_with` on the wire. The snake spellings stay
  # builder-only exactly as `@doc_id_only_ops` documents, and
  # `filter_ops_test.exs` "the door stays narrower than the builder" reds if
  # that ever changes. What is fixed here is a DOCUMENTED op that silently lied.
  defp apply_field_op(query, "doc_id", "neq", v), do: where(query, [d], d.doc_id != ^v)

  defp apply_field_op(query, "doc_id", "contains", v),
    do: where(query, [d], ilike(d.doc_id, ^like_contains(v)))

  defp apply_field_op(query, "doc_id", "startsWith", v),
    do: where(query, [d], ilike(d.doc_id, ^like_starts_with(v)))

  defp apply_field_op(query, "doc_id", "endsWith", v),
    do: where(query, [d], ilike(d.doc_id, ^like_ends_with(v)))

  # `_id` is the id field clients SEE in responses (it carries the physical doc_id,
  # drafts. prefix and all). Filtering should use that same name, so alias every
  # `_id` op to the doc_id column — `.eq('_id', x)` / `.in('_id', ids)` now work
  # (batch-fetch a known id-list in one request) instead of silently matching none.
  defp apply_field_op(query, "_id", op, v), do: apply_field_op(query, "doc_id", op, v)

  # `type` operators — the last promoted column with NO clause at all, so BOTH
  # its spellings read `content->>'type'` and could only ever return 0 rows at
  # 200 OK (task-20c081f70cb8d85e). Measured on the unpatched tree, on a route
  # where every row matches: `filter[_type][eq]=post` -> 0 of 3. Worse than a
  # missing feature — a board audit reading that zero writes down "absent" for
  # a type that is fully present.
  #
  # WHY PROMOTING THE BARE SPELLING IS SAFE, and not the judgement call it looks
  # like: `type` is on `Barkpark.Content.Writer`'s `@reserved_in` list
  # (writer.ex:Writer.from_envelope/1, the `@reserved_in` list) and `Map.drop`ped
  # from `content` on EVERY write in that same function, alongside `doc_id`, `title` and `status`. No document can
  # carry a `type` content key — verified by writing one and reading the row
  # back: `%{"_id" => "p1", "title" => "X", "type" => "park", "mood" => "sunny"}`
  # stores `content == %{"mood" => "sunny"}`. So there is no schemaless caller
  # whose working JSONB filter this could break; the only thing bare `type`
  # could match before was nothing at all.
  defp apply_field_op(query, "type", "eq", v), do: where(query, [d], d.type == ^v)

  defp apply_field_op(query, "type", "neq", v), do: where(query, [d], d.type != ^v)

  defp apply_field_op(query, "type", "in", vs) when is_list(vs),
    do: where(query, [d], d.type in ^vs)

  defp apply_field_op(query, "type", "nin", vs) when is_list(vs),
    do: where(query, [d], d.type not in ^vs)

  defp apply_field_op(query, "type", "contains", v),
    do: where(query, [d], ilike(d.type, ^like_contains(v)))

  defp apply_field_op(query, "type", "startsWith", v),
    do: where(query, [d], ilike(d.type, ^like_starts_with(v)))

  defp apply_field_op(query, "type", "endsWith", v),
    do: where(query, [d], ilike(d.type, ^like_ends_with(v)))

  # `_type` is the spelling clients SEE in every response body, so filtering
  # should use that same name — the exact argument the `_id` -> `doc_id` alias
  # above makes, for the sibling column.
  defp apply_field_op(query, "_type", op, v), do: apply_field_op(query, "type", op, v)

  # A desk filter is JSON, so its value can be a boolean or a number
  # (`{"content.isCustom": {"neq": true}}` on the twin's «Roller (PIM)»,
  # `{"content.hitCount": {"gt": 0}}` on «Mest besøkte»). The column side is
  # text, so the value travels as its JSON text: `true` reads "true", and the
  # range ops still parse "0" into their numeric compare. A raw boolean or
  # number reached Postgrex as a text parameter and the list pane, and with it
  # every document opened from it, answered 500 (task-592dee75ffef0c06).
  defp apply_field_op(query, field, op, v)
       when op in ["eq", "neq", "neqOrMissing", "gt", "gte", "lt", "lte"] and
              (is_boolean(v) or is_number(v)) and
              field not in ["title", "status", "doc_id", "_id", "type", "_type"],
       do: apply_field_op(query, field, op, json_scalar_text(v))

  defp apply_field_op(query, field, "eq", v) do
    if nested_path?(field) do
      segs = nested_segments(field)

      where(
        query,
        [d],
        fragment("jsonb_extract_path_text(?, VARIADIC ?) = ?", d.content, ^segs, ^v)
      )
    else
      where(query, [d], fragment("?->>? = ?", d.content, ^field, ^v))
    end
  end

  # `neq` uses strict SQL `<>`, so rows where the field is NULL/absent are
  # EXCLUDED (NULL <> v is NULL → false), as Strapi's `$ne`. Sanity's GROQ `!=`
  # KEEPS them; that is `neqOrMissing` below.
  defp apply_field_op(query, field, "neq", v) do
    if nested_path?(field) do
      segs = nested_segments(field)

      where(
        query,
        [d],
        fragment("jsonb_extract_path_text(?, VARIADIC ?) <> ?", d.content, ^segs, ^v)
      )
    else
      where(query, [d], fragment("?->>? <> ?", d.content, ^field, ^v))
    end
  end

  # `neqOrMissing` (task-728fb2adbd900f8f) is Sanity's `!=`: a document whose
  # field is absent or null counts as not equal, so `{"isHidden":
  # {"neqOrMissing": true}}` lists every series not marked hidden (418 of 459
  # on the twin, where `neq` listed 1). SQL `IS DISTINCT FROM` is exactly that.
  defp apply_field_op(query, field, "neqOrMissing", v) do
    segs = nested_segments(field)

    where(
      query,
      [d],
      fragment("jsonb_extract_path_text(?, VARIADIC ?) IS DISTINCT FROM ?", d.content, ^segs, ^v)
    )
  end

  # `in` matches a scalar field whose value is one of the values, and an array
  # field that holds one of them (task-1c1558e9c5d9eda3). An array element
  # matches the way `has` matches one: its own text, or the `_ref` of a
  # reference. `filter[BookGroupCodes][in]=801,802` used to compare the text
  # of the whole array, `["801"]`, with each value and matched nothing.
  #
  # The field is read once per row: the inner `SELECT ... OFFSET 0` keeps the
  # planner from copying the extract into each use, and each copy would
  # decompress the stored `content` again.
  #
  # The test reads `content`, so on its own it decompressed every document of
  # the type: `filter[bokbasen.themaCodes][in]=thema.LBB,thema.LNDC` over
  # 18,000 products took 0.8 to 2 s warm and 6.6 s cold to keep 26. A
  # containment test in front of it (`in_probes/2`) is one that
  # `documents_content_path_idx` answers, so only the rows it finds are
  # decompressed; the test above still decides.
  defp apply_field_op(query, field, "in", vs) when is_list(vs) do
    segs = nested_segments(field)

    query
    |> in_prefilter(in_probes(segs, vs))
    |> where(
      [d],
      fragment(
        "EXISTS (SELECT 1 FROM (SELECT jsonb_extract_path(?, VARIADIC ?) AS v OFFSET 0) AS f WHERE CASE WHEN jsonb_typeof(f.v) = 'array' THEN EXISTS (SELECT 1 FROM jsonb_array_elements(f.v) AS e WHERE e #>> '{}' = ANY(?) OR e->>'_ref' = ANY(?)) ELSE f.v #>> '{}' = ANY(?) END)",
        d.content,
        ^segs,
        ^vs,
        ^vs,
        ^vs
      )
    )
  end

  # `nin` = NOT IN. `<> ALL` excludes NULL/absent rows (NULL <> ALL → NULL →
  # false), consistent with `neq`. Matches Strapi `$notIn`.
  defp apply_field_op(query, field, "nin", vs) when is_list(vs) do
    if nested_path?(field) do
      segs = nested_segments(field)

      where(
        query,
        [d],
        fragment("jsonb_extract_path_text(?, VARIADIC ?) <> ALL(?)", d.content, ^segs, ^vs)
      )
    else
      where(query, [d], fragment("?->>? <> ALL(?)", d.content, ^field, ^vs))
    end
  end

  # On a field the schema declares as an array of references
  # (`resolve_reference_id_text_ops/4`), `contains` reads the references' ids:
  # `filter[bokbasen.themaCodes][contains]=thema.LBB` keeps a product holding
  # a reference to `thema.LBB` or `thema.LBBR`. The text of the whole array,
  # which the clause below reads, also holds each element's `_key`, `_type`
  # and `_weak`, so `contains=reference` matched every product.
  #
  # The element test reads `content`, which decompressed every product: 0.9 s
  # warm over 18,000 to keep 42. The trigram index
  # `documents_content_refs_trgm_idx` holds the text of every `_ref` in a
  # document, which contains the matched id, so the ILIKE on it narrows the
  # rows first. The index text is JSON, so a value holding a character JSON
  # escapes (`"`, `\`, a control character) is not narrowed.
  defp apply_field_op(query, field, "contains", {:reference_ids, v}) do
    pattern = like_contains(v)

    query
    |> refs_text_prefilter(v, pattern)
    |> where([d], fragment(@reference_id_match, d.content, ^nested_segments(field), ^pattern))
  end

  defp apply_field_op(query, field, "contains", v),
    do: apply_ilike(query, field, like_contains(v))

  # A document without the field holds no reference whose id contains the text.
  defp apply_field_op(query, field, "notContains", {:reference_ids, v}) do
    where(
      query,
      [d],
      not fragment(@reference_id_match, d.content, ^nested_segments(field), ^like_contains(v))
    )
  end

  # `notContains` (task-aaf4d51bf8a51aec) is Sanity's `!(field match …)`: a
  # document WITHOUT the field does not contain the text, so it matches — the
  # coalesce keeps an absent value from turning the NOT into NULL.
  defp apply_field_op(query, field, "notContains", v) do
    segs = nested_segments(field)

    where(
      query,
      [d],
      fragment(
        "coalesce(jsonb_extract_path_text(?, VARIADIC ?), '') NOT ILIKE ?",
        d.content,
        ^segs,
        ^like_contains(v)
      )
    )
  end

  # `nhas` — the array does not hold the value; no array holds nothing. The
  # element test is `has`'s, negated.
  defp apply_field_op(query, field, "nhas", v) do
    segs = nested_segments(field)

    where(
      query,
      [d],
      fragment(
        "NOT EXISTS (SELECT 1 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(jsonb_extract_path(?, VARIADIC ?)) = 'array' THEN jsonb_extract_path(?, VARIADIC ?) ELSE '[]'::jsonb END) AS e WHERE e->>'_ref' = ? OR e #>> '{}' = ?)",
        d.content,
        ^segs,
        d.content,
        ^segs,
        ^v,
        ^v
      )
    )
  end

  # Array length; no array counts 0. A value that is not an integer has no
  # clause here — the door refuses it first (`parse_count/1`).
  defp apply_field_op(query, field, op, v) when op in @count_ops do
    case parse_count(v) do
      {:ok, n} -> where(query, ^count_compare(op, nested_segments(field), n))
      :error -> raise Barkpark.Content.InvalidFilterError.new(field, op)
    end
  end

  defp apply_field_op(query, field, "startsWith", v),
    do: apply_ilike(query, field, like_starts_with(v))

  defp apply_field_op(query, field, "endsWith", v),
    do: apply_ilike(query, field, like_ends_with(v))

  # Range comparisons. A JSONB value pulled as TEXT compares LEXICALLY ("10" < "5"
  # → rank 10 wrongly excluded), so when the filter value parses as a number AND
  # the stored value is a JSON number, compare numerically (the parsed number
  # rides as a bound param so Postgrex encodes it as numeric); otherwise keep the
  # text compare so string-stored fields stay "stringly" (no regression).
  # Extraction goes through `jsonb_extract_path[_text]` over the dot-split
  # segments, so a NESTED path (`price.amount`) compares the same as a top-level
  # field — matching the `eq` op (previously the range ops looked up a literal key
  # named "price.amount" and silently matched nothing). The CASE guards the
  # `::numeric` cast, so non-number rows never raise. All inputs are bound params.
  defp apply_field_op(query, field, "gt", v) do
    segs = nested_segments(field)

    case parse_number(v) do
      {:ok, n} ->
        where(
          query,
          [d],
          fragment(
            "CASE WHEN jsonb_typeof(jsonb_extract_path(?, VARIADIC ?)) = 'number' THEN (jsonb_extract_path_text(?, VARIADIC ?))::numeric > ? ELSE jsonb_extract_path_text(?, VARIADIC ?) > ? END",
            d.content,
            ^segs,
            d.content,
            ^segs,
            ^n,
            d.content,
            ^segs,
            ^v
          )
        )

      :error ->
        where(
          query,
          [d],
          fragment("jsonb_extract_path_text(?, VARIADIC ?) > ?", d.content, ^segs, ^v)
        )
    end
  end

  defp apply_field_op(query, field, "gte", v) do
    segs = nested_segments(field)

    case parse_number(v) do
      {:ok, n} ->
        where(
          query,
          [d],
          fragment(
            "CASE WHEN jsonb_typeof(jsonb_extract_path(?, VARIADIC ?)) = 'number' THEN (jsonb_extract_path_text(?, VARIADIC ?))::numeric >= ? ELSE jsonb_extract_path_text(?, VARIADIC ?) >= ? END",
            d.content,
            ^segs,
            d.content,
            ^segs,
            ^n,
            d.content,
            ^segs,
            ^v
          )
        )

      :error ->
        where(
          query,
          [d],
          fragment("jsonb_extract_path_text(?, VARIADIC ?) >= ?", d.content, ^segs, ^v)
        )
    end
  end

  defp apply_field_op(query, field, "lt", v) do
    segs = nested_segments(field)

    case parse_number(v) do
      {:ok, n} ->
        where(
          query,
          [d],
          fragment(
            "CASE WHEN jsonb_typeof(jsonb_extract_path(?, VARIADIC ?)) = 'number' THEN (jsonb_extract_path_text(?, VARIADIC ?))::numeric < ? ELSE jsonb_extract_path_text(?, VARIADIC ?) < ? END",
            d.content,
            ^segs,
            d.content,
            ^segs,
            ^n,
            d.content,
            ^segs,
            ^v
          )
        )

      :error ->
        where(
          query,
          [d],
          fragment("jsonb_extract_path_text(?, VARIADIC ?) < ?", d.content, ^segs, ^v)
        )
    end
  end

  defp apply_field_op(query, field, "lte", v) do
    segs = nested_segments(field)

    case parse_number(v) do
      {:ok, n} ->
        where(
          query,
          [d],
          fragment(
            "CASE WHEN jsonb_typeof(jsonb_extract_path(?, VARIADIC ?)) = 'number' THEN (jsonb_extract_path_text(?, VARIADIC ?))::numeric <= ? ELSE jsonb_extract_path_text(?, VARIADIC ?) <= ? END",
            d.content,
            ^segs,
            d.content,
            ^segs,
            ^n,
            d.content,
            ^segs,
            ^v
          )
        )

      :error ->
        where(
          query,
          [d],
          fragment("jsonb_extract_path_text(?, VARIADIC ?) <= ?", d.content, ^segs, ^v)
        )
    end
  end

  # task-cecd2cb193365b71 — the content-field sibling of `_createdAt`/
  # `_updatedAt`'s `nbetween` arm above, same number-or-text CASE the
  # `gt`/`gte`/`lt`/`lte` arms use: a JSON number compares numerically
  # (ISO date/datetime STRINGS compare correctly as plain text, same as every
  # other range op on this field already does), anything else stays text.
  # `NOT (a <= value <= b)`, both bounds inclusive.
  defp apply_field_op(query, field, "nbetween", [a, b]) do
    segs = nested_segments(field)

    case {parse_number(a), parse_number(b)} do
      {{:ok, na}, {:ok, nb}} ->
        where(
          query,
          [d],
          fragment(
            "CASE WHEN jsonb_typeof(jsonb_extract_path(?, VARIADIC ?)) = 'number' THEN NOT ((jsonb_extract_path_text(?, VARIADIC ?))::numeric BETWEEN ? AND ?) ELSE NOT (jsonb_extract_path_text(?, VARIADIC ?) BETWEEN ? AND ?) END",
            d.content,
            ^segs,
            d.content,
            ^segs,
            ^na,
            ^nb,
            d.content,
            ^segs,
            ^a,
            ^b
          )
        )

      _ ->
        where(
          query,
          [d],
          fragment(
            "NOT (jsonb_extract_path_text(?, VARIADIC ?) BETWEEN ? AND ?)",
            d.content,
            ^segs,
            ^a,
            ^b
          )
        )
    end
  end

  # `has` — array-membership: matches docs whose array field contains the value,
  # as a Sanity-style `{_ref}` object (references) OR a plain scalar. The scalar
  # arm matches on the element's TEXT form (`e #>> '{}'` renders 2021 → "2021",
  # true → "true", "x" → "x"), so it covers every scalar the SDK's `has` accepts
  # — string | number | boolean. (The prior `e = to_jsonb(?::text)` only matched
  # JSON *string* elements, so `has(years, 2021)` over [2020, 2021] silently
  # missed.) The CASE guards non-array/absent fields so they no-match instead of
  # erroring. Extraction goes through `jsonb_extract_path` over the dot-split
  # segments, so a NESTED array (`meta.tags has tag-x`) works like a top-level one
  # — matching the other ops. Field + value ride as bound params (injection-safe).
  defp apply_field_op(query, field, "has", v) do
    segs = nested_segments(field)

    where(
      query,
      [d],
      fragment(
        "EXISTS (SELECT 1 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(jsonb_extract_path(?, VARIADIC ?)) = 'array' THEN jsonb_extract_path(?, VARIADIC ?) ELSE '[]'::jsonb END) AS e WHERE e->>'_ref' = ? OR e #>> '{}' = ?)",
        d.content,
        ^segs,
        d.content,
        ^segs,
        ^v,
        ^v
      )
    )
  end

  # `hasStrong` — weighted-tag membership with a strength floor (authoring-
  # excellence D20): matches docs whose array field contains a WEIGHTED entry
  # named `tag` with `strength >= min`. The wire value is ONE scalar
  # `<tag>:<min_strength>` split at the LAST colon (tag names may carry
  # colons; the strength never does). Legacy flat-string elements are ignored
  # by construction (`->>` on a scalar element is NULL) and a non-numeric
  # `strength` never casts (CASE-guarded), so a mixed-shape corpus can't
  # raise. The array CASE guard mirrors `has`. A value that doesn't parse is a
  # no-op here, matching the strict-parser convention (`parse_number`,
  # `parse_ts`) — the public wire is 400-guarded up front by the controller's
  # `invalid_filter` check, which calls `parse_has_strong/1` too.
  # ── REFERENCE-COUNT OPS (Gyldendal parity E9) ─────────────────────────────
  #
  # Sanity's agency desk has three lists Barkpark's filter language could not
  # express, because each is a CORRELATED SUBQUERY over a different type:
  #
  #   _type == "category" && count(*[_type == "publication" && references(^._id)]) > 0
  #   _type == "author"   && count(*[_type == "publication" && references(^._id)]) > 0
  #   _type == "category" && count(*[_type == "publication" && references(^._id)]) == 0
  #
  # Only `> 0` and `== 0` appear in the real desk, so these two ops answer
  # EXISTENCE and not a count. That is deliberate: an op named for a count would
  # promise arithmetic this clause does not do, and the desk has never asked for
  # it. They are also BUILDER-ONLY (`@doc_id_only_ops`), because the public wire
  # door has no vocabulary for a subquery and a desk node is the only caller.
  #
  # TENANCY RIDES ON THE OUTER ROW, NOT ON opts. The referencing document must
  # sit in the SAME dataset, workspace and project as the row being filtered, so
  # the subquery correlates to `d`'s own scope columns rather than to a bound
  # parameter. A call site cannot forget to scope it, because there is nothing
  # to pass: a neighbour tenant's publication can never satisfy the EXISTS.
  #
  # THE COMPARISON IS AGAINST THE PUBLISHED ID, not the row's own `doc_id`. A
  # draft row is stored as `drafts.<id>` while every reference field holds the
  # PUBLISHED id, so comparing `doc_id` verbatim answers false for every draft
  # twin — the same reason `Edges.find_referencing_docs/3` opens with
  # `DraftId.published_id/1`.
  #
  # DRAFTS COUNT, like Sanity's desk. A referencing draft twin is its own row,
  # and an editor who has linked a category from an unsaved publication expects
  # that category to leave the «uten utgivelser» list at once.
  defp apply_field_op(query, field, "referencedBy", {:referencing, spec})
       when field in @id_fields do
    reference_exists(query, spec, false)
  end

  defp apply_field_op(query, field, "notReferencedBy", {:referencing, spec})
       when field in @id_fields do
    reference_exists(query, spec, true)
  end

  defp apply_field_op(query, field, "hasStrong", v) do
    case parse_has_strong(v) do
      {:ok, tag, min} ->
        segs = nested_segments(field)

        where(
          query,
          [d],
          fragment(
            "EXISTS (SELECT 1 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(jsonb_extract_path(?, VARIADIC ?)) = 'array' THEN jsonb_extract_path(?, VARIADIC ?) ELSE '[]'::jsonb END) AS e WHERE e->>'tag' = ? AND (CASE WHEN jsonb_typeof(e->'strength') = 'number' THEN (e->>'strength')::numeric ELSE NULL END) >= ?)",
            d.content,
            ^segs,
            d.content,
            ^segs,
            ^tag,
            ^min
          )
        )

      # A value that does not parse used to return the query UNCHANGED, so a
      # malformed `hasStrong` silently returned EVERY row. It is a refusal now —
      # `validate_filter_map/1` catches this shape up front at the chokepoint, so
      # reaching here means a caller built the clause past that check; either way
      # the answer is a 400, never a silent unfiltered set.
      :error ->
        raise Barkpark.Content.InvalidFilterError.new(field, "hasStrong")
    end
  end

  # `is` — null/absence on a content field. `eq(field, null)` → IS NULL (matches an
  # absent key OR an explicit JSON null, since `->>` of a JSON null is SQL NULL);
  # `neq(field, null)` → IS NOT NULL. Nested-aware via segs, like the other ops.
  defp apply_field_op(query, field, "is", "null") do
    segs = nested_segments(field)

    where(
      query,
      [d],
      fragment("jsonb_extract_path_text(?, VARIADIC ?) IS NULL", d.content, ^segs)
    )
  end

  defp apply_field_op(query, field, "is", "notnull") do
    segs = nested_segments(field)

    where(
      query,
      [d],
      fragment("jsonb_extract_path_text(?, VARIADIC ?) IS NOT NULL", d.content, ^segs)
    )
  end

  # THE CATCH-ALL, which used to `do: query` — an unsupported clause vanished and
  # the caller got the UNFILTERED set. It is a structural backstop now: with
  # `apply_filter_map/2` validating up front, nothing should reach here, and if a
  # future clause is deleted or a new op is documented without an arm, this
  # refuses loudly instead of over-returning silently.
  defp apply_field_op(_query, field, op, _value),
    do: raise(Barkpark.Content.InvalidFilterError.new(field, op))

  # The rows holding a probe, looked up one probe at a time in
  # `documents_content_path_idx`, as `Barkpark.Groq.DocumentSource` looks up
  # long `in` lists. Never `content @> ANY(probes)` on the row: when Postgres
  # filters rows with it instead of using the index, it decompresses
  # `content` once per probe, and 200 ISBNs (1,200 probes) over 18,000
  # products took 229 s instead of 0.2 s. `OFFSET 0` keeps the lookup per
  # probe. The ids span every dataset; the rest of the query scopes them.
  defp in_prefilter(query, []), do: query

  defp in_prefilter(query, probes),
    do:
      where(
        query,
        [d],
        fragment(
          "? = ANY(ARRAY(SELECT x.id FROM unnest(CAST(? AS jsonb[])) AS p(probe) CROSS JOIN LATERAL (SELECT s.id FROM documents AS s WHERE s.content @> p.probe OFFSET 0) AS x))",
          d.id,
          type(^probes, {:array, :string})
        )
      )

  # Containment probes for `in`, as JSON text: a document `in` keeps contains
  # at least one of them, so they can only narrow the rows `in` tests. For
  # each value `v`, the field may hold `v` itself, an array holding `v`, or an
  # array holding `{"_ref": v}`. A value that parses as JSON other than a
  # string or null (`801`, `true`, `{"a":1}`) adds the same three shapes with
  # the parsed value, because `#>> '{}'` of a stored number or object is its
  # JSON text. No probes, so no narrowing, when a path segment could index an
  # array (`items.0`), which a containment probe cannot express, or when a
  # value is not a string.
  defp in_probes(segs, vs) do
    if vs != [] and Enum.all?(vs, &is_binary/1) and not Enum.any?(segs, &array_index?/1) do
      for v <- vs,
          x <- [v | parsed_json(v)],
          shape <- [x, [x], [%{"_ref" => x}]],
          uniq: true,
          do: Jason.encode!(List.foldr(segs, shape, &%{&1 => &2}))
    else
      []
    end
  end

  # What `jsonb_extract_path` reads as an array position.
  defp array_index?(seg), do: seg =~ ~r/^\s*[+-]?\d+$/

  defp parsed_json(v) do
    case Jason.decode(v) do
      {:ok, x} when not is_binary(x) and not is_nil(x) -> [x]
      _ -> []
    end
  rescue
    _ -> []
  end

  # The expression `documents_content_refs_trgm_idx` is built on, word for
  # word: the `_ref` of every object at any depth (the expression of
  # `documents_content_refs_idx`), as JSON text. A value with no run of three
  # letters or digits gives the index no trigram to look up, so it is not
  # narrowed either.
  defp refs_text_prefilter(query, v, pattern) do
    if v =~ ~r/["\\\x00-\x1f]/ or not (v =~ ~r/[[:alnum:]]{3}/u) do
      query
    else
      where(
        query,
        [d],
        fragment(
          "jsonb_path_query_array(?, 'strict $.** \\? (exists(@._ref))._ref')::text ILIKE ?",
          d.content,
          ^pattern
        )
      )
    end
  end

  @doc """
  Parse a `hasStrong` filter value — `"<tag>:<min_strength>"`, split at the
  LAST colon — into `{:ok, tag, min}` | `:error`. Public so the HTTP layer can
  reject a malformed value up front (422 `invalid_filter`, fail-closed) with
  the SAME grammar the SQL arm uses; one parser, two callers.
  """
  @spec parse_has_strong(term()) :: {:ok, String.t(), integer()} | :error
  def parse_has_strong(v) when is_binary(v) do
    with [_, _ | _] = parts <- String.split(v, ":"),
         {min_s, tag_parts} <- List.pop_at(parts, -1),
         tag when tag != "" <- Enum.join(tag_parts, ":"),
         {min, ""} <- Integer.parse(min_s) do
      {:ok, tag, min}
    else
      _ -> :error
    end
  end

  def parse_has_strong(_), do: :error

  @doc "An array-length op's value: a non-negative integer, as `{:ok, n}`, or `:error`."
  @spec parse_count(term()) :: {:ok, non_neg_integer()} | :error
  def parse_count(v) when is_integer(v) and v >= 0, do: {:ok, v}

  def parse_count(v) when is_binary(v) do
    case Integer.parse(String.trim(v)) do
      {n, ""} when n >= 0 -> {:ok, n}
      _ -> :error
    end
  end

  def parse_count(_), do: :error

  @doc "The array-length operators."
  @spec count_ops() :: [String.t()]
  def count_ops, do: @count_ops

  defp count_compare(op, segs, n) do
    len =
      dynamic(
        [d],
        fragment(
          "coalesce(jsonb_array_length(CASE WHEN jsonb_typeof(jsonb_extract_path(?, VARIADIC ?)) = 'array' THEN jsonb_extract_path(?, VARIADIC ?) ELSE '[]'::jsonb END), 0)",
          d.content,
          ^segs,
          d.content,
          ^segs
        )
      )

    case op do
      "countEq" -> dynamic([d], ^len == ^n)
      "countNeq" -> dynamic([d], ^len != ^n)
      "countGt" -> dynamic([d], ^len > ^n)
      "countGte" -> dynamic([d], ^len >= ^n)
      "countLt" -> dynamic([d], ^len < ^n)
      "countLte" -> dynamic([d], ^len <= ^n)
    end
  end

  # Parse a range filter value into a number Postgrex encodes as `numeric`, so a
  # numeric `gt`/`lt` compares numerically while `gt('title', 'M')` stays text.
  # Strict: a trailing non-numeric tail (e.g. "5abc") is :error, not a partial 5.
  defp parse_number(v) when is_number(v), do: {:ok, v}

  defp parse_number(v) when is_binary(v) do
    case Decimal.parse(v) do
      {decimal, ""} -> {:ok, decimal}
      _ -> :error
    end
  end

  defp parse_number(_), do: :error

  # `_createdAt` / `_updatedAt` timestamp-column comparison. Parse the ISO8601
  # value, then compare the chosen column with the given op. The column atom
  # (:inserted_at / :updated_at) is bound via `field/2`. An unparseable value
  # returns the query unchanged (no-op) rather than raising.
  defp apply_ts_op(query, col, op, v) do
    case parse_ts(v) do
      {:ok, dt} -> apply_ts_compare(query, col, op, dt)
      :error -> query
    end
  end

  # task-cecd2cb193365b71 — `NOT (col BETWEEN a AND b)`, both bounds
  # inclusive. Either bound failing to parse answers an untouched `query`
  # (the same quiet no-op `apply_ts_op/4` takes above) rather than raising on
  # a malformed date string.
  defp apply_ts_nbetween(query, col, a, b) do
    with {:ok, dt_a} <- parse_ts(a),
         {:ok, dt_b} <- parse_ts(b) do
      where(query, [d], not (field(d, ^col) >= ^dt_a and field(d, ^col) <= ^dt_b))
    else
      :error -> query
    end
  end

  defp apply_ts_compare(query, col, "gt", dt), do: where(query, [d], field(d, ^col) > ^dt)
  defp apply_ts_compare(query, col, "gte", dt), do: where(query, [d], field(d, ^col) >= ^dt)
  defp apply_ts_compare(query, col, "lt", dt), do: where(query, [d], field(d, ^col) < ^dt)
  defp apply_ts_compare(query, col, "lte", dt), do: where(query, [d], field(d, ^col) <= ^dt)
  defp apply_ts_compare(query, col, "eq", dt), do: where(query, [d], field(d, ^col) == ^dt)
  defp apply_ts_compare(query, col, "neq", dt), do: where(query, [d], field(d, ^col) != ^dt)

  # Accept a full ISO8601 datetime, or a bare date (→ midnight UTC) so
  # `_createdAt gte 2026-01-01` works without forcing a time component.
  defp parse_ts(v) when is_binary(v) do
    case DateTime.from_iso8601(v) do
      {:ok, dt, _offset} ->
        {:ok, dt}

      _ ->
        case Date.from_iso8601(v) do
          {:ok, d} -> {:ok, DateTime.new!(d, ~T[00:00:00.000000])}
          _ -> :error
        end
    end
  end

  defp parse_ts(_), do: :error

  # Build a `%substring%` ILIKE pattern with the user value's LIKE wildcards
  # escaped, so `contains`/search treat `%` and `_` as LITERALS (otherwise
  # `contains('title', '50%')` matches any "50…" and `'a_c'` matches "abc").
  # Backslash is escaped first (PostgreSQL's default ESCAPE char); the result
  # rides as a bound param, so the escapes are interpreted by ILIKE, not the shell.
  defp escape_like(v) do
    v
    |> to_string()
    |> String.replace("\\", "\\\\")
    |> String.replace("%", "\\%")
    |> String.replace("_", "\\_")
  end

  defp like_contains(v), do: "%#{escape_like(v)}%"
  defp like_starts_with(v), do: "#{escape_like(v)}%"
  defp like_ends_with(v), do: "%#{escape_like(v)}"

  # ILIKE a content field against a pre-built pattern — contains/startsWith/endsWith
  # share the fragment; only the wildcard anchoring of the pattern differs. Nested-aware.
  defp apply_ilike(query, field, pattern) do
    if nested_path?(field) do
      segs = nested_segments(field)

      where(
        query,
        [d],
        fragment("jsonb_extract_path_text(?, VARIADIC ?) ILIKE ?", d.content, ^segs, ^pattern)
      )
    else
      where(query, [d], fragment("?->>? ILIKE ?", d.content, ^field, ^pattern))
    end
  end

  defp nested_path?(field) when is_binary(field), do: String.contains?(field, ".")
  defp nested_path?(_), do: false

  # Split a dot-delimited content path into segments for
  # `jsonb_extract_path_text(content, VARIADIC …)`. The `content.` prefix
  # is conventional (desk-group filters in schema JSON write e.g.
  # `"content.bp_export_status.state"`) but the JSONB column is already
  # `d.content`, so we strip it before splitting — otherwise we'd
  # descend into `content.content.…`.
  defp nested_segments(field) when is_binary(field) do
    field
    |> String.replace_prefix("content.", "")
    |> String.split(".")
  end

  # Locale-aware text order (task-4973be61eff3bbe5). Without `:collation` the
  # database collation decides `title:asc`; on the Gyldendal instance
  # (gyl.barkpark.cloud) that files Å under A and Ø under O and skips leading
  # punctuation, which is wrong for a Norwegian catalogue, and a client cannot
  # re-sort across server-side pages. A
  # collation is a SQL identifier, never a bound parameter, so the accepted
  # values are this allowlist and each compiles to its own literal fragment in
  # `apply_order/2`. The ICU collations ship with any PostgreSQL built with ICU.
  @order_collations [{"nb", "nb-x-icu"}, {"nn", "nn-x-icu"}]

  @doc "The accepted `:collation` values, as `?collation=` spells them."
  def order_collations, do: Enum.map(@order_collations, &elem(&1, 0))

  # Only content-field terms are text; `_updatedAt`, `_createdAt` and the view
  # counts keep their order whatever the collation.
  defp with_collation(order, nil), do: order

  defp with_collation(specs, collation) when is_list(specs),
    do: Enum.map(specs, &with_collation(&1, collation))

  # An id is an identifier, not language: no collation (task-7432da7989196de0).
  defp with_collation({:field, "_id", _dir} = spec, _collation), do: spec
  defp with_collation({:field, field, dir}, collation), do: {:field, field, dir, collation}
  defp with_collation(other, _collation), do: other

  # Multi-field sort: a list of specs applied in order. Ecto's order_by accumulates
  # across calls, so reducing builds primary, then secondary tiebreak, etc.
  defp apply_order(q, specs) when is_list(specs),
    do: Enum.reduce(specs, q, fn spec, acc -> apply_order(acc, spec) end)

  defp apply_order(q, :updated_at_desc), do: order_by(q, [d], desc: d.updated_at)
  defp apply_order(q, :updated_at_asc), do: order_by(q, [d], asc: d.updated_at)
  defp apply_order(q, :created_at_desc), do: order_by(q, [d], desc: d.inserted_at)
  defp apply_order(q, :created_at_asc), do: order_by(q, [d], asc: d.inserted_at)

  # View counts (task-5feac4e826cff9a5): `_views7d`, `_views30d` and
  # `_popularity` (alias `popularity`) sort by the document's row in
  # `document_popularity`, 0 without one. A draft sorts by its published id.
  defp apply_order(q, {:views, column, dir}) do
    q
    |> Barkpark.Search.Views.join_popularity(false)
    |> order_by(^[{dir, Barkpark.Search.Views.joined_value(column)}])
  end

  # Content-field ordering: `title`/`status` are promoted columns (mirroring the
  # filter ops above); every other field sorts by its JSONB value. `field` rides
  # as a bound parameter in the fragment, so it is injection-safe.
  # `_id` sorts by the `doc_id` column (task-7432da7989196de0): the stable key
  # a caller pages by, as in Sanity's `order(_id asc)`.
  defp apply_order(q, {:field, "_id", dir}), do: order_by(q, [d], [{^dir, d.doc_id}])
  defp apply_order(q, {:field, "title", dir}), do: order_by(q, [d], [{^dir, d.title}])
  defp apply_order(q, {:field, "status", dir}), do: order_by(q, [d], [{^dir, d.status}])

  # Numeric-aware: a JSONB `->>` value is TEXT, so ordering it sorts lexically
  # ("10" before "9"). The primary key casts JSON-number values to numeric (NULL
  # for non-numbers, via the typeof-guarded CASE — no cast errors), so number
  # fields sort numerically; the text secondary orders everything else (a string
  # field's primary key is all-NULL, so it falls through to text — no regression).
  defp apply_order(q, {:field, field, dir}) do
    segs = nested_segments(field)

    order_by(q, [d], [
      {^dir,
       fragment(
         "CASE WHEN jsonb_typeof(jsonb_extract_path(?, VARIADIC ?)) = 'number' THEN (jsonb_extract_path_text(?, VARIADIC ?))::numeric END",
         d.content,
         ^segs,
         d.content,
         ^segs
       )},
      {^dir, fragment("jsonb_extract_path_text(?, VARIADIC ?)", d.content, ^segs)}
    ])
  end

  # The same three shapes under a named collation: the promoted columns and the
  # text key of a content field are collated; the numeric key is not text.
  for {name, collation} <- @order_collations do
    collated = "(?) COLLATE \"#{collation}\""
    collated_path = "(jsonb_extract_path_text(?, VARIADIC ?)) COLLATE \"#{collation}\""

    defp apply_order(q, {:field, "title", dir, unquote(name)}),
      do: order_by(q, [d], [{^dir, fragment(unquote(collated), d.title)}])

    defp apply_order(q, {:field, "status", dir, unquote(name)}),
      do: order_by(q, [d], [{^dir, fragment(unquote(collated), d.status)}])

    defp apply_order(q, {:field, field, dir, unquote(name)}) do
      segs = nested_segments(field)

      order_by(q, [d], [
        {^dir,
         fragment(
           "CASE WHEN jsonb_typeof(jsonb_extract_path(?, VARIADIC ?)) = 'number' THEN (jsonb_extract_path_text(?, VARIADIC ?))::numeric END",
           d.content,
           ^segs,
           d.content,
           ^segs
         )},
        {^dir, fragment(unquote(collated_path), d.content, ^segs)}
      ])
    end
  end

  # Fail LOUD on an unsupported order term, mirroring InvalidFilterError's
  # precedent for an unsupported FILTER (an unsupported SORT is the same
  # defect class) and the identical-shaped fail-loud catch-all already at
  # `Barkpark.Tasks.Queue.apply_order/2`. This catch-all used to silently
  # default to `updated_at desc` for ANY unrecognised term — unreachable from
  # the HTTP door (QueryController normalises `?order=` and 422s a bad spec
  # before the query is ever built), but latent for any other caller that
  # passes a raw `:order` option straight through `list_documents_page/3`.
  defp apply_order(_q, other), do: raise(ArgumentError, "unsupported order: #{inspect(other)}")

  @doc """
  Fetch a single document by `{doc_id, type, dataset}`.

  `opts` may carry tenancy scope:
    - `:workspace_id` — scope the read to a workspace (nil = unscoped /
                        pre-tenancy back-compat; used by internal mutation
                        lookups that resolve the workspace another way).
    - `:project_id`   — further narrow to a project (requires `:workspace_id`).

  The workspace/project filter is applied IN ADDITION TO the dataset-string
  filter via `Barkpark.Content.Scope.scope_to_workspace_or_global/3` — the
  function this actually calls. A real workspace id narrows by equality, and an
  empty scope from an HTTP conn (`:shared_only`, the
  `ScopeHelpers.scope_opts/1` sentinel) narrows to the shared
  `workspace_id IS NULL` layer, because the `_or_global` catch-all delegates to
  `scope_to_workspace/3`, which owns both of those arms.

  The `nil` arm is the one that differs and the reason the name matters: on
  `_or_global` a nil `:workspace_id` is an EXPLICIT global read (every tenant),
  NOT the fail-closed `where: false` of `scope_to_workspace/3` — which is
  exactly the back-compat the `nil = unscoped` note above describes.

  The sentinel covers LESS than its name suggests:
  `BarkparkWeb.ScopeHelpers.scope_opts/1` picks its mode by CARRIER, so a
  `%Plug.Conn{}` gets `:shared_only` but a `%Phoenix.LiveView.Socket{}` /
  `%Phoenix.Socket{}` gets `:legacy`, whose `put_workspace_scope/3` clause
  OMITS the key and lands on the nil arm above. A socket-borne read is
  therefore NOT covered by the sentinel and must be cleared on its own.
  """
  def get_document(doc_id, type, dataset, opts \\ [])

  def get_document(doc_id, type, dataset, _opts)
      when is_nil(doc_id) or is_nil(type) or is_nil(dataset) do
    {:error, :not_found}
  end

  def get_document(doc_id, type, dataset, opts) do
    workspace_id = Keyword.get(opts, :workspace_id)
    project_id = Keyword.get(opts, :project_id)

    Document
    |> where([d], d.doc_id == ^doc_id and d.type == ^type)
    |> scope_to_dataset(dataset, opts)
    |> scope_to_workspace_or_global(workspace_id, project_id)
    |> maybe_scope_to_owner(type, dataset, opts)
    |> maybe_scope_to_grants(opts)
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      doc -> {:ok, doc}
    end
  end

  @doc """
  The type of the document `doc_id` names in `dataset`, under the caller's
  workspace scope, as `{:ok, type}` or `:error`.

  Sanity's mutate API deletes by id alone, and Barkpark's `delete` needs a type
  (task-645fcbef64fac473). This finds it. It reads the exact id first, then the
  draft or published sibling, the same row set `delete_document` removes. The
  owner and grant checks are not applied here: the caller re-reads the row
  through `get_document/4` and the typed delete path, which apply them.
  """
  @spec document_type(String.t(), String.t(), keyword()) :: {:ok, String.t()} | :error
  def document_type(doc_id, dataset, opts) when is_binary(doc_id) and is_binary(dataset) do
    pub_id = DraftId.published_id(doc_id)
    ids = Enum.uniq([doc_id, pub_id, DraftId.draft_id(pub_id)])

    rows =
      Document
      |> where([d], d.doc_id in ^ids)
      |> scope_to_dataset(dataset, opts)
      # global-read: same scope pipeline as get_document/4; the typed delete re-reads through it, owner and grant arms included.
      |> scope_to_workspace_or_global(
        Keyword.get(opts, :workspace_id),
        Keyword.get(opts, :project_id)
      )
      |> select([d], {d.doc_id, d.type})
      |> Repo.all()
      |> Map.new()

    case Enum.find_value(ids, &Map.get(rows, &1)) do
      nil -> :error
      type -> {:ok, type}
    end
  end

  def document_type(_doc_id, _dataset, _opts), do: :error

  @doc """
  BATCHED `get_document/4` EXISTENCE — which of `doc_ids` resolve as `type` in
  `dataset` under this caller's scope, as a `MapSet` of the ids that do.

  ONE query for the whole list, through the SAME scoping pipeline
  `get_document/4` runs (`scope_to_dataset` -> `scope_to_workspace_or_global` ->
  `maybe_scope_to_owner` -> `maybe_scope_to_grants`) with `in` where
  `get_document/4` has `==`. That identity is the point: it exists so a fold
  that would otherwise call `get_document/4` once per candidate can ask the same
  question once for all of them and get the same answers.

  Its caller is `Content.Edges.resolvable_targets/3` (the drafts graph's dangling
  pass). See `Content.Graph.build_drafts_index/1` for why an un-batched version
  of this question made `GET /v1/graph/:id?drafts=true` stop returning on
  guerrilla (task-051a87de9a085e4d).
  """
  @spec resolvable_doc_ids([String.t()], String.t() | nil, String.t() | nil, keyword()) ::
          MapSet.t(String.t())
  def resolvable_doc_ids([], _type, _dataset, _opts), do: MapSet.new()

  def resolvable_doc_ids(_doc_ids, type, dataset, _opts)
      when is_nil(type) or is_nil(dataset),
      do: MapSet.new()

  def resolvable_doc_ids(doc_ids, type, dataset, opts) when is_list(doc_ids) do
    workspace_id = Keyword.get(opts, :workspace_id)
    project_id = Keyword.get(opts, :project_id)

    Document
    |> where([d], d.doc_id in ^doc_ids and d.type == ^type)
    |> scope_to_dataset(dataset, opts)
    # global-read: resolvable_doc_ids/4 is the BATCHED get_document/4 (line ~1512, baselined fail-open) and its whole contract is that the two answer identically — same opts, same scope_to_dataset -> scope_to_workspace_or_global -> maybe_scope_to_owner -> maybe_scope_to_grants pipeline, `in` where the single has `==`. A fail-CLOSED nil arm here would make the batch and the single DISAGREE on exactly the nil-workspace caller, which is the one case the batching was introduced to make cheaper. Tenancy is supplied by the same caller chain as get_document/4: Content.Edges.resolvable_targets/3 <- Content.Graph.build_drafts_index/1 <- ScopeHelpers.scope_opts/1, which over HTTP yields a binary id or :shared_only, never nil; nil is the documented internal / Studio-socket bridge.
    |> scope_to_workspace_or_global(workspace_id, project_id)
    |> maybe_scope_to_owner(type, dataset, opts)
    |> maybe_scope_to_grants(opts)
    |> select([d], d.doc_id)
    |> Repo.all()
    |> MapSet.new()
  end

  @doc """
  Resolve a wikilink `target` (a human title or alias string) to the single
  best-matching document of `type`, scoped to `dataset` + the caller's tenant.

  ONE scoped `Repo.one` (never two round-trips):

    * TITLE match is CASE-INSENSITIVE — `lower(title) = lower(target)`. The
      `title` column is matched directly (a real `Document` column, not under
      `content`).
    * ALIAS match is the scalar-membership JSONB containment
      `content->'aliases' @> to_jsonb(target::text)` — the proven pattern from
      the task-label query (`?->'labels' @> to_jsonb(?::text)`). Alias match is
      EXACT (the `@>` form cannot case-fold).
    * PRECEDENCE — a title match OUTRANKS an alias-only match on collision via a
      `CASE`-ranked `order_by` + `limit(1)`, so the function stays one query.
      Ties break deterministically by `doc_id`.

  Scoping is identical to `get_document/4` (`scope_to_dataset` +
  `scope_to_workspace_or_global` — the P0 leak guard), so a wikilink only
  resolves cross-workspace when the caller deliberately omits `:workspace_id`
  (a global read, as in `get_document/4`).

  Returns the `%Document{}` on a hit, `nil` on no match.
  """
  @spec resolve_doc_by_title_or_alias(String.t(), String.t(), String.t(), keyword()) ::
          Document.t() | nil
  def resolve_doc_by_title_or_alias(target, type, dataset, opts \\ []) when is_binary(target) do
    workspace_id = Keyword.get(opts, :workspace_id)
    project_id = Keyword.get(opts, :project_id)

    Document
    |> where([d], d.type == ^type)
    |> where(
      [d],
      fragment("lower(?) = lower(?)", d.title, ^target) or
        fragment("?->'aliases' @> to_jsonb(?::text)", d.content, ^target)
    )
    |> scope_to_dataset(dataset, opts)
    |> scope_to_workspace_or_global(workspace_id, project_id)
    |> maybe_scope_to_owner(type, dataset, opts)
    |> maybe_scope_to_grants(opts)
    |> order_by(
      [d],
      asc: fragment("CASE WHEN lower(?) = lower(?) THEN 0 ELSE 1 END", d.title, ^target),
      asc: d.doc_id
    )
    |> limit(1)
    |> Repo.one()
  end

  @doc """
  BATCHED sibling of `resolve_doc_by_title_or_alias/4` for the wikilink
  pre-resolve pass (lvw-t7): ONE query per `type` returning EVERY candidate
  `%Document{}` of that type matching ANY of

    * `targets` — case-insensitive TITLE (`lower(title) = ANY(...)`) or EXACT
      alias membership (element-of over `content["aliases"]`, matching the
      single-target `@>` containment semantics), or
    * `doc_ids` — exact `doc_id` membership (the id-pinned picker path; the
      caller passes both the pinned spelling and its `drafts.` twin).

  The per-target pick (title-beats-alias precedence, `doc_id` tie-break) is the
  CALLER's job — this function only fetches the candidate rows, so N wikilink
  targets cost one query instead of N (`Papers.resolve_wikilinks_in_blocks/3`
  feeds the body render palette; N+1 is forbidden on that path).

  Scoping is identical to `resolve_doc_by_title_or_alias/4` (`scope_to_dataset`
  + `scope_to_workspace_or_global` + `maybe_scope_to_owner` — per-type, which
  is why this batches per type rather than across types).

  D5 (task chip): pass `published_only: true` in `opts` to restrict matches to
  PUBLISHED rows — the anonymous/public-surface gate. Any palette that feeds an
  anonymous render MUST set it; a draft-only doc then simply does not resolve
  (the wikilink degrades to its alias/children, leaking neither title nor
  state).
  """
  @spec resolve_docs_by_titles_or_aliases(
          [String.t()],
          [String.t()],
          String.t(),
          String.t(),
          keyword()
        ) :: [Document.t()]
  def resolve_docs_by_titles_or_aliases(targets, doc_ids, type, dataset, opts \\ [])
      when is_list(targets) and is_list(doc_ids) do
    targets = Enum.filter(targets, &(is_binary(&1) and &1 != ""))
    doc_ids = Enum.filter(doc_ids, &(is_binary(&1) and &1 != ""))

    if targets == [] and doc_ids == [] do
      []
    else
      workspace_id = Keyword.get(opts, :workspace_id)
      project_id = Keyword.get(opts, :project_id)
      lowered = Enum.map(targets, &String.downcase/1)

      Document
      |> where([d], d.type == ^type)
      |> where(
        [d],
        fragment("lower(?) = ANY(?::text[])", d.title, ^lowered) or
          fragment(
            "CASE WHEN jsonb_typeof(?->'aliases') = 'array' THEN EXISTS (SELECT 1 FROM jsonb_array_elements_text(?->'aliases') AS a(x) WHERE a.x = ANY(?::text[])) ELSE false END",
            d.content,
            d.content,
            ^targets
          ) or
          d.doc_id in ^doc_ids
      )
      |> scope_to_dataset(dataset, opts)
      |> scope_to_workspace_or_global(workspace_id, project_id)
      |> maybe_scope_to_owner(type, dataset, opts)
      |> maybe_scope_to_grants(opts)
      |> maybe_published_only(opts)
      |> order_by([d], asc: d.doc_id)
      |> Repo.all()
    end
  end

  @doc """
  BATCHED, TYPELESS candidate fetch for the valueref pre-resolve pass (lvw-t1,
  wire §5): ONE query returning every `%Document{}` — any type — whose `doc_id`
  matches any of `doc_ids`. The caller passes each target slug in both the
  published and `drafts.` spelling and picks per target with the published-row
  preference (D3), mirroring `Graph.resolve_doc/3` (the canonical slug-resolve)
  at batch cost: N valueref targets cost one query, never N
  (`Papers.resolve_values_in_blocks/3` feeds the body render palette; N+1 is
  forbidden on that path).

  Scoping fails CLOSED for a typeless read: `scope_to_dataset` +
  `scope_to_workspace_or_global` as everywhere, PLUS `scope_to_owner/2` applied
  UNCONDITIONALLY with the caller's `:caller_context` (nil ⇒ unowned rows only
  — the graph-hydration precedent for typeless reads, `Graph.docs_by_id/2`),
  and the D5 `published_only: true` gate for anonymous/public palettes.
  """
  @spec resolve_docs_by_ids([String.t()], String.t(), keyword()) :: [Document.t()]
  def resolve_docs_by_ids(doc_ids, dataset, opts \\ []) when is_list(doc_ids) do
    doc_ids = Enum.filter(doc_ids, &(is_binary(&1) and &1 != ""))

    if doc_ids == [] do
      []
    else
      Document
      |> where([d], d.doc_id in ^doc_ids)
      |> scope_to_dataset(dataset, opts)
      |> scope_to_workspace_or_global(
        Keyword.get(opts, :workspace_id),
        Keyword.get(opts, :project_id)
      )
      |> scope_to_owner(Keyword.get(opts, :caller_context))
      |> maybe_scope_to_grants(opts)
      |> maybe_published_only(opts)
      |> order_by([d], asc: d.doc_id, asc: d.inserted_at, asc: d.id)
      |> Repo.all()
    end
  end

  # D5 published-perspective gate for the wikilink batch resolver: with
  # `published_only: true` only published rows match (a `drafts.`-only doc is
  # invisible — the anonymous chip/link degrades instead of leaking draft
  # title/state). Absent/false ⇒ query untouched (the authorized Studio path).
  defp maybe_published_only(query, opts) do
    if Keyword.get(opts, :published_only, false) do
      # Prefix conjunct mirrors apply_perspective(:published): a `drafts.`-prefixed
      # row is never published, even if its status column reads "published" (an
      # incoherent state the write chokepoint now coerces away, belt-and-braces).
      prefix = DraftId.drafts_prefix() <> "%"
      where(query, [d], d.status == "published" and not like(d.doc_id, ^prefix))
    else
      query
    end
  end

  # The strongest weighted entry for ONE tag name on a row's `tags_meta`
  # GENERATED column (ae-w10 tag-detail read). ORDER BY … DESC LIMIT 1 IS the
  # MAX guarded-cast strength — expressed as a row (not a scalar MAX) so the
  # matched entry's `rationale` rides along in the same lateral. Shape guards
  # copied from `Search.DocumentsRetriever.tag_boost_key/1`
  # (`jsonb_typeof(e) = 'object'` + the strength digits regex — a non-integer
  # strength fails the guard instead of blowing up the `::int` cast) and the
  # name match is `lower() = lower()` like `Content.Related`'s tag leg. A
  # legacy flat-string element is `jsonb_typeof` "string" → no row → NULL
  # strength, which the caller's `desc_nulls_last` ranks LAST (Postgres DESC
  # defaults NULLS FIRST — legacy docs would otherwise rank on top).
  @strength_match_sql """
  (SELECT (e->>'strength')::int AS strength, e->>'rationale' AS rationale
     FROM jsonb_array_elements(?.tags_meta) AS e
    WHERE jsonb_typeof(e) = 'object'
      AND e->>'strength' ~ '^[0-9]+$'
      AND lower(e->>'tag') = lower(?)
    ORDER BY (e->>'strength')::int DESC
    LIMIT 1)
  """

  @doc """
  Every document of `type_or_types` carrying `tag` in its tags array, scoped
  to `dataset` + the caller's tenant — the tag-index read.

  DUAL-SHAPE (authoring-excellence D10/D19): `tags` elements are weighted
  objects `{tag, strength, rationale}` post-wall AND legacy flat strings under
  the exemption ratchet, so membership is an EXISTS over
  `jsonb_array_elements` matching `e->>'tag'` (weighted; NULL on a scalar
  element) OR `e #>> '{}'` (the flat element's own text — never matches a
  weighted object, whose `#>> '{}'` is its full JSON text). Exact match either
  way (Obsidian-parity). The unnest source is the `tags_meta` GENERATED
  column — byte-identical to the old inline `CASE WHEN jsonb_typeof(…)` guard
  (the generation expression materializes exactly that CASE, see
  `documents_retriever.ex` #4178) — so membership never DETOASTs `content`.
  Scoping is identical to `get_document/4` (the P0 leak guard); a LIST of
  types applies owner-scoping to the WHOLE query when ANY member type is
  owner-scoped (conservative fail-closed — never a leak, at worst a narrower
  mixed-type read). `published_only: true` narrows to the published
  perspective (the `maybe_published_only` gate; default off, so existing
  callers are untouched).

  Ordering (ae-w10 tag-browse reads):

    * default — title asc, `doc_id` asc (the historical tag-index order);
      returns `[Document.t()]`.
    * `order: :strength` — the tag-detail ranking: strongest carriers of
      `tag` first via a `desc_nulls_last` LEFT LATERAL over `tags_meta`
      (NULLS LAST is MANDATORY — see `@strength_match_sql`), tie-broken
      title asc then `doc_id` asc. Returns projection maps
      `%{doc_id, type, title, strength, rationale, main_tag_match}` — the
      title COLUMN, never `content->>'title'` (empty for 2117/2132 weighted
      docs, the D69 proven trap); `strength`/`rationale` are the matched
      (strongest) entry's, NULL for a legacy flat carrier; `main_tag_match`
      compares `content->>'main_tag'` case-insensitively (the one accepted
      `content` read, mirroring `Content.Related`'s main_tag bonus). The
      generic `order=` grammar structurally cannot express this
      parameterized per-tag order; `limit:`/`offset:` page it (`TagDocsPage`).
  """
  @spec docs_with_tag(String.t(), String.t() | [String.t()], String.t(), keyword()) ::
          [Document.t()] | [map()]
  def docs_with_tag(tag, type_or_types, dataset, opts \\ []) when is_binary(tag) do
    workspace_id = Keyword.get(opts, :workspace_id)
    project_id = Keyword.get(opts, :project_id)
    types = List.wrap(type_or_types)

    base =
      Document
      |> where([d], d.type in ^types)
      |> where(
        [d],
        fragment(
          "EXISTS (SELECT 1 FROM jsonb_array_elements(?.tags_meta) AS e WHERE e->>'tag' = ? OR e #>> '{}' = ?)",
          d,
          ^tag,
          ^tag
        )
      )
      |> scope_to_dataset(dataset, opts)
      |> scope_to_workspace_or_global(workspace_id, project_id)
      |> maybe_scope_to_owner_any(types, dataset, opts)
      |> maybe_scope_to_grants(opts)
      |> maybe_published_only(opts)

    case Keyword.get(opts, :order) do
      :strength ->
        base
        |> join(:left_lateral, [d], m in fragment(@strength_match_sql, d, ^tag),
          on: true,
          as: :tag_match
        )
        |> order_by([d, tag_match: m],
          desc_nulls_last: m.strength,
          asc: d.title,
          asc: d.doc_id
        )
        |> select([d, tag_match: m], %{
          doc_id: d.doc_id,
          type: d.type,
          title: d.title,
          strength: m.strength,
          rationale: m.rationale,
          main_tag_match:
            fragment("lower(COALESCE(?->>'main_tag', '')) = lower(?)", d.content, ^tag)
        })
        |> TagDocsPage.all(opts)

      _ ->
        base
        |> order_by([d], asc: d.title, asc: d.doc_id)
        |> Repo.all()
    end
  end

  # `maybe_scope_to_owner/4` for a type LIST: owner-scope the whole query when
  # ANY member type is owner-scoped. For a single type this is byte-identical
  # to the singular helper; for a mixed ask it is deliberately conservative
  # (fail-closed — an owner-scoped member narrows everything, never leaks).
  defp maybe_scope_to_owner_any(query, types, dataset, opts) do
    if Enum.any?(types, &Barkpark.Content.owner_scoped?(&1, dataset, opts)) do
      scope_to_owner(query, Keyword.get(opts, :caller_context))
    else
      query
    end
  end

  @doc """
  Documents of `type` whose TITLE matches `query` (case-insensitive substring) —
  the candidate read behind the `[[` autocomplete and the quick-switcher. Scoped
  + title-ordered, capped at `limit_n` (default 20) so an unbounded corpus can
  never flood a typeahead. A blank `query` yields `[]`.

  Title substring uses the established `ilike(title, "%v%")` filter pattern (the
  value is a bound parameter, not raw SQL). Scoping is the `get_document/4` P0
  leak guard.
  """
  @spec search_documents_by_title(String.t(), String.t(), String.t(), keyword(), pos_integer()) ::
          [Document.t()]
  def search_documents_by_title(query, type, dataset, opts \\ [], limit_n \\ 20)
      when is_binary(query) do
    case String.trim(query) do
      "" ->
        []

      q ->
        workspace_id = Keyword.get(opts, :workspace_id)
        project_id = Keyword.get(opts, :project_id)

        Document
        |> where([d], d.type == ^type)
        |> where([d], ilike(d.title, ^like_contains(q)))
        |> scope_to_dataset(dataset, opts)
        |> scope_to_workspace_or_global(workspace_id, project_id)
        |> maybe_scope_to_owner(type, dataset, opts)
        |> maybe_scope_to_grants(opts)
        |> order_by([d], asc: d.title, asc: d.doc_id)
        |> limit(^limit_n)
        |> Repo.all()
    end
  end

  @doc """
  TYPELESS title search across every type the caller may see — the desk's own
  search box (Gyldendal parity E8). `search_documents_by_title/5` answers for
  ONE type, which the reference picker knows in advance; the desk does not.

  Guard stack is `get_documents_by_ids/3`'s, the codebase's other TYPELESS
  read, clause for clause: dataset + tenant (`scope_to_dataset`,
  `scope_to_workspace_or_global`), the row/ownership ACL applied
  UNCONDITIONALLY (a non-owner_scoped row carries a NULL `owner_id` and always
  satisfies it, so this is byte-identical for those types and closes the leak
  for owner_scoped ones), grants, and the schema-visibility clamp
  (`restrict_to_visible_types/3` — allowlist, fails CLOSED to nothing).

  `maybe_scope_to_owner/4` is deliberately NOT used: it keys on a single type.

  ONE HIT PER DOCUMENT, drafts included. The desk lists a never-published
  document as a draft row, so a search over published rows alone could not find
  any new document until its first publish, nor a word that exists only in the
  title being edited (stranger walk, 2026-09-30). Both rows are searched; a
  document whose draft and published rows both match collapses to ONE hit, the
  draft row (the title the editor opens). Callers link a hit by
  `published_id(doc_id)`.
  """
  @spec search_documents_across_types(String.t(), String.t(), keyword(), pos_integer()) ::
          [Document.t()]
  def search_documents_across_types(query, dataset, opts \\ [], limit_n \\ 20)
      when is_binary(query) do
    case String.trim(query) do
      "" ->
        []

      q ->
        workspace_id = Keyword.get(opts, :workspace_id)
        project_id = Keyword.get(opts, :project_id)
        search_scoped(q, dataset, workspace_id, project_id, opts, limit_n)
    end
  end

  # NIL WORKSPACE IS A REFUSAL, decided HERE and not in the scope helper. The
  # desk's own listing reads through the fail-OPEN `scope_to_workspace_or_global/3`
  # — a nil workspace leaves the query untouched, i.e. every tenant — and this
  # search MUST answer with exactly what the desk above it can list, so it uses
  # the same helper rather than a narrower one. What it must not inherit is that
  # helper's nil arm, so the nil case never reaches it.
  defp search_scoped(_q, _dataset, nil, _project_id, _opts, _limit_n), do: []

  defp search_scoped(q, dataset, workspace_id, project_id, opts, limit_n) do
    Document
    |> where([d], ilike(d.title, ^like_contains(q)))
    |> scope_to_dataset(dataset, opts)
    # The desk's own list read (PaneBuilder -> list_documents -> base_query)
    # uses this same helper, and a search narrower than the list it sits above
    # would hide rows the editor can see one click away. The fail-OPEN nil arm
    # is unreachable from here: `search_scoped/6`'s first clause refuses it, so
    # this call is only ever made with a real workspace_id or the `:shared_only`
    # sentinel, which NARROWS to workspace_id IS NULL.
    # global-read: mirrors the desk list's own scope; nil is refused above.
    |> scope_to_workspace_or_global(workspace_id, project_id)
    |> scope_to_owner(Keyword.get(opts, :caller_context))
    |> maybe_scope_to_grants(opts)
    |> restrict_to_visible_types(dataset, opts)
    |> order_by([d], asc: d.title, asc: d.type, asc: d.doc_id)
    # A document can match twice (draft + published), so read twice the page
    # and collapse before cutting it to the limit.
    |> limit(^(limit_n * 2))
    |> Repo.all()
    |> one_hit_per_document()
    |> Enum.take(limit_n)
  end

  # Collapse a draft/published pair to one row, keeping the draft (the version
  # the editor opens) and the order of the row that came first.
  defp one_hit_per_document(rows) do
    drafts =
      for %Document{doc_id: "drafts." <> pub} = d <- rows, into: %{}, do: {{d.type, pub}, d}

    {kept, _seen} =
      Enum.reduce(rows, {[], MapSet.new()}, fn d, {acc, seen} ->
        key = {d.type, String.replace_prefix(d.doc_id, "drafts.", "")}

        if MapSet.member?(seen, key),
          do: {acc, seen},
          else: {[Map.get(drafts, key, d) | acc], MapSet.put(seen, key)}
      end)

    Enum.reverse(kept)
  end

  @doc """
  DISTINCT tag VALUES of `type` whose name matches `query` (case-insensitive
  substring) — the inverse of `docs_with_tag/4`. Where `docs_with_tag` fans a
  tag OUT to the papers carrying it, this gathers the tag NAMES themselves
  across the corpus, for the `#tag` autocomplete popup.

  DUAL-SHAPE (authoring-excellence D10/D19): each row's `content["tags"]` is
  unnested through a LATERAL `jsonb_array_elements` selecting
  `COALESCE(e->>'tag', e #>> '{}')` — the weighted object's tag NAME when
  present (so strength/rationale text can neither surface as a "tag" nor
  ILIKE-false-positive the typeahead), else the legacy flat element's own
  text. The ILIKE filter + `DISTINCT` run in the OUTER query against the
  materialised name (a tag present in both shapes dedups to ONE row) —
  name-ordered, capped at `limit_n` (default 20) so an unbounded tag
  vocabulary can never flood a typeahead. The CASE guards a non-array/absent
  `tags` into zero rows. Scoping is the same `get_document/4` P0 leak guard
  (dataset + tenant). A blank `query` yields the top distinct tags (no `ilike`
  filter); a no-match yields `[]`.
  """
  @spec search_tags_for_type(String.t(), String.t(), String.t(), keyword(), pos_integer()) ::
          [String.t()]
  def search_tags_for_type(query, type, dataset, opts \\ [], limit_n \\ 20)
      when is_binary(query) do
    workspace_id = Keyword.get(opts, :workspace_id)
    project_id = Keyword.get(opts, :project_id)
    trimmed = String.trim(query)

    # A set-returning function is illegal in WHERE, so the unnest is a LATERAL
    # join in an inner subquery (scoped) and the ILIKE filter is applied in the
    # OUTER query against the materialised `tag` column. Named binding: the
    # scope helpers may grow joins of their own, so the element source is
    # addressed as `:tag_elem`, never positionally.
    unnested =
      Document
      |> where([d], d.type == ^type)
      |> scope_to_dataset(dataset, opts)
      |> scope_to_workspace_or_global(workspace_id, project_id)
      |> maybe_scope_to_owner(type, dataset, opts)
      |> maybe_scope_to_grants(opts)
      |> join(
        :inner_lateral,
        [d],
        e in fragment(
          "(SELECT COALESCE(e->>'tag', e #>> '{}') AS tag FROM jsonb_array_elements(CASE WHEN jsonb_typeof(?->'tags') = 'array' THEN ?->'tags' ELSE '[]'::jsonb END) AS e)",
          d.content,
          d.content
        ),
        on: true,
        as: :tag_elem
      )
      |> select([tag_elem: e], %{tag: e.tag})

    outer =
      from(t in subquery(unnested),
        distinct: true,
        order_by: [asc: t.tag],
        limit: ^limit_n,
        select: t.tag
      )

    outer =
      case trimmed do
        "" -> outer
        q -> where(outer, [t], ilike(t.tag, ^like_contains(q)))
      end

    Repo.all(outer)
  end

  @doc """
  Batch sibling of `get_document/4`: load many documents by `doc_id` in ONE
  scoped query, returned as a `%{doc_id => %Document{}}` map.

  Applies the EXACT SAME tenant scoping as `get_document/4`
  (`scope_to_dataset` + `scope_to_workspace_or_global` — the P0 leak guard), so
  it can never surface another workspace's row even when two workspaces share a
  dataset string. Used by the search retrievers to hydrate a page of hits with a
  single round-trip instead of N per-hit reads. `doc_id` is the unique key; the
  caller re-associates `type` and preserves its own ordering.
  """
  @spec get_documents_by_ids([String.t()], String.t(), keyword()) ::
          %{optional(String.t()) => Document.t()}
  def get_documents_by_ids([], _dataset, _opts), do: %{}

  def get_documents_by_ids(doc_ids, dataset, opts) when is_list(doc_ids) do
    Document
    |> where([d], d.doc_id in ^doc_ids)
    |> scope_as_id_read(dataset, opts)
    |> Repo.all()
    |> Map.new(fn d -> {d.doc_id, d} end)
  end

  @doc """
  Grant-narrowed COUNT companion to `get_documents_by_ids/3`: how many of the
  given `doc_ids` are visible to this caller under the EXACT SAME scoping stack
  (`scope_to_dataset` + `scope_to_workspace_or_global` + `scope_to_owner` +
  `maybe_scope_to_grants` — the same P0 leak + owner + grant guards). Fail-closed
  identically: a grant-derived caller (`opts[:grant_scoped]`) with no covering
  grant counts ZERO, never the whole candidate set.

  Used by the Indx retriever to report a `total` that never exceeds the
  grant-visible matches — the raw candidate-pool length would over-count
  out-of-grant hits the hydration read already drops.
  """
  @spec count_documents_by_ids([String.t()], String.t(), keyword()) :: non_neg_integer()
  def count_documents_by_ids([], _dataset, _opts), do: 0

  def count_documents_by_ids(doc_ids, dataset, opts) when is_list(doc_ids) do
    Document
    |> where([d], d.doc_id in ^doc_ids)
    |> scope_as_id_read(dataset, opts)
    |> exclude(:order_by)
    |> Repo.aggregate(:count)
  end

  @doc """
  The read scope of `get_documents_by_ids/3` on any `Document` query: dataset,
  workspace and project, owner-scoped rows, grants, private schemas. A caller
  that must cap a candidate set applies it BEFORE the limit, so rows the caller
  cannot read never take a slot (`Media.WhereUsed.textual_rows/4`).
  """
  def scope_as_id_read(query, dataset, opts) do
    {workspace_id, project_id} = {opts[:workspace_id], opts[:project_id]}

    query
    |> scope_to_dataset(dataset, opts)
    |> scope_to_workspace_or_global(workspace_id, project_id)
    # Row/ownership ACL (Phase 4). This read is TYPELESS, so `scope_to_owner/2`
    # applies UNCONDITIONALLY: rows of non-owner_scoped types carry a NULL
    # `owner_id`, which always passes, so only another user's owner_scoped row drops.
    |> scope_to_owner(Keyword.get(opts, :caller_context))
    |> maybe_scope_to_grants(opts)
    |> restrict_to_visible_types(dataset, opts)
  end

  # SCHEMA-VISIBILITY CLAMP — the second half of the tenancy stack above, and
  # the seat every reference/id hydration in this codebase already passes
  # through.
  #
  # NAMED FAILURE MODE it closes (task-38786b2edab15955): the query route gates
  # on the REQUESTED type only (`query_controller.ex:23-24` / `:407-408` —
  # `preview? or authed? or schema_public?`). `?expand=` then walks a reference
  # into a DIFFERENT type and hydrates it here, and `Envelope.render/3` redacts
  # on PER-FIELD attributes (`envelope.ex:325-334`) — it never reads the
  # schema's TOP-LEVEL visibility. So `GET /v1/data/query/production/post?expand=featuredAsset`
  # returned a full `mediaAsset` body to a caller whose DIRECT read of
  # `/v1/data/query/production/mediaAsset` 404s on the same gate. The pairing
  # ships in the seed data (`seeds/demo.ex:53-56`, `:110-113`). Same capability,
  # two doors, one clamped.
  #
  # WHY HERE AND NOT IN `Expand`. Three callers reach this function, and expand
  # is only one of them: the Indx retriever's hydration AND its reported total
  # (task-2b6aa2ae3fc3962f — the indx index is filtered at WRITE time only, with
  # no read-time backstop and no rebuild trigger on a public->private schema
  # flip) and the task-expectation reverse view. Clamping inside `Expand` would
  # fix one door and leave the shared function unclamped for the others.
  #
  # COUNT TOO, not just bodies: a total that includes private rows leaks their
  # EXISTENCE even when the bodies are withheld — the shape a sibling lane
  # proved live in search, where documents were withheld while the type facet
  # still named the private type. Bodies and counts clamp in the SAME seat.
  #
  # ONE PREDICATE, not a third copy: the tier test is
  # `Schema.bypasses_visibility_gate?/1` and the allowlist is
  # `Schema.public_type_names/2` — the same two the anonymous search allowlist
  # (`DocumentsRetriever.restrict_anonymous_to_public_types/3`) and the corpus
  # graph clamp (`Schema.visible_schemas/2`) read. ALLOWLIST, not denylist: a
  # type with no schema row is absent by construction (matching the query
  # route's live 404 for a schemaless type), `visibility: nil` / any future
  # value is NOT public, and an empty allowlist yields `d.type in []` ⇒ WHERE
  # false ⇒ nothing (fail closed, never everything).
  #
  # INERT for the callers that were already correct: the Postgres search
  # retriever clamps its own `base` upstream, so this clause is idempotent
  # there; an authenticated non-public-read principal skips it entirely and
  # pays no schema read at all.
  #
  # TOTAL over its inputs: `public_type_names/2` is guarded `when is_binary(dataset)`,
  # so a nil/malformed dataset would raise a FunctionClauseError — a 500 that
  # fires only for some inputs is itself a probe. A non-binary dataset is a
  # DENIAL (the empty allowlist) instead, never a crash oracle.
  defp restrict_to_visible_types(query, dataset, opts) do
    cond do
      Schema.bypasses_visibility_gate?(Keyword.get(opts, :caller_context)) ->
        query

      is_binary(dataset) ->
        where(query, [d], d.type in ^Schema.public_type_names(dataset, tenancy_opts(opts)))

      true ->
        where(query, [d], d.type in ^[])
    end
  end

  # `:memoize` rides along so an HTTP request's catalog read is shared by every
  # reference-count op it resolves; `request_memo/4` keys on scope, not on it.
  defp tenancy_opts(opts), do: Keyword.take(opts, [:workspace_id, :project_id, :memoize])

  defp maybe_require_published(query, opts) do
    if Keyword.get(opts, :require_published, false) do
      where(query, [d], d.status == "published")
    else
      query
    end
  end

  @doc """
  Fetch a document with draft-first preference. Returns the draft if it
  exists, otherwise falls back to the published row, plus flags for
  whether the returned doc is the draft and whether a published version
  exists. Used by StudioLive's native editor pane — consolidated in
  Task #11 WI3 from prior duplicates (the plugin LVs that originally
  shared this helper were removed in Goal `barkpark-zdy`).

      {doc | nil, is_draft :: boolean, has_published :: boolean}
  """
  @spec fetch_doc_with_draft(String.t(), String.t(), String.t(), keyword()) ::
          {Document.t() | nil, boolean(), boolean()}
  def fetch_doc_with_draft(type, doc_id, dataset, opts \\ []) do
    pub_id = DraftId.published_id(doc_id)
    draft_r = get_document(DraftId.draft_id(pub_id), type, dataset, opts)
    pub_r = get_document(pub_id, type, dataset, opts)

    {doc, is_draft} =
      case draft_r do
        {:ok, d} ->
          {d, true}

        _ ->
          case pub_r do
            {:ok, d} -> {d, false}
            _ -> {nil, false}
          end
      end

    {doc, is_draft, match?({:ok, _}, pub_r)}
  end

  # Byte-identical to `Barkpark.Content`'s private `scope_to_dataset/3` (concern
  # K, not yet extracted). Borrows the public `resolve_read_dataset_id/2`
  # through the facade so behaviour stays unchanged until K moves out.
  defp scope_to_dataset(query, dataset, opts) do
    case Barkpark.Content.resolve_read_dataset_id(dataset, opts) do
      id when is_binary(id) ->
        where(query, [x], x.dataset_id == ^id or (is_nil(x.dataset_id) and x.dataset == ^dataset))

      _ ->
        where(query, [x], x.dataset == ^dataset)
    end
  end

  defp json_scalar_text(v) when is_boolean(v), do: to_string(v)
  defp json_scalar_text(v) when is_integer(v), do: Integer.to_string(v)
  defp json_scalar_text(v) when is_float(v), do: Jason.encode!(v)
end
