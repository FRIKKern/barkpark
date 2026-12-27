defmodule Barkpark.Content.Papers.BpmlView do
  @moduledoc """
  The reader's view of a Paper as BPML: the blocks and label fields an
  anonymous reader may see, under the Paper's own schema. Working copies
  resolve published tasks even when the paper itself is a draft.

  ONE builder serves the pull (`GET /papers/:slug/source`), the answers to a
  push that updates or creates a Paper, and the comparison a push is diffed
  against (`Bpml.Diff.derive/3`). What it refuses, all four refuse alike, and
  a push it refuses writes nothing.

  It refuses a missing or redacted block list, an untyped block, a hidden
  match key (`Bpml.Diff.match_keys/0`, at any depth), a body emptied by
  redaction, and a cache that holds text its stored blocks lack. A BPML
  print must read back as BPML. Refusals never quote stored content.

  An editor can read a new Paper before it has body content. Native proof
  covers even an empty block list. A BPML pull needs a visible heading if
  the Paper has no body.

  Sync returns the paper as saved. A batch receipt can extend a verified
  read with a new fingerprint. Both check the saved row inside the write's
  transaction. A refusal rolls the write back.

  The pull also answers the fingerprint of its bytes (`hash/1`, sent as
  `x-bpml-view`), so a push can tell that the view changed since its pull at
  the same rev.
  """

  require Logger

  alias Barkpark.Content
  alias Barkpark.Content.{BoundValues, CallerContext, Document, Envelope}
  alias Barkpark.Content.Papers.Hollow
  alias Barkpark.PortableDoc.{BlockIds, Bpml, Projection}
  alias Barkpark.PortableDoc.Bpml.{CalloutBody, Diff, ListItems, PrintMark, SectionLayout}
  alias Barkpark.PortableDoc.Bpml.WriteWall

  # A block holding a form a fingerprint-less push may not change: only a bp
  # that sends its pull's fingerprint back can change it.
  @update_hint "update bp, then bp paper pull and make your edit again"

  @reasons %{
    ambiguous_source: "this Paper's stored HTML holds text its blocks lack",
    semantic_empty: "the reader's view of this Paper is empty",
    hidden_block_id: "the reader may not see the ids this Paper's blocks are matched by",
    scope_unresolved: "no reader schema resolves for this Paper's dataset, workspace and project",
    unreadable_print: "the reader's view of this Paper does not read back as BPML",
    redacted_source: "the reader may see none of this Paper's blocks",
    invalid_blocks: "a block of this Paper has no type"
  }

  @type t ::
          {:blocks, blocks :: [map()], fields :: map()}
          | {:html, String.t()}
          | {:error, atom()}

  @doc """
  The view of `paper`. `scope` is the caller's tenant scope (`[]` for a flat
  route; the Paper's own workspace and project fill any gap), and
  `perspective` decides which task rows a task block resolves to. Pure but
  for the schema and label reads: it writes nothing. A Paper whose scope and
  dataset resolve no `paper` schema, not even the global one (a dataset
  outside the seeded one with none registered), has no view
  (`scope_unresolved`).
  """
  @spec of(Document.t(), String.t(), keyword(), atom()) :: t()
  def of(%Document{} = paper, dataset, scope, perspective) do
    case Content.Papers.reader_schema(paper, "paper", dataset, scope) do
      nil -> {:error, :scope_unresolved}
      schema -> of_schema(paper, schema, dataset, perspective)
    end
  end

  defp of_schema(paper, schema, dataset, perspective, opts \\ []) do
    rendered = Envelope.render(paper, schema, CallerContext.anonymous(), :published, opts)

    case projected_view(paper, rendered, dataset, perspective) do
      :no_blocks ->
        case Content.Papers.reader_source_from_fields(paper, rendered, dataset) do
          {:blocks, _blocks} -> {:error, :redacted_source}
          other -> other
        end

      view ->
        view
    end
  end

  # The source route and an opted-in JSON read use the same block checks
  # and task resolution. The envelope has already applied field visibility.
  defp projected_view(paper, rendered, dataset, perspective) do
    content = paper.content || %{}
    stored = Projection.read_blocks(content)

    case rendered["blocks"] do
      blocks when is_list(blocks) and is_list(stored) ->
        cond do
          not Enum.all?(blocks, &typed?/1) ->
            {:error, :invalid_blocks}

          # A push matches its blocks to the stored ones by these keys; a view
          # without them cannot be pushed back without minting new blocks.
          hides_match_key?(stored, blocks) ->
            {:error, :hidden_block_id}

          # An empty canvas is editable. Keep refusing a populated body
          # that only looks empty because the reader cannot see its content.
          Hollow.hollow?(blocks) and
              (not Hollow.hollow?(stored) or
                 (rendered["title"] in [nil, ""] and
                    is_nil(Content.Papers.BlockOps.heading_title(blocks)))) ->
            {:error, :semantic_empty}

          # A cache that holds text its stored blocks lack is refused.
          Content.Papers.cache_provenance(paper, stored, content["body_html"], dataset) ==
              :divergent ->
            {:error, :ambiguous_source}

          true ->
            resolved =
              Content.Papers.resolve_tasks_in_blocks(
                blocks,
                task_scope(paper, perspective),
                dataset
              )

            # Envelope also emits the column title for rows without a bound
            # title field. Retain its presence only if it survived redaction.
            {:blocks, resolved, Map.take(rendered, ["title" | Map.keys(content)])}
        end

      _ ->
        :no_blocks
    end
  end

  defp typed?(%{"type" => type}) when is_binary(type), do: String.trim(type) != ""
  defp typed?(_block), do: false

  # Redaction drops keys and keeps every list's length, so stored and shown
  # positions pair up at any depth.
  defp hides_match_key?(%{} = stored, %{} = shown) do
    Enum.any?(Diff.match_keys(), &(Map.has_key?(stored, &1) and not Map.has_key?(shown, &1))) or
      Enum.any?(shown, fn {key, value} -> hides_match_key?(Map.get(stored, key), value) end)
  end

  defp hides_match_key?(stored, shown) when is_list(stored) and is_list(shown) do
    length(stored) == length(shown) and
      stored |> Enum.zip(shown) |> Enum.any?(fn {s, v} -> hides_match_key?(s, v) end)
  end

  defp hides_match_key?(_stored, _shown), do: false

  @doc """
  `paper`'s view printed as `bp paper pull` gets it (flat route, published
  task rows): the bytes the pull, push and create answers carry, or the
  refusal (`refusal/1`) every one of them gives.
  """
  @spec print(Document.t(), String.t()) :: {:ok, String.t()} | {:refused, map()}
  def print(%Document{} = paper, dataset) do
    case of(paper, dataset, [], :published) do
      {:blocks, blocks, fields} ->
        with {:ok, bpml, _pulled} <- printed(paper, blocks, fields), do: {:ok, bpml}

      other ->
        {:refused, refusal(other)}
    end
  end

  @doc """
  Fingerprint the JSON read's already redacted envelope. Return the exact
  resolved blocks, title and op revision used for the proof alongside it.
  No schema, caller or bound value is looked up again for the fingerprint.
  """
  def json_anchor(%Document{} = paper, rendered, perspective, mode) do
    with {:ok, rev} <- Content.Papers.op_rev(paper),
         true <- rendered["rev"] === paper.content["rev"],
         {:blocks, blocks, fields} <- projected_view(paper, rendered, paper.dataset, perspective),
         {:ok, bytes} <- view_bytes(paper, {:blocks, blocks, fields}, mode) do
      result = Map.merge(rendered, %{"blocks" => blocks, "rev" => rev})
      {:ok, result, hash(bytes)}
    else
      _ -> :no_anchor
    end
  end

  # A printer crash leaves a JSON read or receipt without proof. A write
  # relying on that proof must refuse it. Never log stored values.
  defp printed_for_proof(paper, blocks, fields) do
    printed(paper, blocks, fields)
  rescue
    error -> no_json_proof(error.__struct__)
  catch
    kind, _reason -> no_json_proof(kind)
  end

  defp no_json_proof(reason) do
    Logger.error("BPML JSON proof omitted after printer failure (#{inspect(reason)})")
    :no_anchor
  end

  defp view_bytes(paper, {:blocks, blocks, fields}, :bpml) do
    with {:ok, bpml, _pulled} <- printed_for_proof(paper, blocks, fields), do: {:ok, bpml}
  end

  # A native editor reads the JSON blocks themselves, including forms that
  # have no BPML spelling. Bind only what that response shows, with a distinct
  # encoding from BPML, and include the tenant, document and op revision.
  defp view_bytes(paper, {:blocks, blocks, fields}, :blocks) do
    labels = Map.take(fields, ~w(description tags))

    identity =
      {paper.workspace_id, paper.project_id, paper.dataset, paper.doc_id, paper.content["rev"]}

    data = {:paper_blocks_v1, identity, fields["title"], labels, blocks}
    {:ok, :erlang.term_to_binary(data, [:deterministic])}
  end

  defp view_bytes(_paper, other, _mode), do: {:refused, refusal(other)}

  defp block_view?(paper, projection, view) do
    with {:ok, bytes} <- view_bytes(paper, projection, :blocks) do
      hash(bytes) == view
    else
      _ -> false
    end
  end

  @doc """
  The fingerprint of a pull's bytes (sha256, lowercase hex). The pull answers
  it in `x-bpml-view`; a push that carries it back is refused (412) when the
  row's view prints differently now, at any rev.
  """
  @spec hash(binary()) :: String.t()
  def hash(bytes) when is_binary(bytes),
    do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)

  @doc """
  A view `of/4` built, printed: the bytes, and the blocks they read back as,
  which is what a push of those bytes carries. Refused when the view does not
  print, or its print does not read back.
  """
  @spec printed(Document.t(), [map()], map()) :: {:ok, String.t(), [map()]} | {:refused, map()}
  def printed(%Document{} = paper, blocks, fields) do
    if Hollow.hollow?(blocks) and is_nil(Content.Papers.BlockOps.heading_title(blocks)) do
      {:refused, refusal({:error, :semantic_empty})}
    else
      print_blocks(paper, blocks, fields)
    end
  end

  defp print_blocks(paper, blocks, fields) do
    bpml = Bpml.print_paper(Content.Papers.bpml_paper_map(paper, blocks, fields))

    case Bpml.parse_copy(bpml) do
      {:ok, parsed} -> {:ok, bpml, parsed["blocks"] || []}
      {:error, _errors} -> {:refused, refusal({:error, :unreadable_print})}
    end
  rescue
    e in Bpml.UnprintableError -> {:refused, refusal({:unprintable, Exception.message(e)})}
  end

  @doc """
  The ops a push of `copy` (a `Bpml.parse_copy/1` paper) derives against
  `paper`, compared with the blocks the pull's text reads back as: a pushed
  block that spells as the pull printed it was not edited, so an unedited push
  derives no op whatever the view hides. A callout's body and `<kept>` lines
  follow `Bpml.CalloutBody.resolve/4` first; its notes come back with the ops.
  `Bpml.WriteWall` refuses, before that, a copy pulled from another view (its
  `bpmlView` fingerprint, 412) and a hidden label field it sets (422
  `bpml_unshown`), and after it, an id pushed twice (422 `bpml`) and blocks
  that change what the pull did not show (422 `bpml_unshown`), then an
  edited place layout that breaks seam 1 in a new way (422 `bpml`,
  `Bpml.SectionLayout.check/2`, the arrangement verbs' gate). Between the
  two, a list item id pushed twice in one block is refused (422 `bpml`,
  `Bpml.ListItems.check_ids/2`), and a list item with an id gets back what
  BPML cannot spell (`Bpml.ListItems.carry/2`). A list whose `task` the copy
  changed to another text is refused too (422 `bpml`,
  `Bpml.ListItems.check_tasks/2`).
  Refused, writing nothing, when the view cannot be built or printed. The
  Paper the ops leave is checked as saved (`saved_check/1`).
  """
  @spec push(Document.t(), map(), String.t()) ::
          {:ok, [map()], [String.t()]}
          | {:refused, map()}
          | {:error, :diff_verification_failed}
  def push(%Document{} = paper, %{} = copy, dataset) do
    with {:ok, stored, target, notes} <- push_target(paper, copy, dataset),
         {:ok, _blocks, ops} <- Diff.derive_target(stored, target) do
      {:ok, ops, notes}
    end
  end

  # Push and validate resolve the same stored omissions and check the same final target.
  defp push_target(paper, copy, dataset) do
    stored = Projection.read_blocks(paper.content || %{}) || []
    copy = Map.update(copy, "blocks", [], &BlockIds.ensure_block_ids(&1 || []))

    with {:ok, shown, fields, pulled} <- verified_view(paper, dataset, copy["bpmlView"]),
         pulled = BlockIds.ensure_block_ids(pulled),
         {:ok, pushed, notes} <- CalloutBody.resolve(stored, shown, pulled, copy),
         :ok <- ListItems.check_tasks(pushed, BlockIds.ensure_block_ids(stored)),
         {:ok, pushed, view_notes} <-
           older_view(paper, {stored, shown, fields}, pulled, pushed, copy),
         {:ok, target} <-
           checked_target(paper, fields, Map.put(copy, "blocks", pushed), fn stored, blocks ->
             carried = ListItems.carry(blocks, stored)
             # A hidden-block edit can be refused during resolution, before
             # the final target check. Match native edits for ifRev-only copies.
             revision_only? = not is_nil(copy["ifRev"]) and is_nil(copy["bpmlView"])

             case wall(paper, {stored, shown, fields}, pulled, carried, copy) do
               {:refused, %{code: "bpml_unshown"}} when revision_only? -> WriteWall.missing_view()
               result -> result
             end
           end) do
      {:ok, stored, target, notes ++ view_notes}
    else
      {:refused, _body} = refused -> refused
      view -> {:refused, refusal(view)}
    end
  end

  # Every paper write and dry run checks the authored fields and identities
  # before resolving omissions, then the resulting layout and stored blocks.
  # Only a BPML working copy needs to restore content its print omitted.
  defp checked_target(paper, fields, copy, resolve) do
    content = if paper, do: paper.content || %{}, else: %{}
    stored = Projection.read_blocks(content) || []
    blocks = copy["blocks"]

    with :ok <- Content.Papers.check_op_rev(paper, copy["ifRev"]),
         :ok <- check_editor_labels(content, fields, copy),
         :ok <- WriteWall.check_fields(content, fields, copy),
         :ok <- WriteWall.unique_ids(blocks, stored),
         :ok <- ListItems.check_ids(blocks, stored),
         {:ok, target} <- resolve.(stored, blocks),
         :ok <- SectionLayout.check(stored, target),
         :ok <- check_view(stored, target, copy["bpmlView"], fields) do
      {:ok, target}
    else
      {:error, :precondition_failed} ->
        {:refused,
         %{code: "precondition_failed", message: "ifRev must match the current paper revision"}}

      other ->
        other
    end
  end

  # A sidebar edit, including an empty description, requires the entire
  # stored value to be visible both when the editor opened and at save.
  defp check_editor_labels(content, fields, %{"bpmlView" => {:editor, {_, opened}}} = copy) do
    changes = Map.drop(copy, ~w(blocks bpmlView ifRev))

    if Enum.all?(changes, fn {key, _} ->
         stored = {:ok, content[key]}

         key in ~w(description tags) and Map.fetch(opened, key) === stored and
           Map.fetch(fields, key) === stored
       end) do
      :ok
    else
      WriteWall.stale_view()
    end
  end

  defp check_editor_labels(_content, _fields, _copy), do: :ok

  # The server retains the reader projection loaded by the socket. Each
  # changed or removed block must occur intact in that snapshot and still
  # be readable. Keeping a redacted block permits edits to its neighbours.
  defp check_view(stored, target, {:editor, {_, opened}}, fields) do
    changed = stored -- target

    with :ok <- WriteWall.check_target_view(changed, opened["blocks"] || [], nil),
         do: WriteWall.check_target_view(changed, fields["blocks"] || [], nil)
  end

  # ContextualHistory verified the receipt's exact field value. Only its
  # guarded result is authorized, and the affected block must be visible.
  defp check_view(stored, target, {:history, {_, authorized}}, fields) do
    if target === authorized,
      do: WriteWall.check_target_view(stored -- target, fields["blocks"] || [], nil),
      else: WriteWall.missing_view()
  end

  defp check_view(stored, target, view, _fields),
    do: WriteWall.check_target_view(stored, target, view)

  @doc "Capture the editor's readable blocks, labels and row revision when its buffer loads."
  def editor_view(%Document{type: "paper"} = paper, %CallerContext{} = caller) do
    content = paper.content || %{}

    cond do
      is_list(Projection.read_blocks(content)) ->
        {paper.rev, editor_fields(paper, caller)}

      paper.status == "draft" and is_nil(content["blocks"]) and is_nil(content["body"]) and
          is_nil(content["body_html"]) ->
        # A first paragraph can start an empty draft, never replace an HTML source.
        empty = %{paper | content: Map.put(content, "blocks", [])}
        fields = editor_fields(empty, caller)
        if fields["blocks"] == [], do: {paper.rev, fields}

      true ->
        nil
    end
  end

  def editor_view(_, _), do: nil

  # An empty sidebar input can be readable or private. Project its empty
  # value too, so a missing key in the result always means it was hidden.
  defp editor_fields(paper, caller) do
    content = Map.merge(%{"description" => nil, "tags" => nil}, paper.content || %{})
    fields = reader_fields(%{paper | content: content}, caller)
    Map.take(fields, ~w(blocks description tags))
  end

  @doc "Carry the server-held view through the same final check as a native edit."
  def editor_opts(opts, opened) do
    [bpml_view: {:editor, opened}, keep_untouched: true] ++ opts
  end

  @doc """
  Check a native target before ingest, block ops or JSON validation. Only the
  caller's supplied labels count as edits. Stored labels carried over by the
  writer must not turn a block-only change into a hidden-field write.
  """
  @spec check_target(Document.t() | nil, [map()], term(), map(), CallerContext.t() | nil) ::
          :ok | {:refused, map()}
  def check_target(paper, target, view, attrs, reader \\ nil) do
    copy =
      attrs
      |> Map.take(
        ~w(title description tags style source_doc goal_id event_type dedup_bypass packs body_html ifRev)
      )
      |> Map.put("blocks", target)
      |> Map.put("bpmlView", if(paper, do: view))

    with {:ok, fields, pulled} <- target_view(paper, view, copy, reader),
         {:ok, _} <- checked_target(paper, fields, copy, &native_target(&1, &2, pulled)) do
      :ok
    end
  end

  defp native_target(_stored, target, nil), do: {:ok, target}

  defp native_target(stored, target, {:blocks, shown}) do
    with :ok <- WriteWall.check(stored, shown, target, format: :blocks), do: {:ok, target}
  end

  defp native_target(stored, target, pulled) do
    with :ok <- WriteWall.check(stored, pulled, target), do: {:ok, target}
  end

  # Only server code supplies these tuples. Bind the loaded fields to the
  # opaque row revision and require an explicit integer revision as well.
  defp target_view(
         %Document{rev: rev} = paper,
         {:editor, {rev, opened}},
         %{"ifRev" => expected},
         %CallerContext{} = reader
       )
       when is_binary(rev) and rev != "" and is_map(opened) and not is_nil(expected),
       do: {:ok, editor_fields(paper, reader), nil}

  # A history receipt only authorizes blocks at the original row revision.
  defp target_view(
         %Document{rev: rev} = paper,
         {:history, {rev, _}},
         %{"ifRev" => expected} = copy,
         reader
       )
       when is_binary(rev) and not is_nil(expected) and map_size(copy) == 3,
       do: {:ok, reader_fields(paper, reader), nil}

  defp target_view(_, {kind, _}, _, _) when kind in [:editor, :history],
    do: WriteWall.missing_view()

  defp target_view(nil, _view, _copy, _reader), do: {:ok, %{}, nil}

  # The server supplies the native reader. A JSON body cannot choose it.
  # A BPML copy always uses its own public print, even for a privileged editor.
  defp target_view(paper, nil, copy, reader) do
    if copy["tags"] || copy["description"] || not is_nil(copy["ifRev"]) do
      context = if is_nil(copy["ifRev"]), do: CallerContext.anonymous(), else: reader
      {:ok, reader_fields(paper, context), nil}
    else
      {:ok, %{}, nil}
    end
  end

  defp target_view(paper, view, copy, _reader) do
    projection = of(paper, paper.dataset, [], :published)

    # This anchor is for revision-fenced native block operations only.
    if not is_nil(copy["ifRev"]) and Map.drop(copy, ~w(ifRev bpmlView blocks)) == %{} and
         block_view?(paper, projection, view) do
      {:blocks, shown, fields} = projection
      {:ok, fields, {:blocks, shown}}
    else
      case verify_print(paper, projection, view) do
        {:ok, _, fields, pulled} -> {:ok, fields, pulled}
        {:refused, %{code: "bpml_unprintable"}} -> WriteWall.stale_view()
        other -> other
      end
    end
  end

  defp reader_fields(paper, caller) do
    case Content.Papers.reader_schema(paper, "paper", paper.dataset) do
      nil -> %{}
      schema -> Envelope.render(paper, schema, caller || CallerContext.anonymous())
    end
  end

  defp verified_view(paper, dataset, view),
    do: verify_print(paper, of(paper, dataset, [], :published), view)

  defp verify_print(paper, projection, view) do
    with {:blocks, shown, fields} <- projection,
         {:ok, bpml, pulled} <- printed_for_proof(paper, shown, fields),
         :ok <- WriteWall.same_view(hash(bpml), view) do
      {:ok, shown, fields, pulled}
    else
      :no_anchor -> WriteWall.stale_view()
      {:refused, _body} = refused -> refused
      other -> {:refused, refusal(other)}
    end
  end

  # A copy without its pull's fingerprint, read against a view that may have
  # printed it (`WriteWall.older_view/3`), as far as its print mark is
  # believed. What the view hid at the pull cannot be known from what is
  # stored now: a schema row keeps no history and is deleted outright (a
  # workspace's own row gives way to an older shared one), and a named type
  # it inlines changes without touching it. So every copy without the
  # fingerprint is read so, whatever the schema rows say.
  defp older_view(paper, {stored, shown, fields}, pulled, pushed, copy) do
    if is_nil(copy["bpmlView"]) do
      with {:ok, _bpml, before} <-
             printed(paper, PrintMark.before(shown, PrintMark.believed(copy)), fields) do
        WriteWall.older_view(stored, {pulled, BlockIds.ensure_block_ids(before)}, pushed)
      end
    else
      {:ok, pushed, []}
    end
  end

  # The write wall's target. A push without its pull's fingerprint is believed
  # up to `PrintMark.believed/1`; a form the view holds past that is unshown to
  # it, so the wall reads the push against the view as the printer before
  # that form printed it, and its refusal says to update bp.
  defp wall(paper, {stored, shown, fields}, pulled, pushed, copy) do
    believed = PrintMark.believed(copy)

    with {:ok, target} <- WriteWall.target(stored, pulled, pushed) do
      if PrintMark.newer(shown, believed) == [] do
        {:ok, target}
      else
        with {:ok, _bpml, before} <- printed(paper, PrintMark.before(shown, believed), fields) do
          case WriteWall.target(stored, BlockIds.ensure_block_ids(before), pushed, items: false) do
            {:refused, %{code: "bpml_unshown"} = body} -> {:refused, %{body | hint: @update_hint}}
            other -> other
          end
        end
      end
    end
  end

  @doc """
  A pushed copy (`Bpml.parse_copy/1`) for a Paper that does not exist yet, as
  a create reads it: refused when its `<paper slug>` names another Paper, or
  when it holds a `<kept>` line (it stands for no stored block), or a list
  item or top-level block id twice.
  """
  @spec create_copy(map(), String.t()) :: {:ok, map()} | {:refused, map()}
  def create_copy(%{} = copy, slug) do
    case check_new_copy(copy, slug) do
      {:error, errors} ->
        {:refused, %{code: "bpml", message: "the BPML document did not parse", errors: errors}}

      result ->
        result
    end
  end

  # Validation reports individual parser errors with their line numbers.
  defp check_new_copy(copy, slug) do
    doc_slug = copy["slug"]

    if is_binary(doc_slug) and doc_slug != "" and doc_slug != slug do
      {:refused,
       %{
         code: "slug_mismatch",
         message:
           "the document says <paper slug=\"#{doc_slug}\"> but you pushed to #{slug} — " <>
             "nothing was written",
         hint:
           "the pushed path is the paper's identity; rename the file or fix the <paper slug> " <>
             "so they agree"
       }}
    else
      with {:ok, paper} <- Bpml.clean_copy(copy),
           blocks = paper["blocks"] || [],
           :ok <- ListItems.check_tasks(blocks, []),
           :ok <- check_target(nil, blocks, nil, paper) do
        {:ok, paper}
      end
    end
  end

  @doc """
  `ListItems.check_tasks/2` for a whole `<paper>` sent to the ingest door, which
  replaces the Paper's blocks when it exists. `scope` is the write's own.
  """
  @spec check_ingest(String.t(), [map()], String.t(), keyword()) :: :ok | {:refused, map()}
  def check_ingest(slug, blocks, dataset, scope),
    do: ListItems.check_tasks(blocks || [], stored_blocks(slug, dataset, scope))

  @doc "The blocks stored for `slug`, each with an id; none when there is no such Paper."
  @spec stored_blocks(String.t(), String.t(), keyword()) :: [map()]
  def stored_blocks(slug, dataset, scope) do
    paper = Content.get_paper(slug, dataset, scope)
    blocks = (paper && Projection.read_blocks(paper.content || %{})) || []
    BlockIds.ensure_block_ids(blocks)
  end

  @doc """
  A copy (`Bpml.parse_copy/1`) as the validate dry run reads it, so
  `bp paper push --check` answers what the push would: against the Paper at
  the command's target slug (falling back to `<paper slug>` for older clients).
  A target with no stored Paper follows `create_copy/2`. On an existing Paper,
  an edited layout passes the push's seam 1 gate (`Bpml.SectionLayout.check/2`).
  `scope` is the ingest tenant rule's answer, `{:ok, {workspace_id,
  project_id}}`; a refused scope reads no Paper.
  """
  @spec check_copy(
          map(),
          String.t(),
          {:ok, {term(), term()}} | {:error, term()},
          String.t() | nil
        ) ::
          {:ok, map()} | {:error, list()} | {:refused, map()}
  def check_copy(%{} = copy, dataset, scope, target_slug \\ nil) do
    slug = target_slug || copy["slug"]

    found =
      with {:ok, {ws_id, project_id}} when is_binary(slug) <- scope do
        opts = [workspace_id: ws_id, project_id: project_id]
        Content.get_paper(slug, dataset, Enum.reject(opts, &is_nil(elem(&1, 1))))
      end

    case found do
      %Document{} = paper ->
        with {:ok, _stored, target, _notes} <- push_target(paper, copy, dataset) do
          {:ok,
           copy
           |> Map.drop(["print", "bpmlView"])
           |> Map.put("slug", slug)
           |> Map.put("blocks", target)}
        end

      _none ->
        with {:ok, parsed} <- check_new_copy(copy, slug), do: {:ok, Map.put(parsed, "slug", slug)}
    end
  end

  @doc """
  A push or create answer: `bpmlView`, the fingerprint of its `bpml` (the view
  as saved, which bp keeps for the next push), and `notes`, one line per
  callout whose stored body the push kept (`Bpml.CalloutBody`). No key for
  either when there is nothing to say.
  """
  @spec push_answer(map(), [String.t()]) :: map()
  def push_answer(payload, notes) do
    payload
    |> then(&if(is_binary(&1[:bpml]), do: Map.put(&1, :bpmlView, hash(&1[:bpml])), else: &1))
    |> then(&if(notes == [], do: &1, else: Map.put(&1, :notes, notes)))
  end

  @doc "The HTTP status a push refusal answers: 412 for a changed view, 422 otherwise."
  @spec status(map()) :: :precondition_failed | :unprocessable_entity
  def status(%{code: "precondition_failed"}), do: :precondition_failed
  def status(_refusal), do: :unprocessable_entity

  @doc """
  A batch receipt carries no content. Only extend a read whose fingerprint
  and revision the write wall verified before applying the ops. A batch
  with no fingerprint may preserve unprintable blocks. A BPML view
  requires a printable result. A native block read keeps its own format.
  If the input view changes or the printer crashes during the receipt
  check, the batch commits without a fingerprint and the caller must pull again.
  """
  def batch_check(ref, opts, original) do
    cond do
      # Server-held editor and history views cannot extend a client fingerprint.
      not is_binary(opts[:bpml_view]) -> saved_check(ref, :row_only)
      is_nil(opts[:if_rev]) -> saved_check(ref, :validate_only)
      true -> saved_check(ref, {:batch, original, opts[:bpml_view]})
    end
  end

  @doc """
  The `before_commit` check a write runs inside its transaction, handed the
  row the write saved. It reads that row back by the row's own slug, dataset,
  workspace and project, and prints its view (`print/2`, whose schema is
  resolved from the read row's own workspace and project). Nothing comes from
  the request. The bytes go to the calling process as `{ref, bpml}` (the
  write's answer); a refusal is `{:error, {:view_refused, body}}`, and the
  write rolls back. Sync returns the corresponding bytes to the caller.
  """
  @spec saved_check(reference()) :: (Document.t() -> :ok | {:error, term()})
  def saved_check(ref), do: saved_check(ref, :return_view)

  defp saved_check(ref, mode) when is_reference(ref) do
    fn %Document{} = row ->
      scope =
        Enum.reject(
          [workspace_id: row.workspace_id, project_id: row.project_id],
          &is_nil(elem(&1, 1))
        )

      case Content.get_paper(row.doc_id, row.dataset, scope) do
        %Document{rev: rev} = saved when rev == row.rev ->
          saved_answer(ref, saved, mode)

        %Document{} ->
          {:error, :precondition_failed}

        nil ->
          {:error, {:view_refused, refusal({:error, :not_found})}}
      end
    end
  end

  defp saved_answer(_ref, _saved, :row_only), do: :ok

  defp saved_answer(ref, saved, :return_view), do: answer(ref, print(saved, saved.dataset))

  defp saved_answer(ref, saved, :validate_only) do
    projection = of(saved, saved.dataset, [], :published)

    case view_bytes(saved, projection, :bpml) do
      {:ok, _} -> :ok
      result -> answer(ref, result)
    end
  end

  # A schema or referenced field can change without a paper revision.
  # Recheck the verified input and print the result with ONE resolution of
  # both policies. Drift means a fresh pull, not a failed save. A genuinely
  # unprintable edit under the verified policy still rolls back.
  defp saved_answer(ref, saved, {:batch, original, view}) do
    with schema when not is_nil(schema) <-
           Content.Papers.reader_schema(saved, "paper", saved.dataset),
         visible =
           BoundValues.visible_for_versions(
             [saved, original],
             CallerContext.anonymous(),
             :published
           ),
         project = fn row ->
           of_schema(row, schema, row.dataset, :published, visible: visible)
         end,
         before = project.(original),
         {:ok, mode} <- verified_mode(original, before, view) do
      case {mode, project.(saved), saved.content["blocks"]} do
        # A verified native removal can leave an empty canvas with a private
        # title. Save the removal without issuing a proof no read could get.
        {:blocks, {:error, :semantic_empty}, []} ->
          :ok

        {_, projected, _} ->
          answer(ref, view_bytes(saved, projected, mode))
      end
    else
      _ -> :ok
    end
  end

  defp verified_mode(original, projection, view) do
    if block_view?(original, projection, view) do
      {:ok, :blocks}
    else
      with {:ok, bpml} <- view_bytes(original, projection, :bpml),
           :ok <- WriteWall.same_view(hash(bpml), view) do
        {:ok, :bpml}
      end
    end
  end

  defp answer(_ref, :no_anchor), do: :ok

  defp answer(ref, {:ok, bpml}) do
    send(self(), {ref, bpml})
    :ok
  end

  defp answer(_ref, {:refused, body}), do: {:error, {:view_refused, body}}

  @doc "The saved fingerprint for a verified batch, or nil if the client must pull."
  def checked_hash(ref) do
    with bpml when is_binary(bpml) <- checked(ref), do: hash(bpml)
  end

  @doc "The bytes `saved_check/1` printed for `ref`, or nil without a print."
  @spec checked(reference()) :: String.t() | nil
  def checked(ref) do
    receive do
      {^ref, bpml} -> bpml
    after
      0 -> nil
    end
  end

  @doc """
  The error the pull, a push and a create give when the view cannot be
  built. It names the reason only and quotes nothing stored.
  """
  @spec refusal(t() | {:unprintable, String.t()}) :: map()
  def refusal({:html, _html}),
    do: body("this Paper's source is HTML; it has no blocks to show as BPML", "bpml_unavailable")

  def refusal({:unprintable, why}) do
    "the reader's view of this Paper does not print as BPML (#{why})"
    |> body("bpml_unprintable")
    |> Map.put(:hint, "nothing was written; fetch format=json, and edit it with block ops")
  end

  def refusal({:error, reason}),
    do:
      body(
        @reasons[reason] || "the reader's view of this Paper cannot be built",
        to_string(reason)
      )

  @doc """
  The error the JSON source read gives when the reader source refuses: the
  code `refusal/1` would give, worded for a read rather than a text pull. It
  names the reason only and quotes nothing stored.
  """
  @spec read_refusal(atom()) :: map()
  def read_refusal(reason) when is_atom(reason) do
    %{
      code: to_string(reason),
      message:
        (@reasons[reason] || "the reader's source of this Paper cannot be built") <>
          ", so its blocks cannot be read",
      hint: "nothing was written; this read answers the same until the Paper changes"
    }
  end

  defp body(message, code) do
    %{
      code: code,
      message: message <> ", so it cannot be pulled or pushed as text",
      hint: "nothing was written; bp paper pull answers the same until the Paper changes"
    }
  end

  # The task perspective is independent of which paper row the caller read.
  # All proof-bearing reads and writes use the published task view.
  defp task_scope(paper, perspective) do
    ws_id =
      paper.workspace_id ||
        case Barkpark.Tenancy.get_default_workspace() do
          %{id: id} -> id
          _ -> nil
        end

    [
      workspace_id: ws_id,
      project_id: paper.project_id,
      published_only: perspective == :published
    ]
  end
end
