defmodule Barkpark.Plugins.Bulldocs.Masters do
  @moduledoc """
  Paper MASTERS — the save/library half of the composition doctrine's general
  Template capability (task `cd-5b-template-generalization`; design record
  `docs/decisions/0010-paper-masters.md`).

  An author saves one composed node of a paper — any block the doctrine
  classifies as `:element`, `:widget` or `:section`
  (`Barkpark.PortableDoc.Tiers`) — as a master, and later inserts it into a
  paper as a DETACHED copy.

    * **Storage.** A master is its own document, type `"paper_master"`
      (schema `priv/plugins/bulldocs/schemas/paper_master.json`, private), one
      document per master. `content["node"]` holds the node payload verbatim
      (its authored ids included); `tier`, `block_type`, `source_paper` and
      `source_block_id` describe it. The document's own `rev` column is the
      master revision a copy records.
    * **Tenancy.** A master is born in the saving paper's workspace, project
      and dataset. Insertion resolves the master INSIDE the target paper's
      scope, so a master from another tenant is `{:error, :master_not_found}`
      (the same answer as a missing one: no existence oracle).
    * **Detached insertion.** `insert_detached/7` builds ONE `insert-after`
      (or `append-block`) op carrying a copy of the master's PUBLISHED node
      (never its draft, 0010 §5b) and applies it through
      `Barkpark.Content.apply_paper_block_ops_once/6` — the existing
      request-identified op path, so every Patch constraint, ratchet,
      normalization, encryption and projection chokepoint runs, and a retried
      request replays its receipt. The copy gets FRESH ids for every map in the
      node that carries one, derived deterministically from the request id (a
      retry builds a byte-identical op, which is what lets the idempotency
      fingerprint match), and its root carries provenance:
      `"master" => %{"id", "rev", "mode" => "detached"}`. Nothing links the
      copy back: later master edits never reach it.
      References inside the node that name one of its own ids (a blockref or
      TOC `anchor`, an in-page `href: "#<id>"`) are rewritten to the fresh
      ids, so they point at the copy.

  LINKED (live-updating) instances (task-59f078a2fd248698) are a `master-ref`
  block resolved at read time — the read side lives in
  `Barkpark.Plugins.Bulldocs.Masters.Linked`; the op builders
  (`linked_insert_op/4`, `detach_op/3`, `pin_op/3`) live here, beside the
  detached copy Detach reuses.
  """

  import Ecto.Query, only: [from: 2]

  alias Barkpark.Content
  alias Barkpark.Content.{Document, DraftId}
  alias Barkpark.Plugins.Bulldocs.Masters.Linked
  alias Barkpark.PortableDoc.{BodyWalk, MasterRef, Tiers}
  alias Barkpark.Repo

  @type_name "paper_master"
  @default_dataset "production"
  @tiers [:element, :widget, :section]
  # The paper template's own slot roles (`Papers.Template.paper_declarations/0`).
  # A copy of one would break the paper's cardinality declarations wherever it
  # lands, so a node carrying one is not masterable.
  @template_roles ~w(title featured ingress)

  @doc "The document type masters are stored as."
  def type_name, do: @type_name

  @doc """
  Save the node `block_id` of paper `slug` as a master.

  `opts`: `:workspace_id` / `:project_id` scope the paper lookup exactly like
  the block-op path; `:title` names the master (defaults to the node's own
  `title`, else its type); `:doc_id` fixes the new master's id (minted when
  absent; an id already taken in any scope is `{:error, :doc_id_taken}`: the
  save creates, it never overwrites); `:authorize`, a `fun(type, doc_id) ->
  boolean`, is asked about the NEW master document before anything is written
  (a grant-derived caller's grant must admit it, not only the paper), and a
  `false` is `{:error, :outside_grant}`. Absent, no grant question is asked:
  every door that can carry a grant-derived caller (Studio, HTTP) passes one.
  The master is PUBLISHED by the save (0010 §5a), so a linked instance on a
  published paper renders it for the public reader.
  Returns `{:ok, %Document{}}` (the published row) or `{:error, reason}` —
  `:paper_not_found`, `:block_not_found`, `:not_masterable` (unclassified
  type), `:locked_block` (a template-locked or slot-role node) or
  `:bound_field` (a node carrying a `fieldName` binding: a copy would bind a
  second block to the same schema field).
  """
  def save_master(slug, block_id, dataset \\ @default_dataset, opts \\ [])
      when is_binary(slug) and is_binary(block_id) and is_binary(dataset) do
    with %Document{} = paper <- resolve_paper(slug, dataset, opts),
         {:ok, node} <- find_node(paper, block_id),
         {:ok, tier} <- masterable(node),
         doc_id = opts[:doc_id] || Content.Writer.generate_id(@type_name),
         :ok <- fresh_doc_id(doc_id),
         :ok <- authorize_new(opts[:authorize], doc_id) do
      attrs = %{
        "doc_id" => doc_id,
        "title" => opts[:title] || default_title(node),
        "content" => %{
          "tier" => Atom.to_string(tier),
          "block_type" => node["type"],
          "source_paper" => slug,
          "source_block_id" => block_id,
          "node" => node
        }
      }

      # The caller's context rides along (task-a6307f0d04cf513d): the save
      # PUBLISHES, so a draft-only (`contributor`) seat is refused here as on
      # every other publish door, and asked BEFORE the create so a refusal
      # leaves no draft master behind.
      scope =
        [workspace_id: paper.workspace_id, project_id: paper.project_id] ++
          Keyword.take(opts, [:caller_context])

      # PUBLISHED ON SAVE (task-59be65118320fa0e, 0010 §5a). `create_document`
      # births every document as a draft, and the public reader resolves
      # published master rows only, so a draft-born master read "Master
      # unavailable" on every published paper. Saving a block as a master IS
      # the author's choice to make it a reusable component, so the save
      # publishes it. Later edits land as drafts again (`upsert_document`) and
      # stay off the public reader until published.
      with :ok <- Barkpark.Content.LiveWriteGate.check_seat(scope),
           {:ok, draft} <- Content.create_document(@type_name, attrs, dataset, scope) do
        Content.publish_document(draft.doc_id, @type_name, dataset, scope)
      end
    else
      nil -> {:error, :paper_not_found}
      {:error, _} = err -> err
    end
  end

  @doc """
  The PUBLISHED masters visible in a scope, newest first. `opts`:
  `:workspace_id`, `:project_id` (both matched exactly, `nil` included).

  Draft rows are never listed: the list feeds the insert picker of anyone who
  may write a paper, and an unpublished master (its title and rev included) is
  not theirs to see, nor something a detached insert would accept.
  """
  def list_masters(dataset \\ @default_dataset, opts \\ []) do
    ws = Keyword.get(opts, :workspace_id)
    project = Keyword.get(opts, :project_id)
    drafts = DraftId.draft_id("") <> "%"

    from(d in Document,
      where: d.type == @type_name and d.dataset == ^dataset and not like(d.doc_id, ^drafts),
      order_by: [desc: d.inserted_at]
    )
    |> scope_eq(:workspace_id, ws)
    |> scope_eq(:project_id, project)
    |> Repo.all()
  end

  @doc """
  The stable id a copy records for a master: its published id (the row may be
  a `drafts.` row).
  """
  def master_id(%Document{doc_id: doc_id}), do: DraftId.published_id(doc_id)

  @doc """
  Pure: the op that inserts a detached copy of `master` after block `after_id`
  (or appends at the top level when `after_id` is nil). `seed` drives the
  fresh ids — the same seed builds the same op.
  """
  def detached_insert_op(%Document{} = master, after_id, seed) when is_binary(seed) do
    block = detached_copy(master, seed)

    case after_id do
      nil -> %{"op" => "append-block", "block" => block}
      id when is_binary(id) -> %{"op" => "insert-after", "afterId" => id, "block" => block}
    end
  end

  @doc """
  Pure: a detached copy of `master`'s node — fresh ids everywhere, provenance
  on the root.
  """
  def detached_copy(%Document{} = master, seed) when is_binary(seed) do
    node = get_in(master.content || %{}, ["node"])

    ids = id_map(node, seed)

    node
    |> fresh_ids(ids)
    |> Map.put("master", %{
      "id" => master_id(master),
      "rev" => master.rev,
      "mode" => "detached"
    })
  end

  @doc """
  Insert a detached copy of master `master_id` into paper `slug` through the
  request-identified op path (`Content.apply_paper_block_ops_once/6`).

  `opts` pass straight through (`:workspace_id`, `:project_id`, `:if_rev`, …);
  the master is resolved inside the TARGET paper's scope. Returns what the op
  path returns — `{:ok, receipt, :applied | :replayed}` — or
  `{:error, :paper_not_found | :master_not_found | reason}`.
  """
  def insert_detached(slug, master_id, after_id, dataset, request_id, principal_key, opts \\ [])
      when is_binary(slug) and is_binary(master_id) and is_binary(dataset) do
    with %Document{} = paper <- resolve_paper(slug, dataset, opts),
         {:ok, op} <- insert_op(paper, master_id, after_id, request_id) do
      Content.apply_paper_block_ops_once(slug, [op], dataset, request_id, principal_key, opts)
    else
      nil -> {:error, :paper_not_found}
      {:error, reason} = err when reason in [:master_not_found, :master_unpublished] -> err
    end
  end

  @doc """
  The detached-insert op for master `master_id` into the already-resolved
  `paper`. The master is looked up INSIDE the paper's workspace, project and
  dataset (the same rule as `insert_detached/7`); the ids are seeded off the
  canonical `request_id`, so a retried request builds the byte-identical op.
  This is the seam a caller that owns its own guard ladder and op path (the
  Studio paper socket) uses instead of `insert_detached/7`.

  The copy is made from the master's PUBLISHED row, never its draft (0010 §5b):
  the insert needs write access to the PAPER only and the copy is published
  with the paper, so copying a draft would let a paper editor publish a master
  draft they could not publish. A master that exists in scope only as a draft
  is `{:error, :master_unpublished}`; a missing or foreign one is
  `{:error, :master_not_found}`.
  """
  def insert_op(%Document{} = paper, master_id, after_id, request_id)
      when is_binary(master_id) do
    with {:ok, master} <- published_master_in_scope(master_id, paper) do
      seed = "#{canonical_request_id(request_id)}\u0000#{master_id(master)}"
      {:ok, detached_insert_op(master, after_id, seed)}
    end
  end

  # ── linked instances (task-59f078a2fd248698) ────────────────────────────────

  @doc """
  Insert a LINKED instance (a `master-ref` block that follows the master's
  latest published revision) into paper `slug`, through the same
  request-identified op path as `insert_detached/7`. Same contract: `opts`
  pass straight through, the master is resolved inside the TARGET paper's
  scope, and the return is `{:ok, receipt, :applied | :replayed}` or
  `{:error, :paper_not_found | :master_not_found | reason}`.
  """
  def insert_linked(slug, master_id, after_id, dataset, request_id, principal_key, opts \\ [])
      when is_binary(slug) and is_binary(master_id) and is_binary(dataset) do
    with %Document{} = paper <- resolve_paper(slug, dataset, opts),
         {:ok, op} <- linked_insert_op(paper, master_id, after_id, request_id) do
      Content.apply_paper_block_ops_once(slug, [op], dataset, request_id, principal_key, opts)
    else
      nil -> {:error, :paper_not_found}
      {:error, :master_not_found} = err -> err
    end
  end

  @doc """
  The op that inserts a LINKED instance of master `master_id` into the
  already-resolved `paper`: ONE `master-ref` block carrying the master's
  published id and `version: nil` (follow latest), or
  `{:error, :master_not_found}`. Resolved in the paper's scope exactly like
  `insert_op/4`; the block id is seeded off the canonical request id, so a
  retry builds the byte-identical op.
  """
  def linked_insert_op(%Document{} = paper, master_id, after_id, request_id)
      when is_binary(master_id) do
    # A linked instance carries only the master's PUBLISHED id; the public
    # reader resolves published rows and revisions only, so a draft-only master
    # links (and reads "Master unavailable") without exposing its draft.
    if master_in_scope?(master_id, paper) do
      published_id = DraftId.published_id(master_id)
      seed = "#{canonical_request_id(request_id)}\u0000linked\u0000#{published_id}"

      block = %{
        "id" => fresh_id(seed, "master-ref"),
        "type" => MasterRef.type_name(),
        "master" => published_id,
        "version" => nil
      }

      case after_id do
        nil ->
          {:ok, %{"op" => "append-block", "block" => block}}

        id when is_binary(id) ->
          {:ok, %{"op" => "insert-after", "afterId" => id, "block" => block}}
      end
    else
      {:error, :master_not_found}
    end
  end

  @doc """
  DETACH linked instance `block_id` of paper `slug`, through the same
  request-identified op path as `insert_detached/7` and `insert_linked/7`.
  Same contract: `opts` pass straight through, and the return is
  `{:ok, receipt, :applied | :replayed}` or `{:error, :paper_not_found |
  :block_not_found | :not_linked | :master_not_found | :master_unpublished |
  reason}` — see `detach_op/3` for what each refusal means.
  """
  def detach(slug, block_id, dataset, request_id, principal_key, opts \\ [])
      when is_binary(slug) and is_binary(block_id) and is_binary(dataset) do
    with %Document{} = paper <- resolve_paper(slug, dataset, opts),
         {:ok, op} <- detach_op(paper, block_id, request_id) do
      Content.apply_paper_block_ops_once(slug, [op], dataset, request_id, principal_key, opts)
    else
      nil -> {:error, :paper_not_found}
      {:error, _reason} = err -> err
    end
  end

  @doc """
  DETACH: the op that replaces linked instance `block_id` of `paper` with a
  detached copy of what the PUBLIC reader shows for it — the pinned published
  revision, or the master's latest PUBLISHED row — fresh ids and
  `master.mode = "detached"` provenance, the same copy `detached_copy/2`
  builds for an insert. After it the block is plain blocks; later master edits
  never reach it.

  Never the authoring view's draft (0010 §5b, task-01c812041613a8d3): Detach
  needs write access to the PAPER only, and the copy is published with the
  paper, so copying a draft would let a paper editor publish a master draft
  they could not publish. When the reader shows the instance as unavailable
  but the master exists in scope (draft only, withdrawn, or a pin to a
  non-published rev) the detach is refused with `:master_unpublished`; a
  foreign master stays `:master_not_found`, exactly like a missing one.
  `{:error, :block_not_found | :not_linked | :master_not_found |
  :master_unpublished}`.
  """
  def detach_op(%Document{} = paper, block_id, request_id) when is_binary(block_id) do
    with {:ok, ref} <- find_linked(paper, block_id),
         {:ok, node, master} <- resolve_published(paper, ref) do
      seed = "#{canonical_request_id(request_id)}\u0000detach\u0000#{block_id}"
      copy = detached_copy(%{master | content: %{"node" => node}}, seed)
      {:ok, %{"op" => "replace-block", "id" => block_id, "block" => copy}}
    end
  end

  @doc """
  PIN (`pin? = true`) or UNPIN (`false`) linked instance `block_id` of paper
  `slug`, through the same request-identified op path as `insert_detached/7`,
  `insert_linked/7` and `detach/6`. Same contract: `opts` pass straight
  through, and the return is `{:ok, receipt, :applied | :replayed}` or
  `{:error, :paper_not_found | :block_not_found | :not_linked |
  :master_not_found | :master_unpublished | reason}` — see `pin_op/3` for
  what each refusal means.
  """
  def pin(slug, block_id, pin?, dataset, request_id, principal_key, opts \\ [])
      when is_binary(slug) and is_binary(block_id) and is_boolean(pin?) and is_binary(dataset) do
    with %Document{} = paper <- resolve_paper(slug, dataset, opts),
         {:ok, op} <- pin_op(paper, block_id, pin?) do
      Content.apply_paper_block_ops_once(slug, [op], dataset, request_id, principal_key, opts)
    else
      nil -> {:error, :paper_not_found}
      {:error, _reason} = err -> err
    end
  end

  @doc """
  PIN (`pin? = true`): the op that freezes linked instance `block_id` to the
  master's latest PUBLISHED revision (the published row's `rev`), so later
  master edits and publishes no longer show. UNPIN (`false`): back to
  `version: nil`, follow latest.

  Never the draft (0010 §5b, task-881d4b6e857b1b65): publishing mints a NEW
  rev, so a draft rev is never a published revision and the public reader
  (published rows and revisions only) could never show a pin to it. A master
  with no published row — unpublished by its author, or born as a draft
  through another door — has nothing the public may see, so the pin is
  refused with `:master_unpublished`.
  `{:error, :block_not_found | :not_linked | :master_not_found |
  :master_unpublished}`.
  """
  def pin_op(%Document{} = paper, block_id, pin?) when is_binary(block_id) do
    with {:ok, {master_id, _version}} <- find_linked(paper, block_id) do
      version = if pin?, do: published_rev_in_scope(master_id, paper), else: {:ok, nil}

      with {:ok, v} <- version do
        {:ok, %{"op" => "patch-block", "id" => block_id, "patch" => %{"version" => v}}}
      end
    end
  end

  @doc "True when `block` is a linked instance (a `master-ref` block)."
  def linked?(%{"type" => type}), do: type == MasterRef.type_name()
  def linked?(_), do: false

  @doc "See `Barkpark.Plugins.Bulldocs.Masters.Linked.render_map/3`."
  defdelegate render_map(scope, blocks, opts \\ []), to: Linked

  @doc "See `Barkpark.Plugins.Bulldocs.Masters.Linked.live_instances/1`."
  defdelegate live_instances(master), to: Linked

  defp find_linked(%Document{content: content}, block_id) do
    case find_node(%Document{content: content}, block_id) do
      {:ok, %{"type" => "master-ref", "master" => master} = block} when is_binary(master) ->
        {:ok, {master, MasterRef.version(block)}}

      {:ok, _other} ->
        {:error, :not_linked}

      {:error, :block_not_found} = err ->
        err
    end
  end

  # What the public reader resolves for `ref` (published rows and published
  # revisions only). Unresolvable while the master exists in scope in any form
  # is `:master_unpublished`; absent from scope (missing or foreign) is
  # `:master_not_found`.
  defp resolve_published(paper, {master_id, _version} = ref) do
    case Linked.resolve(paper, ref, published_only: true) do
      {:ok, node, master} ->
        {:ok, node, master}

      :error ->
        if master_in_scope?(master_id, paper) do
          {:error, :master_unpublished}
        else
          {:error, :master_not_found}
        end
    end
  end

  @doc """
  The masters an author may insert into `paper`: exactly the masters in the
  paper's own workspace, project and dataset (`list_masters/2` with the
  paper's scope, the same scope `insert_op/4` resolves in).
  """
  def list_for_paper(%Document{} = paper) do
    list_masters(paper.dataset,
      workspace_id: paper.workspace_id,
      project_id: paper.project_id
    )
  end

  @doc """
  Same as `list_for_paper/1`, resolving paper `slug` first (same scope rule
  as `insert_detached/7`). `{:ok, [%Document{}]}` or
  `{:error, :paper_not_found}` — the HTTP seam, since a caller with an
  already-resolved paper (the Studio socket) uses `list_for_paper/1` directly.
  """
  def list_for_paper(slug, dataset, opts) when is_binary(slug) and is_binary(dataset) do
    case resolve_paper(slug, dataset, opts) do
      %Document{} = paper -> {:ok, list_for_paper(paper)}
      nil -> {:error, :paper_not_found}
    end
  end

  @doc """
  Pure: may `node` be saved as a master? The same refusal set as
  `save_master/4` (`:not_masterable`, `:locked_block`, `:bound_field`), as a
  boolean the editor uses to decide whether to offer the action.
  """
  def masterable?(node) when is_map(node), do: match?({:ok, _}, masterable(node))
  def masterable?(_), do: false

  # ── helpers ─────────────────────────────────────────────────────────────────

  # The op path canonicalizes the request id (`Ecto.UUID.cast/1`) before keying
  # the replay; seed the ids off the SAME canonical form, so a retry that
  # spells the UUID differently still rebuilds a byte-identical op. A
  # non-UUID id is refused by the op path itself.
  defp canonical_request_id(request_id) do
    case Ecto.UUID.cast(request_id) do
      {:ok, canonical} -> canonical
      :error -> to_string(request_id)
    end
  end

  # Same scope rule as the block-op path's paper lookup: an explicit workspace
  # wins; absent one, the seeded Default workspace; absent that, unscoped.
  defp resolve_paper(slug, dataset, opts) do
    case Keyword.get(opts, :workspace_id) do
      ws when is_binary(ws) and ws != "" ->
        Content.get_paper(slug, dataset,
          workspace_id: ws,
          project_id: Keyword.get(opts, :project_id)
        )

      _ ->
        case Barkpark.Tenancy.get_default_workspace() do
          %{id: ws_id} when is_binary(ws_id) ->
            Content.get_paper(slug, dataset, workspace_id: ws_id)

          _ ->
            Content.get_paper(slug, dataset)
        end
    end
  end

  defp authorize_new(nil, _doc_id), do: :ok

  defp authorize_new(authorize, doc_id) when is_function(authorize, 2) do
    if authorize.(@type_name, doc_id), do: :ok, else: {:error, :outside_grant}
  end

  defp fresh_doc_id(id) when is_binary(id) do
    ids = [DraftId.published_id(id), DraftId.draft_id(id)]

    if Repo.exists?(from(d in Document, where: d.doc_id in ^ids)),
      do: {:error, :doc_id_taken},
      else: :ok
  end

  # The master's rows in the paper's exact scope: workspace, project AND
  # dataset matched in the query, so a foreign master is indistinguishable
  # from none. The published row and the draft are each picked out BY ID and
  # returned by role; nothing here depends on how the two ids sort (`drafts.`
  # sorts before most published ids, which once made a "first row" pick copy
  # the draft).
  defp master_rows_in_scope(master_id, %Document{} = paper) do
    base = DraftId.published_id(master_id)
    draft = DraftId.draft_id(base)
    ids = [base, draft]

    rows =
      from(d in Document,
        where: d.type == @type_name and d.dataset == ^paper.dataset and d.doc_id in ^ids
      )
      |> scope_eq(:workspace_id, paper.workspace_id)
      |> scope_eq(:project_id, paper.project_id)
      |> Repo.all()

    %{
      published: Enum.find(rows, &(&1.doc_id == base)),
      draft: Enum.find(rows, &(&1.doc_id == draft))
    }
  end

  # True when master `master_id` exists in the paper's scope in any form.
  defp master_in_scope?(master_id, paper) do
    case master_rows_in_scope(master_id, paper) do
      %{published: nil, draft: nil} -> false
      _ -> true
    end
  end

  # The PUBLISHED master row in the paper's scope: the only row a copy that
  # ships with the paper may come from (0010 §5b). In scope only as a draft is
  # `:master_unpublished`; missing or foreign is `:master_not_found`.
  defp published_master_in_scope(master_id, paper) do
    case master_rows_in_scope(master_id, paper) do
      %{published: %Document{} = master} -> {:ok, master}
      %{draft: %Document{}} -> {:error, :master_unpublished}
      _ -> {:error, :master_not_found}
    end
  end

  # The PUBLISHED row's rev of master `master_id`, in the paper's exact scope
  # (the same rule as `published_master_in_scope/2`).
  defp published_rev_in_scope(master_id, %Document{} = paper) do
    case published_master_in_scope(master_id, paper) do
      {:ok, %Document{rev: rev}} when is_binary(rev) -> {:ok, rev}
      {:ok, %Document{}} -> {:error, :master_unpublished}
      {:error, _} = err -> err
    end
  end

  defp scope_eq(query, field, nil), do: from(d in query, where: is_nil(field(d, ^field)))
  defp scope_eq(query, field, value), do: from(d in query, where: field(d, ^field) == ^value)

  defp find_node(%Document{content: content}, block_id) do
    (content || %{})
    |> Map.get("blocks", [])
    |> BodyWalk.collect(fn
      %{"id" => ^block_id, "type" => type} = node when is_binary(type) -> [node]
      _ -> []
    end)
    |> case do
      [node | _] -> {:ok, node}
      [] -> {:error, :block_not_found}
    end
  end

  defp masterable(node) do
    tier = Tiers.tier_of(node)

    cond do
      tier not in @tiers -> {:error, :not_masterable}
      any_node?(node, &locked_or_slot_role?/1) -> {:error, :locked_block}
      any_node?(node, &bound?/1) -> {:error, :bound_field}
      true -> {:ok, tier}
    end
  end

  # The name the picker shows when the author gave none: the node's own title
  # (a section's heading line), else its block type.
  defp default_title(%{"title" => title}) when is_binary(title) and title != "", do: title
  defp default_title(node), do: node["type"]

  defp any_node?(node, pred),
    do: BodyWalk.collect(node, &if(pred.(&1), do: [true], else: [])) != []

  defp locked_or_slot_role?(%{"locked" => true}), do: true
  defp locked_or_slot_role?(%{"role" => role}) when role in @template_roles, do: true
  defp locked_or_slot_role?(_), do: false

  defp bound?(%{"fieldName" => name}) when is_binary(name) and name != "", do: true
  defp bound?(_), do: false

  # Every map carrying a binary "id" gets a fresh one: `mst-` + 12 hex of
  # sha256(seed, old id). One mapping per old id, so ids the node repeats stay
  # consistent; deterministic, so a retried request rebuilds the same op.
  defp id_map(node, seed) do
    node
    |> collect_ids([])
    |> Map.new(fn id -> {id, fresh_id(seed, id)} end)
  end

  defp collect_ids(%{} = map, acc) do
    acc =
      case map do
        %{"id" => id} when is_binary(id) and id != "" -> [id | acc]
        _ -> acc
      end

    map |> Map.delete("id") |> Map.values() |> collect_ids(acc)
  end

  defp collect_ids(list, acc) when is_list(list), do: Enum.reduce(list, acc, &collect_ids/2)
  defp collect_ids(_other, acc), do: acc

  # Replace every id with its fresh twin AND rewrite every INTERNAL reference —
  # a value that names one of the node's own old ids — so it points at the
  # copy, not at the source block it was saved from. A reference to an id that
  # is NOT inside the node (another block of the source paper, another paper)
  # is left alone: only the node's own ids are in `ids`.
  #
  # The reference shapes PortableDoc carries by block id:
  #   * `anchor` — a blockref's `^anchor` (node or mark attrs) and a TOC
  #     entry's anchor;
  #   * `href` of the form `#<id>` — an in-page link mark.
  defp fresh_ids(%{} = map, ids) do
    Map.new(map, fn
      {"id", id} when is_binary(id) and id != "" -> {"id", Map.get(ids, id, id)}
      {"anchor", ref} when is_binary(ref) -> {"anchor", Map.get(ids, ref, ref)}
      {"href", "#" <> ref} -> {"href", "#" <> Map.get(ids, ref, ref)}
      {k, v} -> {k, fresh_ids(v, ids)}
    end)
  end

  defp fresh_ids(list, ids) when is_list(list), do: Enum.map(list, &fresh_ids(&1, ids))
  defp fresh_ids(other, _ids), do: other

  defp fresh_id(seed, id) do
    hex =
      :crypto.hash(:sha256, [seed, 0, id])
      |> Base.encode16(case: :lower)
      |> binary_part(0, 12)

    "mst-" <> hex
  end
end
