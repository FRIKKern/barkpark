defmodule BarkparkWeb.Studio.PaneBuilder do
  @moduledoc """
  Pane-tree builder for the multi-pane Studio LiveView.

  Pure data: no socket / no PubSub / no presence. Given a dataset and a
  navigation path, returns a list of pane maps + an optional editor map.
  StudioLive consumes this via a thin wrapper that mirrors the result
  into LV assigns.

  Extracted from `BarkparkWeb.Studio.StudioLive` in Task #11 WI3 — see
  `.doey/research/task11-wi3-IMPL-SPEC.md` section CODE_EXTRACTION_PLAN
  for the full rationale.
  """

  use Gettext, backend: BarkparkWeb.Gettext
  alias Barkpark.{Content, Structure}
  alias Barkpark.Content.Graph
  alias Barkpark.Content.PreviewText
  alias BarkparkWeb.Studio.{ImageRefUrl, StructureCopy}
  alias BarkparkWeb.Studio.StudioLive.Paths

  @doc """
  Build the full pane tree for `dataset` along `nav_path`. Returns
  `{panes, editor}` where `panes` is a list of pane maps and `editor`
  is either `nil` or a map describing the open document editor.

  Every pane map carries the ANATOMY keys (pane anatomy model, spd-s3):

    * `role:` — `:nav` for the root desk pane, `:list` for every drilled
      pane (`:list`, `:document_type_list`, `:plugin_document_list`).
      Content/inspector are NOT panes — the editor renders from its own
      map and never enters this list.
    * `priority:` — `0` on the root, its pane index on intermediates, and
      `:active` on the pane the nav path terminates in (the drilled-to
      leaf — a document list, or a `:list` group opened as the last
      segment). The responsive desk protects `:active` first when space
      starves.

  Both are DERIVED display metadata: never stored on `Structure.Node`,
  never serialized on the `/v1/structure` wire (the Go TUI drops unknown
  subtrees; the wire contract is pinned by structure_controller_test).

  Optional `opts`:

    * `:desk` — name of the active desk-group filter on a
      `:document_type_list` pane (read from `?desk=…` URL param by
      StudioLive). Looked up in the schema's `desk_groups` array. If
      the schema declares none (or the named group is absent), the
      pane renders unfiltered — back-compat with v1 schemas.

    * `:scope` — the tenancy `[workspace_id: …, project_id: …]` keyword
      (from `BarkparkWeb.ScopeHelpers.scope_opts(socket)`) threaded into
      EVERY document read so the desk shows ONLY the active
      workspace/project's content. Empty `[]` is nil-safe — the
      `Barkpark.Content` query path no-ops on an absent scope, so the desk
      keeps its pre-tenancy shape on an unscoped mount.

    * `:scope_prefix` — the `/w/:ws/p/:proj` URL prefix (or `""` on a flat
      surface). Threaded into `list_items/2` so plugin `:plugin_link` hrefs
      are canonicalised to the `/d/` shape at SOURCE (via
      `Paths.plugin_link_href/2`), instead of being rewritten later at
      render time. Absent → `""` → the legacy flat hrefs, unchanged.
  """
  @spec build(String.t(), [String.t()]) :: {[map()], map() | nil}
  def build(dataset, nav_path), do: build(dataset, nav_path, [])

  @spec build(String.t(), [String.t()], keyword()) :: {[map()], map() | nil}
  def build(dataset, nav_path, opts) do
    # The DISPLAYED desk is the default-gated tree (charter Decisions 1/3): a
    # disabled plugin's tree and top-menu Media are absent, so panes[0] tells
    # the enablement truth. `gated` renders the root pane in EVERY case.
    # `:gated`: the desk's own build of this tree (`Desk.EditorBuild`).
    gated =
      opts[:gated] || dataset |> Structure.build(desk_opts(opts)) |> StructureCopy.localize()

    # Resolution walks gated-first. A raw nav_path whose head no longer sits at
    # the gated root (a stale pre-tiering deep link — e.g. the router's legacy
    # `/studio/:ds/book/:id` → ["book", id], now nested under the Plugins node)
    # is normalized to the node's nested ancestor path so the walk drills the
    # Plugins/…Rest column and reveals it (URL unchanged). A type absent from
    # the gated display entirely (top-menu mediaAsset, a disabled plugin's
    # bookmark) falls back to the ungated `gating: :none` tree so its panes /
    # editor still open — the #1851 never-unreachable guarantee.
    {tree, segments} = resolve(nav_path, gated, dataset, opts)

    # DEAD-HEAD ALIAS (Gyldendal friction 67, E3.5). A deep link minted while
    # the DEFAULT desk was showing carries the display group's id as its head —
    # `/studio/content-types/publication/<id>` — and the row path of a DECLARED
    # desk carries the declared section's id instead. Once a `deskStructure`
    # document is published the old head names nothing anywhere, `resolve/4`
    # hands the raw path back untouched, the walk finds no child for it, and
    # the shell renders «This desk has no section named content-types» for a
    # document that is one click away. When the head is dead but the tail is
    # `<type>/<id>` for a type the desk lists, the link means the same thing
    # `/studio/<type>/<id>` means (PR 16122): drop the head and normalize the
    # tail to that type's node path. `aliased?` lets the LiveView rewrite the
    # URL to the canonical path so the address bar stops lying.
    {tree, segments, aliased?} = alias_dead_head(nav_path, tree, segments, gated)

    {panes, editor} = walk_and_stamp(segments, gated, tree, dataset, opts)

    # LAST-CHANCE NORMALIZATION (#35a, S9 crit 1a). `resolve/4` hands the walk
    # the RAW nav_path whenever the head names ANY root item — and
    # `root_has_segment?/2` matches a `:list` group by its declared `id`, not
    # only a type list by its `type_name`. A declared desk (`deskStructure`)
    # whose root holds a group node whose id happens to equal a type name
    # therefore short-circuits the normalization for that type: the walk drills
    # the GROUP, finds no child for the document tail and opens nothing, while
    # the identical URL on a desk without that collision opens the document.
    # Same URL, two meanings — exactly the #35a complaint, reached by desk-node
    # id instead of by desk depth.
    #
    # Retry ONCE against the normalized path, and only when the first walk
    # opened NO editor: a URL that resolves today is never re-routed, so the
    # shadowing group keeps its own address (`/studio/publication` still opens
    # the group) and only the path that opened nothing is rescued. This is the
    # #1851 never-unreachable guarantee applied to a declared desk.
    #
    # "Opened no editor" is not the same as "missed": a walk that consumed
    # every segment — a filtered list such as `/studio/post/post-archived`, or
    # a document list whose last segment names a missing document — reached
    # what the URL asked for. Re-routing those turned the Archived list into
    # the All list plus "No post with the id post-archived"
    # (task-977dfff0a259eda1), so only a walk that stopped short is retried.
    {panes, editor} =
      case {editor, retry_segments(nav_path, segments, tree)} do
        {nil, retry} when is_list(retry) ->
          if walk_consumed?(panes, segments),
            do: {panes, editor},
            else: walk_and_stamp(retry, gated, tree, dataset, opts)

        _ ->
          {panes, editor}
      end

    # Only an ALIASED walk that actually opened a document earns a canonical
    # path: every other normalization keeps the URL it was given (the
    # demoted-type and shadowed-group rescues above are deliberate no-rewrites).
    editor =
      if aliased? and is_map(editor),
        do: Map.put(editor, :canonical_path, segments),
        else: editor

    {panes, editor}
  end

  # Did the walk reach the end of `segments`? Either every segment opened a
  # pane (the root pane plus one per segment — the last one a list), or the
  # last pane is a document list whose selection is the final segment (a
  # document id, found or not). A walk that stopped on a group whose children
  # do not include the next segment is the only miss the retry may rescue.
  defp walk_consumed?(panes, segments) do
    last = List.last(panes)

    length(panes) == length(segments) + 1 or
      (is_map(last) and Map.get(last, :type_name) != nil and
         Map.get(last, :selected) == List.last(segments))
  end

  # `{tree, segments, aliased?}` — see the DEAD-HEAD ALIAS note in `build/3`.
  # The head is dead when `resolve/4` returned the raw path (no root item, no
  # node anywhere in the tree it chose) — reserved heads and single-segment
  # paths are never aliased. The alias resolves the tail's TYPE the way
  # `resolve/4` resolves a head: the gated desk first, then the tree resolve
  # chose (the ungated fallback), a singleton by type name with the id dropped.
  defp alias_dead_head([head, type | rest] = nav_path, tree, segments, gated)
       when segments == nav_path and head not in ["graph", "open"] do
    if root_has_segment?(tree, head) or find_type_node(tree.items || [], head, []) != nil do
      {tree, segments, false}
    else
      case find_type_node(gated.items || [], type, []) ||
             find_type_node(tree.items || [], type, []) do
        {node_path, %{type: :document}} -> {gated_or(tree, gated, node_path), node_path, true}
        {node_path, _node} -> {gated_or(tree, gated, node_path), node_path ++ rest, true}
        nil -> {tree, segments, false}
      end
    end
  end

  defp alias_dead_head(_nav_path, tree, segments, _gated), do: {tree, segments, false}

  # Walk the gated desk when it lists the aliased type (the common case);
  # otherwise the tree `resolve/4` already chose.
  defp gated_or(tree, gated, [root_id | _]),
    do: if(root_has_segment?(gated, root_id), do: gated, else: tree)

  defp gated_or(tree, _gated, _), do: tree

  # Walk `segments` against `tree` and stamp every pane with its own address.
  #
  # Every pane carries the NORMALIZED segments that address it (`:path`), so a
  # row click in pane `i` can build `pane.path ++ [id]` instead of slicing the
  # raw URL by the pane's rendered index. The two diverge exactly when
  # `resolve/4` normalized a demoted type into its group: the pane stack is
  # then one longer than the URL, and `Enum.take(nav_path, i) ++ [id]` kept
  # the OLD doc id and appended the new one (Gyldendal field report #35b:
  # `/studio/publication/pub-a` → click → `/studio/publication/pub-a/pub-b`).
  # Pane `i` is addressed by the first `i` segments: the root pane by none,
  # the pane opened by consuming segment 0 by one, and so on.
  defp walk_and_stamp(segments, gated, tree, dataset, opts) do
    root_pane = %{
      title: gated.title,
      role: :nav,
      priority: 0,
      items: list_items(gated, scope_prefix(opts)),
      selected: Enum.at(segments, 0)
    }

    {panes, editor} = walk_path(segments, 0, tree, [root_pane], nil, dataset, opts)

    panes =
      panes
      |> Enum.with_index()
      |> Enum.map(fn {pane, i} -> Map.put(pane, :path, Enum.take(segments, i)) end)

    {panes, editor}
  end

  # The normalized path to retry a MISSED walk with, or nil when there is none
  # (no tail to open, no node listing the head's type, or the normalization
  # lands on the segments already walked). Mirrors `resolve/4`'s own two
  # normalization clauses: a singleton resolves by type name and drops the stale
  # doc-id tail, a type list keeps it.
  defp retry_segments([head | tail], segments, tree) when tail != [] do
    case find_type_node(tree.items || [], head, []) do
      {node_path, %{type: :document}} -> unless_same(node_path, segments)
      {node_path, _node} -> unless_same(node_path ++ tail, segments)
      nil -> nil
    end
  end

  defp retry_segments(_nav_path, _segments, _tree), do: nil

  defp unless_same(candidate, segments), do: if(candidate == segments, do: nil, else: candidate)

  # Pick the tree to walk and the (possibly normalized) segments to walk it
  # with. Returns `{tree, segments}` — `tree` is the gated desk unless a type
  # absent from it forces the ungated fallback; `segments` is the raw nav_path
  # unless a demoted-but-present type is normalized to its nested ancestor path.
  @spec resolve([String.t()], map(), String.t(), keyword()) :: {map(), [String.t()]}
  defp resolve([], gated, _dataset, _opts), do: {gated, []}

  # RESERVED heads — `walk_path` resolves these WITHOUT any structure lookup
  # (per-doc graph blast-radius; direct type+id open from backlinks). They must
  # never be normalized or diverted to the ungated tree.
  defp resolve(["graph" | _] = nav_path, gated, _dataset, _opts), do: {gated, nav_path}
  defp resolve(["open" | _] = nav_path, gated, _dataset, _opts), do: {gated, nav_path}

  defp resolve([head | tail] = nav_path, gated, dataset, opts) do
    cond do
      root_has_segment?(gated, head) ->
        # Head still names a gated root item — walk the gated tree as-is.
        {gated, nav_path}

      true ->
        case find_type_node(gated.items || [], head, []) do
          # Demoted-but-present: the type lives deeper in the gated tree
          # (under Plugins / …Rest). Normalize to its nested ancestor path.
          {node_path, %{type: :document}} ->
            # Singletons resolve by type name — the stale doc-id tail is dropped.
            {gated, node_path}

          {node_path, _node} ->
            {gated, node_path ++ tail}

          # Absent from the gated display — resolve against the ungated tree so
          # the panes / editor still open (top-menu Media, a disabled plugin).
          #
          # The ungated tree needs the SAME normalization the gated one just
          # got, and for the same reason. Handing back the RAW `nav_path` only
          # works when `head` names a ROOT item of that tree; a type that
          # `Barkpark.Structure` nests under a group node is still unreachable,
          # because `walk_path/7` looks for `head` among the root's children,
          # finds nothing, and drops the editor to nil.
          #
          # `mediaAsset` is exactly that case, and it is the whole reason an
          # editor cannot write alt text (S9 crit 3, task-6d80c6cc7d97b1d1).
          # `build_media_group/2` nests it under the `media-desk` node, so
          # `/studio/mediaAsset/<id>` — the canonical deep link into an asset's
          # metadata — rendered the "Studio could not open this document" card
          # for EVERY asset. The `altText` field is on the schema and the
          # `localizedText` input already exists; the walk simply never reached
          # the form. This restores the #1851 never-unreachable guarantee for
          # the one type that only lives off the top menu.
          nil ->
            ungated =
              dataset
              |> Structure.build([gating: :none] ++ desk_opts(opts))
              |> StructureCopy.localize()

            cond do
              root_has_segment?(ungated, head) ->
                {ungated, nav_path}

              true ->
                case find_type_node(ungated.items || [], head, []) do
                  {node_path, %{type: :document}} -> {ungated, node_path}
                  {node_path, _node} -> {ungated, node_path ++ tail}
                  nil -> {ungated, nav_path}
                end
            end
        end
    end
  end

  # True when `seg` names a direct child of the (gated) root — by node id or by
  # the document type it lists. Mirrors `walk_path/7`'s `[id | rest]` match so
  # "still resolves at the root" means exactly "the walk would find it there".
  defp root_has_segment?(node, seg) do
    Enum.any?(node.items || [], fn n -> n.id == seg || n.type_name == seg end)
  end

  @doc """
  Recursively walk `path` against `current_node`'s children, building a
  pane at each depth. Mirrors the TUI's `rebuildPanes()` loop. Returns
  `{panes, editor_or_nil}`.
  """
  @spec walk_path([String.t()], non_neg_integer(), map(), [map()], map() | nil, String.t()) ::
          {[map()], map() | nil}
  def walk_path(path, depth, current, panes, editor, dataset),
    do: walk_path(path, depth, current, panes, editor, dataset, [])

  @spec walk_path(
          [String.t()],
          non_neg_integer(),
          map(),
          [map()],
          map() | nil,
          String.t(),
          keyword()
        ) :: {[map()], map() | nil}
  def walk_path([], _depth, _current, panes, editor, _dataset, _opts), do: {panes, editor}

  # RESERVED literal `"graph"` segment — the per-doc blast-radius action (Goal
  # ges/graph-edge-seam, FIX 2). The graph pane roots on ANY content doc, so it
  # is NOT a schema/structure node: a `graph/<doc_id>` nav path opens the
  # Canvas2D `view: :graph` editor for `<doc_id>` regardless of its type. This
  # clause runs BEFORE the structure `Enum.find` below — which would otherwise
  # return nil (no node has `type_name == "graph"`) and drop the pane to nil,
  # leaving the whole GraphView half of Phase 5 unreachable. The 'View blast
  # radius' affordance on the document editor push_patches to this path.
  def walk_path(["graph" | rest], _depth, _current, panes, _editor, dataset, opts) do
    editor =
      case rest do
        [doc_id | _] ->
          case resolve_graph_doc(doc_id, dataset, scope(opts)) do
            nil ->
              nil

            doc ->
              %{
                view: :graph,
                doc: doc,
                schema: nil,
                type: graph_doc_type(doc),
                is_draft: Content.draft?(doc.doc_id),
                has_published: not Content.draft?(doc.doc_id),
                form: %{},
                graph: graph_payload(doc, dataset, scope(opts))
              }
          end

        _ ->
          nil
      end

    {panes, editor}
  end

  # RESERVED literal "open" segment — direct doc-open by [type, doc_id], used by
  # the Studio backlinks panel to jump to a referencer that may live OUTSIDE the
  # currently-navigated structure subtree. Like "graph", it runs BEFORE the
  # structure Enum.find below (no node has type_name == "open"), resolves the doc
  # by id+type with NO structure lookup, and emits the same editor map a desk
  # row-click would. rebuild_panes then dispatches on editor[:view].
  def walk_path(["open", type, id | _], _depth, _current, panes, _editor, dataset, opts) do
    editor =
      if Content.blocks_type?(type) do
        # Same draft-first fix as `build_editor`'s blocks branch (spd-w17 D220).
        # A backlink to a never-published paper is the SAME silent blank screen,
        # reached by a different door — fixing only one leaves the other.
        case Content.fetch_doc_with_draft(type, id, dataset, scope(opts)) do
          {nil, _is_draft, _has_pub} ->
            nil

          {paper_doc, is_draft, has_pub} ->
            %{
              view: :paper,
              doc: paper_doc,
              schema: nil,
              type: type,
              is_draft: is_draft,
              has_published: has_pub,
              form: %{}
            }
        end
      else
        case Content.fetch_doc_with_draft(type, id, dataset, scope(opts)) do
          {doc, is_draft, has_pub} when not is_nil(doc) ->
            schema =
              case Content.resolve_schema(type, dataset, scope(opts)) do
                {:ok, s} -> s
                _ -> nil
              end

            %{
              doc: doc,
              schema: schema,
              type: type,
              is_draft: is_draft,
              has_published: has_pub,
              form: (schema && Content.doc_to_form(doc, schema)) || %{}
            }

          _ ->
            nil
        end
      end

    {panes, editor}
  end

  def walk_path([id | rest], depth, current, panes, _editor, dataset, opts) do
    found =
      Enum.find(current.items, fn node ->
        node.id == id || node.type_name == id
      end)

    case found do
      nil ->
        {panes, nil}

      %{type: :list} = node ->
        node = node |> Structure.expand(dataset, scope(opts)) |> StructureCopy.localize()

        list_pane = %{
          # A declared `paneTitle` names the opened pane (task-a3e829ace0b184ea).
          title: Map.get(node, :pane_title) || node.title,
          role: :list,
          priority: if(rest == [], do: :active, else: depth + 1),
          items: list_items(node, scope_prefix(opts)),
          # A declared desk item that could not be built opens as an empty
          # list stating why (task-d99d878b061b435a).
          filter_error: Map.get(node, :error),
          selected: Enum.at(rest, 0)
        }

        walk_path(rest, depth + 1, node, panes ++ [list_pane], nil, dataset, opts)

      # Plugin-contributed pre-filtered document list. Same rendering as
      # `:document_type_list` but the filter map is carried verbatim on
      # `node.filter` (a map, not a "field=value" string) so PaneBuilder
      # bypasses `Structure.parse_filter/1`.
      %{type: :plugin_document_list, type_name: type_name} = node ->
        schema =
          case Content.resolve_schema(type_name, dataset, scope(opts)) do
            {:ok, s} -> s
            _ -> nil
          end

        plugin_filter = if is_map(node.filter), do: node.filter, else: %{}
        list_opts = [filter_map: plugin_filter] ++ list_scope(opts)

        {docs, has_more, filter_error} =
          list_page_for(rest, type_name, dataset, list_opts, opts, schema)

        doc_pane = %{
          title: node.title || (schema && schema.title) || type_name,
          icon: node.icon || (schema && schema.icon),
          type_name: type_name,
          type_title: schema && schema.title,
          author_creatable: author_creatable?(schema),
          role: :list,
          priority: :active,
          desk_groups: [],
          active_desk: nil,
          filter_error: filter_error,
          has_more: has_more,
          items: doc_items(docs, schema, dataset, opts),
          selected: Enum.at(rest, 0)
        }

        editor = build_editor(type_name, schema, rest, dataset, opts, nil)

        {panes ++ [doc_pane], editor}

      # Plugin-contributed link row — terminal node, no pane to add.
      # Returning the unchanged pane stack keeps the parent list pane visible
      # with this link as its selection.
      #
      # This comment used to say "the LV inspects `nav_path` and turns this
      # into outbound navigation via `push_navigate`". It does not, and never
      # did: no arm of StudioLive reads `nav_path` for a `:plugin_link`, the
      # rows are plain `<a href>` anchors the BROWSER follows, and mounting
      # such a path directly issues no redirect at all
      # (`studio_plugin_link_empty_state_test.exs` drives `assert_redirect/2`
      # to "but got none"). So the render this branch produces is not an
      # intermediate frame that a navigate is about to replace — it is the
      # page, for as long as the URL stands. That is why
      # `Shared.empty_editor_state/2` must suppress the unresolved-document
      # notice for this shape rather than tolerate it as a one-frame flash
      # (task-554a33ca42c0c45a).
      %{type: :plugin_link} ->
        {panes, nil}

      %{type: :document_type_list, type_name: type_name} = node ->
        schema =
          case Content.resolve_schema(type_name, dataset, scope(opts)) do
            {:ok, s} -> s
            _ -> nil
          end

        # A content plugin's desk filters read in the Studio language
        # (PluginSchemaCopy); names and filters are data and stay.
        desk_groups =
          schema_desk_groups(schema && BarkparkWeb.Studio.PluginSchemaCopy.localize(schema))

        active_desk = Keyword.get(opts, :desk)
        active_group = find_desk_group(desk_groups, active_desk)

        list_opts = list_scope(opts)

        list_opts =
          if node.filter,
            do: list_opts ++ [filter_map: Structure.parse_filter(node.filter)],
            else: list_opts

        list_opts =
          if active_group,
            do:
              Keyword.update(
                list_opts,
                :filter_map,
                desk_filter_map(active_group),
                &Map.merge(&1, desk_filter_map(active_group))
              ),
            else: list_opts

        # Gyldendal parity E3.1 — the declared sort: a desk group's own
        # `orderings` win, else the schema's `desk.orderings` (Sanity's
        # `orderings`, first entry = default). Absent → today's order.
        # task-fa57815041bead3d — a sort the author picked in the list's sort
        # menu (one of `desk.sortOrderings`) wins over that default for this
        # list only; an order picked in the desk's list menu (`:list_orders`) wins over both.
        sort_options = sort_options(schema)

        active_sort =
          find_sort(sort_options, opts |> Keyword.get(:list_sorts, %{}) |> Map.get(type_name))

        list_opts =
          case opts[:list_orders][type_name] || active_sort ||
                 desk_order(active_group, schema, Map.get(node, :orderings)) do
            %{order: order} -> Keyword.put(list_opts, :order, order)
            [] -> list_opts
            order -> Keyword.put(list_opts, :order, order)
          end

        {docs, has_more, filter_error} =
          list_page_for(rest, type_name, dataset, list_opts, opts, schema)

        doc_pane = %{
          title:
            Map.get(node, :pane_title) || node.title || (schema && schema.title) || type_name,
          icon: node.icon || (schema && schema.icon),
          type_name: type_name,
          type_title: schema && schema.title,
          author_creatable: author_creatable?(schema),
          # The fields this list's "+" presets (task-dc9b751450c2c2c4).
          initial_values: Map.get(node, :initial_values),
          role: :list,
          priority: :active,
          desk_groups: desk_groups,
          active_desk: active_group && Map.get(active_group, "name"),
          sort_options: Enum.map(sort_options, &Map.take(&1, [:name, :title])),
          active_sort: active_sort && active_sort.name,
          filter_error: filter_error,
          has_more: has_more,
          items: doc_items(docs, schema, dataset, opts),
          selected: Enum.at(rest, 0)
        }

        # Gyldendal parity E3.3 — a tree root: the next segment names a row
        # to DRILL, not a document to open (see `walk_tree/8`).
        case Map.get(node, :tree) do
          %{"parent" => parent} when is_binary(parent) and rest != [] ->
            walk_tree(
              rest,
              1,
              panes ++ [doc_pane],
              type_name,
              schema,
              parent,
              node,
              dataset,
              opts
            )

          _ ->
            editor =
              type_name
              |> build_editor(schema, rest, dataset, opts, active_group)
              |> with_node_views(node)

            {panes ++ [doc_pane], editor}
        end

      %{type: :document, type_name: type_name} = node ->
        schema =
          case Content.resolve_schema(type_name, dataset, scope(opts)) do
            {:ok, s} -> s
            _ -> nil
          end

        if schema do
          # Gyldendal parity E3.2 — a declared singleton pins its own document
          # id; the legacy desk's singletons keep id == type name.
          doc_id = Map.get(node, :doc_id) || type_name

          {doc, is_draft, has_pub} =
            Content.fetch_doc_with_draft(type_name, doc_id, dataset, scope(opts))

          editor =
            if doc do
              %{
                doc: doc,
                schema: schema,
                type: type_name,
                is_draft: is_draft,
                has_published: has_pub,
                form: Content.doc_to_form(doc, schema)
              }
            end

          {panes, editor}
        else
          {panes, nil}
        end

      _ ->
        {panes, nil}
    end
  end

  # ── Gyldendal parity E3.3 — the hierarchy walk ─────────────────────────────
  #
  # Sanity's `buildCategoryTree`: opening a row of a tree list yields a pane
  # with THAT document on top (openable), a divider carrying the child count
  # and the level, then its children — each drillable the same way. Row ids
  # are PUBLISHED ids and the children are read under the `:drafts`
  # perspective, so a child with unpublished edits renders once (the
  # published/draft pair collapses at SQL level). The pane's own address is
  # stamped by `walk_and_stamp/5` like every other pane, so a row click
  # appends the row id: clicking the parent row on top (`[…, id, id]`) opens
  # the editor; clicking a child (`[…, id, child]`) drills one level deeper.
  # A segment that is neither still opens as a document (a re-parented deep
  # link) — the #1851 never-unreachable guarantee.
  # One tree level: the children of `pub_id`, narrowed by the tree's own filter
  # when it declares one (task-e9f14aeb3ed09953), as the root is.
  defp tree_level_filter(node, parent, pub_id) do
    tree = Map.get(node, :tree) || %{}

    own =
      case tree do
        %{"filter" => %{} = own} -> own
        _ -> %{}
      end

    # A parent held in an array of references (task-c603a1eb83c4fc01).
    op = if tree["op"] == "has", do: "has", else: "eq"
    Map.merge(own, %{parent => %{op => pub_id}})
  end

  defp walk_tree([id | rest], level, panes, type_name, schema, parent, node, dataset, opts) do
    pub_id = Content.published_id(id)

    case Content.fetch_doc_with_draft(type_name, pub_id, dataset, scope(opts)) do
      {nil, _, _} ->
        {panes, nil}

      {doc, _is_draft, _has_pub} ->
        list_opts = [filter_map: tree_level_filter(node, parent, pub_id)] ++ list_scope(opts)

        list_opts =
          case desk_order(nil, schema, Map.get(node, :orderings)) do
            [] -> list_opts
            order -> Keyword.put(list_opts, :order, order)
          end

        {children, filter_error} = list_documents_preflighted(type_name, dataset, list_opts)

        divider = %{
          type: :divider,
          id: "#{pub_id}-children",
          label:
            if(children == [],
              do: "Ingen underkategorier",
              else: "Underkategorier (#{length(children)}) — Nivå #{level}"
            )
        }

        pane = %{
          title: doc.title || (schema && schema.title) || type_name,
          icon: node.icon || (schema && schema.icon),
          type_name: type_name,
          role: :list,
          priority: :active,
          desk_groups: [],
          active_desk: nil,
          filter_error: filter_error,
          tree_level: level,
          items:
            doc_items([doc] ++ children, schema, dataset, opts) |> List.insert_at(1, divider),
          selected: rest |> Enum.at(0) |> then(&(&1 && Content.published_id(&1)))
        }

        child_ids = MapSet.new(children, &Content.published_id(&1.doc_id))

        case rest do
          [] ->
            {panes ++ [pane], nil}

          [next | _] = rest ->
            next_pub = Content.published_id(next)

            if next_pub != pub_id and MapSet.member?(child_ids, next_pub) do
              walk_tree(
                rest,
                level + 1,
                panes ++ [pane],
                type_name,
                schema,
                parent,
                node,
                dataset,
                opts
              )
            else
              editor =
                type_name
                |> build_editor(schema, rest, dataset, opts, nil)
                |> with_node_views(node)

              {panes ++ [pane], editor}
            end
        end
    end
  end

  # ── Editor dispatch ────────────────────────────────────────────────────────
  #
  # ONE dispatch table shared by BOTH document-list branches
  # (`:document_type_list` and `:plugin_document_list`), so a
  # plugin-contributed list over a special type opens the same editor a host
  # desk row does:
  #
  #   * papers open LIVE inside the Studio editor pane (a streaming block
  #     view, `view: :paper`) — NOT the field form and NOT a link out to
  #     `/papers/:slug`;
  #   * sheets open the collaborative grid (`view: :sheet`, Sheets M2);
  #   * `graph` docs open the blast-radius Canvas2D pane (`view: :graph`,
  #     Goal ges/graph-edge-seam Phase 5) with the traversed node/edge
  #     payload via Content.Graph.traverse/2;
  #   * a mediaAsset list with NO doc selected opens the asset explorer
  #     (`view: :media_explorer`), kind-filtered by the active desk chip;
  #   * everything else resolves draft-first into the field-form editor.
  #
  # Returns the editor map or nil (no doc selected / doc not found).
  # A document opened from a declared list that names `views` carries them, and
  # the editor shows those tabs instead of the schema's `desk.views`
  # (task-ea2e544fec8ee6db). A list that names none leaves the editor as is.
  defp with_node_views(%{} = editor, %{views: views}) when is_list(views),
    do: Map.put(editor, :views, views)

  defp with_node_views(editor, _node), do: editor

  defp build_editor(type_name, schema, rest, dataset, opts, active_group) do
    scope_kw = scope(opts)

    cond do
      type_name == "mediaAsset" and rest == [] ->
        %{
          view: :media_explorer,
          type: type_name,
          schema: schema,
          kind_filter: desk_kind_filter(active_group)
        }

      # Blocks-doc whitelist (`Content.blocks_type?/1` — `["paper", "session"]`,
      # session-handoff Task 3): a session opens in the SAME paper pane by
      # design (`view: :paper`), fetched by its actual type rather than the
      # hardcoded "paper" equality this replaced. "sheet"/"graph" are fixed
      # plugin schema names with no accessor.
      Content.blocks_type?(type_name) ->
        case rest do
          [slug | _] ->
            # DRAFT-FIRST, like every other editor branch. `create_document`
            # ALWAYS writes `drafts.<id>` (writer.ex) and the desk navigates to
            # the PUBLISHED id, so a published-only lookup here resolved to
            # nothing for every never-published paper — a brand-new one most of
            # all. That is the owner's blank screen (spd-w17): a doc was
            # created, the URL moved, and the pane still read "Select a document
            # to edit". The flags were hardcoded `false`, so a draft paper that
            # did open claimed to be published; thread the real ones.
            case Content.fetch_doc_with_draft(type_name, slug, dataset, scope_kw) do
              {nil, _is_draft, _has_pub} ->
                nil

              {paper_doc, is_draft, has_pub} ->
                %{
                  view: :paper,
                  doc: paper_doc,
                  schema: schema,
                  type: type_name,
                  is_draft: is_draft,
                  has_published: has_pub,
                  form: %{}
                }
            end

          _ ->
            nil
        end

      type_name == "graph" ->
        case rest do
          [doc_id | _] ->
            {doc, is_draft, has_pub} =
              Content.fetch_doc_with_draft(type_name, doc_id, dataset, scope_kw)

            if doc do
              %{
                view: :graph,
                doc: doc,
                schema: schema,
                type: type_name,
                is_draft: is_draft,
                has_published: has_pub,
                form: %{},
                graph: graph_payload(doc, dataset, scope_kw)
              }
            end

          _ ->
            nil
        end

      type_name == "sheet" ->
        case rest do
          [doc_id | _] ->
            {doc, is_draft, has_pub} =
              Content.fetch_doc_with_draft(type_name, doc_id, dataset, scope_kw)

            if doc do
              %{
                view: :sheet,
                doc: doc,
                schema: schema,
                type: type_name,
                is_draft: is_draft,
                has_published: has_pub,
                form: %{}
              }
            end

          _ ->
            nil
        end

      true ->
        case rest do
          [doc_id | _] ->
            # `:kept_docs` (`Desk.HoverRead`): the desk read it at the hover.
            {doc, is_draft, has_pub} =
              opts[:kept_docs][{type_name, doc_id}] ||
                Content.fetch_doc_with_draft(type_name, doc_id, dataset, scope_kw)

            if doc && schema do
              %{
                doc: doc,
                schema: schema,
                type: type_name,
                is_draft: is_draft,
                has_published: has_pub,
                form: Content.doc_to_form(doc, schema)
              }
            end

          _ ->
            nil
        end
    end
  end

  # Build the blast-radius graph payload for the GraphView pane. Roots on the
  # doc's `documents.id` UUID and walks the materialised `content_edges` table
  # (Phase 4 BFS), direction `:both` so the pane shows both what this doc
  # references AND what references it (the blast radius). Returns the
  # `%{nodes, edges}` slice the GraphView LiveComponent encodes. nil-safe on a
  # doc without an `:id` (degrades to an empty graph rather than crashing the
  # whole pane tree).
  defp graph_payload(%{id: id} = _doc, dataset, scope_kw) when is_binary(id) do
    result =
      Graph.traverse(id, [dataset: dataset, direction: :both, depth: 2] ++ scope_kw)

    # Thread `root` through — the renderer pins it dead-center as the
    # gravitational sun and bands dependents into BFS blast-rings. Dropping it
    # would silently re-center the graph on an arbitrary serialization-order
    # node. Fall back to the queried id (a real node id) when traverse omits it.
    # Thread the CORPUS truncation through. `Graph.traverse/2` reads the drafts
    # corpus behind a document ceiling; over it the graph is PARTIAL and its
    # unread targets render as phantom/dangling edges. Dropping the field here
    # would let the Studio pane present that truncation as phantom references.
    #
    # `corpus_truncation` (nil | %{truncated: true, limit: _, read: _}) is the
    # ONLY field that means the corpus specifically — the sibling `truncated`
    # boolean is also true for BFS node-budget/fan-out/depth clamps, and
    # `truncation_reason` lets a BFS bound win the tie and mask a real corpus
    # cap. Carried verbatim; GraphView.corpus_truncation/1 does the validating.
    %{
      nodes: result.nodes,
      edges: result.edges,
      root: result.root || id,
      corpus_truncation: Map.get(result, :corpus_truncation)
    }
  end

  defp graph_payload(_doc, _dataset, _scope_kw),
    do: %{nodes: [], edges: [], corpus_truncation: nil}

  # Resolve a doc_id to its `%Document{}` WITHOUT knowing its schema type — the
  # blast-radius pane roots on ANY content doc, so type-agnostic resolution is
  # the point (FIX 2). Published row preferred over its `drafts.` twin
  # (publish-stable, mirroring resolve_doc_pk/3). Scoped to the caller's tenant
  # via `Content.Graph` is not reused here (it traverses, not resolves), so we
  # read the keyed row through the tenant-aware `Content.list_documents`-style
  # scope. Returns nil when nothing in scope matches.
  # Delegates to the canonical Content.Graph.resolve_doc/3 (published-preferred,
  # tenancy-scoped slug→Document) instead of re-building the same Ecto query in
  # the web layer — collapses the resolve_pk/resolve_graph_doc duplication AND
  # removes a raw-Ecto layering violation from PaneBuilder. nil id → nil.
  defp resolve_graph_doc(doc_id, dataset, scope_kw),
    do: Graph.resolve_doc(doc_id, dataset, scope_kw)

  # The open doc's schema type — surfaced on the editor map so StudioLive's
  # toolbar can label/route correctly. A %Document{} carries it as :type.
  defp graph_doc_type(%{type: t}) when is_binary(t), do: t
  defp graph_doc_type(_), do: nil

  # Pull the tenancy scope keyword threaded in via `build(.., scope: scope_opts)`.
  # Returns the `[workspace_id: …, project_id: …]` list (or `[]` when no scope
  # was threaded), ready to append onto a Content read's opts. Nil-safe: the
  # Content query path no-ops on an empty/absent scope.
  # The Studio builds the desk for every URL, so it defers what only an open
  # pane shows: a `groupBy` node's children (task-cca3c6d48e57097e).
  defp desk_opts(opts), do: [defer_group_by: true] ++ scope(opts)

  defp scope(opts) do
    case Keyword.get(opts, :scope) do
      kw when is_list(kw) -> kw
      _ -> []
    end
  end

  defp list_scope(opts), do: [perspective: opts[:perspective] || :drafts] ++ scope(opts)

  # The `/w/:ws/p/:proj` URL prefix threaded from `rebuild_panes` (or `""` on
  # a flat surface). Feeds `list_items/2`'s plugin-link canonicalisation.
  defp scope_prefix(opts) do
    case Keyword.get(opts, :scope_prefix) do
      prefix when is_binary(prefix) -> prefix
      _ -> ""
    end
  end

  # ── doc-row items: list_preview → preview manifest ──────────────────────────
  #
  # Shared row builder for BOTH document-list branches
  # (`:document_type_list` and `:plugin_document_list`). Two row sources
  # (Preview Contract D17); a DECLARED `list_preview` always wins:
  #
  #   1. list_preview for FIELDFUL docs. task/ticket never enter
  #      Projection.project (no blocks → no manifest, writer.ex:576-594);
  #      they keep the schema-declared `list_preview` — `%{"badge" => <spec>,
  #      "meta" => <spec>}`, each spec a content-field name string or
  #      `%{"field" => f, "prefix" => p}` — surfaced as `:badge`/`:meta`.
  #      The declared spec wins even if such a doc somehow gained a manifest,
  #      so fieldful rows can never regress to the sparse OG description
  #      (mirrors the Go TUI's `rowMeta`, per-key).
  #   2. Manifest for BLOCK docs. A paper/sheet/form write stamps an OG-shaped
  #      manifest at `content["preview"]` (Projection.project/4). When no meta
  #      spec is declared, the row's `:meta` is the manifest description — a
  #      one-line summary the row never had. `:badge` stays declaration-only
  #      (the sparse share manifest carries no badge vocabulary).
  #
  # No manifest AND no declaration → both keys `nil`, the row renders exactly
  # as before (post/page back-compat lock). Generic by construction: PaneBuilder
  # never branches on the document type; the declaration/manifest is the switch.

  @doc """
  The desk list's rows for documents read elsewhere: a document view's related
  list (`desk.views`) renders its rows with the same title, preview lines and
  media as a desk list pane. `scope` is the read's tenancy keyword list.
  """
  def view_rows(docs, schema, dataset, scope) when is_list(scope),
    do: doc_items(docs, schema, dataset, scope: scope)

  defp schema_icon(%{icon: icon}), do: icon
  defp schema_icon(_), do: nil

  # A row's media pick: an image URL, or an icon that replaces the type's icon
  # when this Studio can draw it.
  defp row_media({:url, url}, type_icon), do: {url, type_icon}

  defp row_media({:icon, name}, type_icon),
    do: {nil, BarkparkWeb.Icons.type_icon(name) || type_icon}

  defp row_media(nil, type_icon), do: {nil, type_icon}

  defp doc_items(docs, schema, dataset, opts) do
    preview = schema_list_preview(schema)
    media_spec = Map.get(preview, "media")
    {media_declared?, media_at} = ImageRefUrl.media(media_spec, dataset, opts)
    subtitle = Map.get(preview, "subtitle")
    description = Map.get(preview, "description")
    title_spec = title_spec(preview)

    targets =
      preview_targets(docs, [subtitle, description, media_spec, title_spec], dataset, opts)

    deref = fn id -> Map.get(targets, id) end
    fmt = [type_title: type_titles([subtitle, description, title_spec], targets, dataset, opts)]
    type_icon = BarkparkWeb.Icons.row_icon(schema_icon(schema))

    Enum.map(docs, fn doc ->
      pub_id = Content.published_id(doc.doc_id)

      {media, row_icon} =
        if media_declared?,
          do: row_media(media_at.(preview_root(doc), deref), type_icon),
          else: {nil, type_icon}

      BarkparkWeb.Studio.DocTitle.with_header(doc, schema, %{
        type: :doc,
        id: pub_id,
        # Gyldendal parity E3.3 — `list_preview.media` names an image field;
        # the row carries its url (nil when the document has none) and every
        # row of a media-declaring type reserves the slot so titles align.
        # task-75cb2cac1e875214: `media` is a path or a list of paths (the
        # first that holds an image), and a URL string counts: the twin's
        # product cover is `onix.thumbnail`.
        # An icon a stored value picks (`{"icon": {"path", "map"}}`) draws in
        # place of the type's icon, as a Sanity prepare's icon does.
        media: media,
        media_slot: media_declared?,
        # task-835fe5219585ca80: Sanity draws the schema type's icon in a
        # preview row with no media, and the document icon when the type has
        # none.
        type_icon: row_icon,
        title: row_title(doc, schema, deref, fmt),
        is_draft: Content.draft?(doc.doc_id),
        status: doc.status,
        badge: preview_value(doc, Map.get(preview, "badge")),
        # `:meta` stays the pure preview-contract value (Go TUI rowMeta parity —
        # nil when no declaration/manifest). `:updated` is the Studio-only
        # subtitle fallback so a row is never a bare mono id; the render picks
        # `meta || updated`. Threading updated_at only READS a field already on
        # every Document — no /v1/structure wire change.
        meta: preview_line(doc, subtitle, deref, fmt) || row_meta(doc, Map.get(preview, "meta")),
        # A second line under the subtitle: Sanity's `description`.
        description: preview_line(doc, description, deref, fmt),
        updated: relative_updated(doc)
      })
    end)
  end

  # [an-orphan-must-be-nameable] spd-w18-plus-creates-without-navigating,
  # criterion 2. A "+" press whose navigation never reaches the browser still
  # leaves a REAL row on the desk: the create succeeded server-side, only the
  # answer was lost (D242/D265 — `new_document/2` ends in a `push_patch` whose
  # reply rides the event's own ref, so a frame the browser drops leaves the
  # server believing it navigated). Three such rows survived on guerrilla
  # production. Every one of them rendered the same two words: "Untitled".
  #
  # THE ROW WAS PRESENT AND NOT IDENTIFIABLE, WHICH IS THE SAME AS UNREACHABLE.
  # A human looking at three identical "Untitled" rows cannot tell which one
  # their press made, which are older accidents, or which is safe to delete —
  # and the desk offers no other handle, because the row's only visible text IS
  # its title (`components.ex` passes `item.title` straight through to
  # `pane_doc_item`, with `item[:meta] || item[:updated]` under it, and all
  # three orphans shared "Updated 2m ago" too).
  #
  # So an unnamed row is named out of what the row already carries: its schema
  # TYPE, and the entropy tail of its `doc_id`. That tail is not decoration —
  # it is the `id` in the rendered `doc-<id>`, the value `phx-value-id` sends
  # on select, and the last URL segment that opens the document. The name IS
  # the path back to it, and two orphans minted in the same second still read
  # differently.
  #
  # THE LITERAL "Untitled" IS MATCHED TOO, not just nil. A paper is born with a
  # nil title, but `Fields.new_document_attrs/1` STORES the literal "Untitled"
  # for every fieldful type (task/note/post) — so treating only nil as unnamed
  # would leave exactly the collision this criterion is about standing on the
  # non-paper half of the desk. The cost is that a human who deliberately
  # titles a document "Untitled" sees a type-and-id suffix appended on the desk
  # row; that is the trade, taken knowingly.
  #
  # DERIVED, NEVER STORED. Nothing here writes to the document, which is the
  # standing [untitled-is-a-fallback-not-a-seed] contract in
  # `StudioLive.Handlers.Fields`: seeding a title wrote CONTENT into the block
  # the author was about to type in, and the first keystroke appended to it.
  # The moment the author types, the real title lands and this fallback is gone.
  # Gyldendal parity E1.8 — a type without a `title` field (author) names its
  # row title in `list_preview.title`; when the column is blank the row shows
  # that field's value (the same rule the write path uses to fill the column),
  # and only a document with neither falls back to the unnamed-row spelling.
  #
  # task-394a39576c8fb399 — `list_preview.title` may instead be a text spec
  # (`PreviewText`): a list of parts, the first with a value
  # (`["displayTitle", "title", {"text": "No title"}]`), a template
  # (`"{title} ({code})"`), or `parts`. Sanity's `prepare` sets the row title
  # this way, so the spec wins over the stored title, and the row falls back
  # to the rule above only when the spec shows nothing.
  defp row_title(doc, schema, deref \\ fn _ -> nil end, fmt \\ []) do
    case title_spec(schema_list_preview(schema)) do
      nil ->
        stored_row_title(doc, schema)

      spec ->
        PreviewText.format(spec, preview_root(doc), deref, fmt) || stored_row_title(doc, schema)
    end
  end

  defp stored_row_title(doc, schema) do
    case doc.title && String.trim(doc.title) do
      nil -> preview_title(doc, schema) || unnamed_row_title(doc, schema)
      "" -> preview_title(doc, schema) || unnamed_row_title(doc, schema)
      "Untitled" -> preview_title(doc, schema) || unnamed_row_title(doc, schema)
      title -> title
    end
  end

  defp preview_title(doc, schema),
    do: Barkpark.Content.TitleDerivation.preview_title(doc, schema)

  # `list_preview.title` as a text spec, or nil while it names one field (a
  # bare field name or `{"field": name}`), which only fills a blank title.
  defp title_spec(preview) do
    case Map.get(preview, "title") do
      list when is_list(list) and list != [] -> list
      %{"field" => _} -> nil
      %{} = spec when map_size(spec) > 0 -> spec
      text when is_binary(text) -> if String.contains?(text, "{"), do: text
      _ -> nil
    end
  end

  @doc """
  The desk row's title for `doc` under `schema`: the schema's `list_preview`
  title spec when it shows text, else its stored title, else the schema's
  `list_preview` title field, else `Untitled <type> · <id tail>`. A title spec
  that reads through a reference shows its fallback here, since no targets
  are loaded.
  Studio's paper header and its live row refresh use it too, so the three
  surfaces name one document the same way (task-23bff317e617928e).
  """
  def display_title(doc, schema \\ nil), do: row_title(doc, schema)

  defp unnamed_row_title(doc, schema) do
    gettext("Untitled %{type} · %{tail}",
      type: row_type_word(doc, schema),
      tail: doc_id_tail(doc)
    )
  end

  defp row_type_word(%{type: type}, schema) when is_binary(type) and type != "",
    do: type_word(type, schema_title(schema))

  defp row_type_word(_, _), do: gettext("document")

  defp schema_title(%{title: title}), do: title
  defp schema_title(%{"title" => title}), do: title
  defp schema_title(_), do: nil

  @doc """
  The word Studio copy uses for one document of `type` ("New %{type}",
  "Untitled %{type}"), in the viewer's language (task-7b0c9b8ae4ac6f79):

    * a plugin-owned type has a singular word of its own (`task` → "oppgave");
      its schema title cannot stand in, being plural for some types
      ("Form submissions") and singular for others (task-6dfc55e961ffa137);
    * a workspace's own type uses its schema `title` — what its author named
      it ("Forfatter");
    * only a type with neither falls back to its name as words
      (`form_submission` → "form submission").
  """
  def type_word(type, title \\ nil)

  def type_word(type, title) when is_binary(type) do
    case Map.fetch(plugin_type_words(), type) do
      {:ok, word} ->
        word

      :error ->
        if is_binary(title) and String.trim(title) != "",
          do: title,
          else: String.replace(type, ~r/[_-]+/, " ")
    end
  end

  @doc "`type_word/2` for a caller holding no schema: resolves the type's title in scope."
  def type_word_for(type, dataset, scope_opts) when is_binary(type) do
    title =
      case Content.resolve_schema(type, dataset, scope_opts) do
        {:ok, schema} -> schema.title
        _ -> nil
      end

    type_word(type, title)
  end

  @doc "The plugin-owned types that carry a word of their own (the drift test reads it)."
  def plugin_type_word_types, do: Map.keys(plugin_type_words())

  defp plugin_type_words do
    %{
      "paper" => pgettext("type word", "paper"),
      "paper_master" => pgettext("type word", "master"),
      "form_response" => pgettext("type word", "form response"),
      "form_submission" => pgettext("type word", "form submission"),
      "form_endpoint" => pgettext("type word", "form endpoint"),
      "session" => pgettext("type word", "session"),
      "fact" => pgettext("type word", "fact"),
      "mediaAsset" => pgettext("type word", "media asset"),
      "mediaCollection" => pgettext("type word", "media collection"),
      "quiz" => pgettext("type word", "quiz"),
      "command" => pgettext("type word", "command"),
      "sheet" => pgettext("type word", "sheet"),
      "task" => pgettext("type word", "task"),
      "listener" => pgettext("type word", "listener"),
      "ticket" => pgettext("type word", "ticket"),
      "book" => pgettext("type word", "book")
    }
  end

  # The entropy half of `<type>-<64 bits>` (`Content.generate_id/1`). Split from
  # the RIGHT so a type containing a hyphen cannot eat the tail, and fall back
  # to the whole id for a hand-written `doc_id` that carries no hyphen at all.
  defp doc_id_tail(%{doc_id: doc_id}) when is_binary(doc_id) and doc_id != "" do
    pub = Content.published_id(doc_id)

    case String.split(pub, "-") do
      [only] -> only
      parts -> List.last(parts)
    end
  end

  defp doc_id_tail(_), do: "no id"

  # Humanized "Updated N ago" subtitle fallback. The timestamp is already on
  # every Document struct (`content/query.ex` orders by updated_at_desc); this
  # only READS it — nothing here touches the /v1/structure node wire the Go TUI
  # shares. nil when a row somehow carries no usable timestamp.
  defp relative_updated(%{updated_at: %DateTime{} = ts}),
    do: gettext("Updated %{ago}", ago: ago(ts))

  defp relative_updated(_), do: nil

  defp ago(%DateTime{} = ts) do
    secs = max(DateTime.diff(DateTime.utc_now(), ts, :second), 0)

    cond do
      secs < 60 -> gettext("just now")
      secs < 3_600 -> gettext("%{n}m ago", n: div(secs, 60))
      secs < 86_400 -> gettext("%{n}h ago", n: div(secs, 3_600))
      secs < 2_592_000 -> gettext("%{n}d ago", n: div(secs, 86_400))
      true -> gettext("%{n}mo ago", n: div(secs, 2_592_000))
    end
  end

  # A declared list_preview meta spec WINS; only spec-less docs (block docs —
  # paper/sheet/form — declare none) read the write-time manifest description.
  # Identical priority to the Go TUI's `rowMeta` (listpreview_render_test.go
  # pins it there; pane_builder_test.exs pins it here).
  # `list_preview.subtitle` (task-f3203617ae4cf03e): a path, `ref.field` through
  # references, `|date`, and parts with a fallback — `PreviewText`. The
  # referenced documents of a whole page load in one scoped read per depth.
  defp preview_line(_doc, nil, _deref, _fmt), do: nil
  # A date-time a `|date` part shows rides as a marker, and the row draws it as
  # a `<time>` the browser shows as its day in the workspace time zone
  # (task-ecaaa898e346dc73; `BarkparkWeb.PreviewDay`).
  defp preview_line(doc, spec, deref, fmt),
    do:
      PreviewText.format(
        spec,
        preview_root(doc),
        deref,
        [date_time: &PreviewText.date_time_marker/1] ++ fmt
      )

  # A `|type` part shows a type name by its schema title. Only a page whose
  # specs hold one reads the schemas: of the referenced documents' types.
  defp type_titles(specs, targets, dataset, opts) do
    if Jason.encode!(specs) =~ "|type" do
      types = for %{"_type" => t} when is_binary(t) <- Map.values(targets), uniq: true, do: t

      titles =
        for type <- types,
            {:ok, schema} <- [Content.resolve_schema(type, dataset, scope(opts))],
            title = schema_title(schema),
            is_binary(title),
            into: %{},
            do: {type, title}

      &Map.get(titles, &1)
    else
      fn _ -> nil end
    end
  end

  # The map a preview path starts from: the content, with the title column as
  # `title` (a titled type keeps its title there, not in content) and the type
  # as `_type`, so `linkedDocument._type` reads a referenced document's type.
  defp preview_root(doc) do
    content =
      case Map.get(doc, :content) do
        %{} = c -> c
        _ -> %{}
      end

    content =
      case Map.get(doc, :type) do
        t when is_binary(t) -> Map.put_new(content, "_type", t)
        _ -> content
      end

    case Map.get(doc, :title) do
      t when is_binary(t) and t != "" -> Map.put(content, "title", t)
      _ -> content
    end
  end

  # The documents a page of rows references through its preview specs: ONE
  # scoped read per reference depth, so `parent.parent.title` costs two reads
  # for the whole page, not one per row. The published row wins; a draft-only
  # target still names itself. `prefer_draft_targets: true` (the desk, as
  # Sanity's list) puts the draft first: an author being renamed shows the
  # new name in the posts' rows.
  defp preview_targets(docs, specs, dataset, opts) do
    rows = Enum.map(docs, &{specs, preview_root(&1)})

    keys =
      if opts[:prefer_draft_targets], do: &["drafts." <> &1, &1], else: &[&1, "drafts." <> &1]

    PreviewText.targets(rows, fn ids ->
      found = Content.get_documents_by_ids(Enum.flat_map(ids, keys), dataset, scope(opts))

      for id <- ids, target = Enum.find_value(keys.(id), &found[&1]), into: %{} do
        {id, preview_root(target)}
      end
    end)
  end

  defp row_meta(doc, nil), do: manifest_description(doc)
  defp row_meta(doc, spec), do: preview_value(doc, spec)

  # The OG description off a doc's write-time preview manifest, or nil when the
  # doc carries no manifest (task/ticket/classic docs) or an empty description.
  # The manifest is `content["preview"]`, a string-keyed map (Barkpark.Preview).
  defp manifest_description(doc) do
    with %{} = content <- Map.get(doc, :content),
         %{"description" => desc} when is_binary(desc) <- Map.get(content, "preview"),
         trimmed when trimmed != "" <- String.trim(desc) do
      trimmed
    else
      _ -> nil
    end
  end

  defp schema_list_preview(nil), do: %{}

  defp schema_list_preview(schema) do
    case Map.get(schema, :list_preview) || Map.get(schema, "list_preview") do
      m when is_map(m) -> m
      _ -> %{}
    end
  end

  defp preview_value(_doc, nil), do: nil

  defp preview_value(doc, field) when is_binary(field),
    do: format_preview(content_value(doc, field), "")

  defp preview_value(doc, %{} = spec) do
    field = Map.get(spec, "field") || Map.get(spec, :field)
    prefix = Map.get(spec, "prefix") || Map.get(spec, :prefix) || ""

    if is_binary(field), do: format_preview(content_value(doc, field), prefix)
  end

  defp preview_value(_doc, _spec), do: nil

  # A dotted `badge` / `meta` field walks into objects, the same way
  # `subtitle` paths do (task-86b6aa7ee423ecaf).
  defp content_value(doc, field), do: PreviewText.field_value(Map.get(doc, :content), field)

  # Only scalar values render; nil / "" / structured values are skipped
  # so a misdeclared field degrades to "no badge", never a crash.
  defp format_preview(nil, _prefix), do: nil
  defp format_preview("", _prefix), do: nil

  defp format_preview(value, prefix) when is_binary(value) or is_number(value),
    do: prefix <> to_string(value)

  defp format_preview(_value, _prefix), do: nil

  # ── desk_groups helpers ────────────────────────────────────────────────────
  #
  # A schema may declare `desk_groups: [%{"name" => …, "title" => …,
  # "filter" => %{<path> => %{<op> => <val>}}}, …]`. PaneBuilder treats
  # them as alternative chip-style filters on a single `:document_type_list`
  # pane. Schemas without `desk_groups` (or with `[]`) render the existing
  # single flat list — back-compat lock.

  # Read a document list AFTER checking its filter map — never around a rescue.
  #
  # Three filter sources reach `Content.list_documents/3` from this module: a
  # plugin node's verbatim `filter` map, a structure node's parsed `filter`
  # string, and the active desk group's chip filter merged over either. All three
  # are STORED data, authored elsewhere (a plugin, a structure definition, a
  # customer's schema), and the query builder now REFUSES an unsupported op
  # instead of silently returning every row — so a filter that was written before
  # `SchemaDefinition`'s write-time validation existed would raise from inside
  # the LiveView and take the whole desk down.
  #
  # The pre-flight asks `Query.validate_filter_map/1` the same question the
  # builder would raise on, and turns a refusal into an HONEST pane: no items, and
  # a `filter_error` the pane renders next to the chip row. Deliberately NOT a
  # `rescue` — a rescue would also swallow genuine builder bugs, re-creating the
  # silence this whole change removes, one layer up. Anything OTHER than a bad
  # filter still crashes loudly.
  # A desk list pane's page (Studio desk pagination). `list_documents/3` read a
  # 100-row page and dropped the truncation fact, so a type with 131 documents
  # showed "100" and no way past the 100th (stranger walk, 2026-10-01).
  # `list_documents_page/3` answers `has_more` for one extra row; `:list_limits` grows the page
  # ("Show more", at most the query layer's 1000 rows) and `:list_offsets` moves its start.
  @desk_page 100
  @doc false
  def desk_page, do: @desk_page

  # `:editor_only` (`Desk.EditorBuild`): the desk draws a list a document follows.
  defp list_page_for(rest, type_name, dataset, list_opts, opts, schema) do
    if rest != [] and opts[:editor_only],
      do: {[], false, nil},
      else: list_page_preflighted(type_name, dataset, list_opts, opts, schema)
  end

  # A row reads only what `doc_items/4` shows, so the page reads only the
  # content keys the row can name (`row_content_keys/1`), not each document's
  # whole content.
  defp list_page_preflighted(type_name, dataset, list_opts, opts, schema) do
    limit = opts |> Keyword.get(:list_limits, %{}) |> Map.get(type_name, @desk_page)
    offset = opts |> Keyword.get(:list_offsets, %{}) |> Map.get(type_name, 0)

    case filter_refusal(list_opts) do
      nil ->
        page_opts =
          list_opts
          |> Keyword.merge(limit: limit, offset: offset)
          |> Keyword.put(:content_keys, row_content_keys(schema))

        {docs, has_more} = Content.list_documents_page(type_name, dataset, page_opts)

        {docs, has_more, nil}

      refusal ->
        {[], false, refusal}
    end
  rescue
    # A refusal only the schemas can give (a `referencedBy` naming no type or
    # field) is raised while the query is built: the pane states it.
    e in Barkpark.Content.InvalidFilterError -> {[], false, resolved_refusal(e)}
  end

  # The content keys a desk row can read, for `Content.Query`'s
  # `{:named_in, text}`. Every path a row reads starts at a key the schema's
  # `list_preview` spells out (`doc_items/4`, `PreviewText`,
  # `TitleDerivation.preview_title/2`), so the text of every string in that
  # spec, keys and values, names them all. `preview` is the write-time manifest
  # a row without a `meta` spec shows (`manifest_description/1`). `title` and
  # `_type` come from columns. A key the text names by accident is read for
  # nothing, which costs bytes and never a wrong row.
  @doc false
  def row_content_keys(schema) do
    specs =
      if is_map(schema),
        do:
          for(
            k <- [:list_preview, "list_preview", :listPreview, "listPreview"],
            do: Map.get(schema, k)
          ),
        else: []

    {:named_in, Enum.join(["preview" | spec_strings(specs, [])], "\n")}
  end

  defp spec_strings(text, acc) when is_binary(text), do: [text | acc]

  defp spec_strings(atom, acc) when is_atom(atom) and not is_nil(atom) and not is_boolean(atom),
    do: [Atom.to_string(atom) | acc]

  defp spec_strings(list, acc) when is_list(list), do: Enum.reduce(list, acc, &spec_strings/2)

  defp spec_strings(%{} = map, acc) when not is_struct(map),
    do: Enum.reduce(map, acc, fn {k, v}, acc -> spec_strings(v, spec_strings(k, acc)) end)

  defp spec_strings(_other, acc), do: acc

  defp list_documents_preflighted(type_name, dataset, list_opts) do
    case filter_refusal(list_opts) do
      nil -> {Content.list_documents(type_name, dataset, list_opts), nil}
      refusal -> {[], refusal}
    end
  rescue
    e in Barkpark.Content.InvalidFilterError -> {[], resolved_refusal(e)}
  end

  defp resolved_refusal(e),
    do:
      "This list's saved filter could not be applied (#{Exception.message(e)}). " <>
        "No documents are shown."

  # nil when the list's filter is one the builder accepts, else the sentence the
  # pane shows in place of its documents.
  defp filter_refusal(list_opts) do
    filter_map = Keyword.get(list_opts, :filter_map, %{})

    case Content.Query.validate_filter_map(filter_map) do
      :ok ->
        nil

      {:error, {nil, :not_a_map}} ->
        "This list's saved filter is malformed and was not applied. No documents are shown."

      {:error, {field, op}} ->
        "This list's saved filter uses an unsupported operator #{inspect(op)} on " <>
          "#{inspect(to_string(field))}, so it could not be applied. No documents are shown — " <>
          "fix the filter in this type's schema (desk groups)."
    end
  end

  # The `Content.Query` `:order` specs for a list — from the active desk group's
  # `orderings`, else the schema's `desk.orderings`. Each entry
  # %{"field" => f, "direction" => "asc"|"desc"} becomes {:field, f, dir}; an
  # entry the changeset would have refused is skipped, never raised on.
  @doc false
  def desk_order(active_group, schema, node_orderings \\ nil) do
    group_orderings =
      active_group && (Map.get(active_group, "orderings") || Map.get(active_group, :orderings))

    schema_orderings =
      case schema && (Map.get(schema, :desk) || Map.get(schema, "desk")) do
        %{} = desk -> Map.get(desk, "orderings") || Map.get(desk, :orderings)
        _ -> nil
      end

    ordering_specs(group_orderings || node_orderings || schema_orderings || [])
  end

  # `[%{"field" => f, "direction" => d}]` as `Content.Query` `:order` specs.
  defp ordering_specs(orderings) do
    orderings
    |> List.wrap()
    |> Enum.flat_map(fn
      %{} = o ->
        field = Map.get(o, "field") || Map.get(o, :field)
        dir = Map.get(o, "direction") || Map.get(o, :direction) || "asc"

        # The direction is user-authored schema data: map the two accepted
        # words explicitly rather than atomising input (Sobelow DOS.StringToAtom).
        case {is_binary(field) and field != "", dir} do
          {true, "asc"} -> [{:field, field, :asc}]
          {true, "desc"} -> [{:field, field, :desc}]
          _ -> []
        end

      _ ->
        []
    end)
  end

  @doc """
  The named sorts a type's desk list offers in its sort menu, from the schema's
  `desk.sortOrderings` (Sanity's `orderings`, task-fa57815041bead3d). Each is
  `%{name: name, title: title, order: [query order spec]}`. An entry with no
  name, no title or no usable `by` ordering is skipped, never raised on, so a
  stored schema that predates the changeset check still renders.
  """
  def sort_options(nil), do: []

  def sort_options(schema) do
    case schema && (Map.get(schema, :desk) || Map.get(schema, "desk")) do
      %{} = desk ->
        (Map.get(desk, "sortOrderings") || Map.get(desk, :sortOrderings) || [])
        |> List.wrap()
        |> Enum.flat_map(&sort_option/1)
        |> Enum.uniq_by(& &1.name)

      _ ->
        []
    end
  end

  defp sort_option(%{} = o) do
    name = Map.get(o, "name") || Map.get(o, :name)
    title = Map.get(o, "title") || Map.get(o, :title) || name
    by = Map.get(o, "by") || Map.get(o, :by)

    with true <- is_binary(name) and name != "",
         true <- is_binary(title),
         [_ | _] = order <- ordering_specs(by) do
      [%{name: name, title: title, order: order}]
    else
      _ -> []
    end
  end

  defp sort_option(_), do: []

  defp find_sort(_options, nil), do: nil
  defp find_sort(options, name), do: Enum.find(options, &(&1.name == name))

  @doc """
  False when the type's desk block declares `"authorCreatable": false`: its
  documents are written by something other than an author (a form's public
  intake, say), so Studio offers no "New" for it. Render-only — the write
  path still answers a create with its own refusal.
  """
  def author_creatable?(%{desk: %{"authorCreatable" => false}}), do: false
  def author_creatable?(_schema), do: true

  defp schema_desk_groups(nil), do: []

  defp schema_desk_groups(schema) do
    case Map.get(schema, :desk_groups) || Map.get(schema, "desk_groups") do
      list when is_list(list) -> list
      _ -> []
    end
  end

  defp find_desk_group(_groups, nil), do: nil
  defp find_desk_group(_groups, ""), do: nil

  defp find_desk_group(groups, name) when is_binary(name) do
    Enum.find(groups, fn g ->
      to_string(Map.get(g, "name") || Map.get(g, :name)) == name
    end)
  end

  # Pull the `filter` map off a desk-group spec. Returns `%{}` (no filter)
  # when the group is the "all" bucket or simply omits the key.
  defp desk_filter_map(group) when is_map(group) do
    case Map.get(group, "filter") || Map.get(group, :filter) do
      m when is_map(m) -> m
      _ -> %{}
    end
  end

  # Map schema desk-group names to bp-asset-explorer kind filters.
  defp desk_kind_filter(nil), do: "all"
  defp desk_kind_filter(%{"name" => "images"}), do: "image"
  defp desk_kind_filter(%{"name" => "video"}), do: "video"
  defp desk_kind_filter(%{"name" => "audio"}), do: "audio"
  defp desk_kind_filter(%{"name" => "documents"}), do: "document"
  defp desk_kind_filter(%{"name" => name}) when is_binary(name), do: "all"
  defp desk_kind_filter(_), do: "all"

  @doc """
  Decide whether a nav pane should render as a narrow collapsed strip.

  Rule (matches Sanity's "breadcrumb collapse"): the two right-most
  columns stay full width. "Column" includes the editor panel if open:

    * No editor, 1 or 2 panes  → no collapse
    * No editor, 3+ panes      → collapse all panes except the last 2
    * Editor open, 1 or 2 panes → no collapse (editor is the 2nd full column)
    * Editor open, 3+ panes    → collapse all panes except the last one
  """
  @spec collapse?(non_neg_integer(), non_neg_integer(), boolean()) :: boolean()
  def collapse?(idx, num_panes, has_editor?) do
    keep_full_nav_count = if has_editor?, do: 1, else: 2
    idx < num_panes - keep_full_nav_count
  end

  @doc """
  Pane display state for a viewport bucket — the ONE table the responsive
  desk reads (pane anatomy model, spd-s3). Pure: `(idx, num_panes,
  has_editor?, bucket)` → `:full | :strip | :hidden`.

  Buckets (matching the CSS breakpoint vocabulary):

    * `"wide"` / `"standard"` — exactly today's behaviour: `:strip` iff
      `collapse?/3`, else `:full`. `collapse?/3` survives VERBATIM as the
      wide-bucket reducer, so every existing nav transition is
      bit-identical (the wide sweep test pins this).
    * `"narrow"`   — depends on whether the document is open:
      * editor OPEN → every pane is `:hidden` except the LAST, which is a
        44px `:strip`. This is the rule that actually closes the 640–1023
        overflow band (charter D35). The briefed "last pane stays `:full`"
        rule was measured bit-identical to `collapse?/3` whenever an
        editor is open (`collapse?/3` already sets `keep_full_nav_count =
        1`, the same predicate as `idx == num_panes - 1`), so it removed
        ZERO pixels: one 140px list column + the 560px content floor still
        overflowed every viewport below ~744px. Hiding the list columns
        and keeping ONE strip leaves 44px of chrome beside the protected
        content pane — the twin of what `"phone"` already does, with a
        back affordance that survives.
      * editor CLOSED → the LAST pane stays `:full` and every earlier pane
        drops to `:strip`. Unchanged: without an editor there is no 560px
        floor in the row, so it never overflowed.
    * `"phone"`    — with an editor open EVERY pane is `:hidden` (the
      document owns the viewport); without an editor the last pane is
      `:full` and the rest `:hidden` (single-column drill navigation).

  Derived display state only — never stored on `Structure.Node`, never
  serialized on the `/v1/structure` wire.
  """
  @spec display_state(non_neg_integer(), pos_integer(), boolean(), String.t()) ::
          :full | :strip | :hidden
  def display_state(idx, num_panes, has_editor?, bucket) when bucket in ["wide", "standard"] do
    if collapse?(idx, num_panes, has_editor?), do: :strip, else: :full
  end

  # Narrow WITH a document open (charter D35): the content pane is the
  # protected winner, so the whole nav row yields to a single 44px back
  # strip. Anything less was measured to close zero pixels of overflow.
  def display_state(idx, num_panes, true, "narrow") do
    if idx == num_panes - 1, do: :strip, else: :hidden
  end

  # Narrow with NO document open: pure drill navigation, last pane full.
  def display_state(idx, num_panes, false, "narrow") do
    if idx == num_panes - 1, do: :full, else: :strip
  end

  def display_state(_idx, _num_panes, true, "phone"), do: :hidden

  def display_state(idx, num_panes, false, "phone") do
    if idx == num_panes - 1, do: :full, else: :hidden
  end

  @doc """
  The Tier-2 ladder (charter D148/D151): the same table, plus the one input
  the desk was missing — whether the user SUMMONED the Document inspector.

  Additive by arity, not by edit. Elixir dispatches `/5` separately from
  `/4`, so the five clauses above are unreachable from here except through
  the explicit delegation in the fall-through clause. That is the whole
  design: `inspector_open? == false` is `/4` VERBATIM in every one of the
  40 cells, and exactly one cell family moves when it is true.

  The moving cell — `"standard"` with a document open and the inspector
  summoned — runs the ladder step the epic's Vision declared and never
  shipped: the nav rail yields so the inspector can dock IN FLOW instead of
  overlaying the prose. The rule is the `"narrow"`-with-editor rule reused
  verbatim: every pane `:hidden` except the LAST, which survives as a 44px
  `:strip` back affordance. Measured at viewport 1024, this takes
  `panes.visible_pane_widths_px` from `[44, 260]` to `[44]`, so panel goes
  720 -> 980px, surface border-box 680, gutter 80, content 600.

  BOTH halves are measured, on DIFFERENT builds. The citation says which,
  because for a long time it did not:

    * 720 (with `[44, 260]`, a painted scrim at alpha 0.55 and a dimmed box
      of 378.958px) is MEASURED PRE-LADDER in
      `scripts/measurements/spd-visible-table-2026-07-20.json` and its
      `-verify` twin, at deployed served_sha `65541e2d4`. That build does
      NOT contain this ladder, so those two files are the BEFORE picture and
      never a comparand — `scripts/measurements/README-visible-table-2026-07-20.md`.
    * 980 (with `[44]`, surface border-box 680, content 600, dimmed box 0)
      is MEASURED POST-LADDER in
      `scripts/measurements/spd-bracketed-deployed-bracket-2026-07-22.json`
      and its two raw runs, at deployed served_sha `bdd7dac40`, which HAS
      this ladder as an ancestor. That artefact is the comparand baseline.

  The 600px divided by each face's OWN probe-derived advance at 18px: 60.00ch
  resolved Iowan Old Style (10.0000 px/ch), 54.31ch forced Georgia (11.0469
  px/ch), 65.42ch forced Source Serif 4 (9.1719 px/ch). The cell this ladder
  replaced is 378.958px = 37.90 / 34.30 / 41.32ch on those same three faces,
  so the honest headline is +220px against the old user-opened cell.

  Forced Georgia's 54.31ch is an INHERITED shortfall — the default (not
  user-opened) cell is already 54.22ch and this ladder adds 0.09ch. It is
  owned by `spd-b42-georgia-default-shortfall-inflow-width`, not by this
  clause, and D149 refuses the 292px and 260px dock trims that would chase
  it here.

  Every OTHER bucket delegates, and each refusal is a decision:

    * `"wide"` — Tier 1 moves ZERO cells. At 1280/1440 the inspector
      already docks with room to spare; yielding the rail there would spend
      navigation to buy width nobody is short of.
    * `"narrow"` with an editor — already the terminal state of this same
      ladder (D35). There is nothing left to yield.
    * `"narrow"` / `"standard"` with NO editor — no document means no
      Document inspector, so `inspector_open?` cannot be true in a way that
      renders. Delegation keeps the desk honest if it ever is.
    * `"phone"` — the document already owns the viewport.

  Needs no CSS. The overlay and its 55%-black scrim live entirely inside
  `@container panel (max-width: 860px)` in root.html.heex; at panel 980 that
  block stops matching, `.bp-doc-sidebar.is-open`'s `flex: 0 0 300px`
  returns, and the scrim `::after` structurally cannot render.
  """
  @spec display_state(non_neg_integer(), pos_integer(), boolean(), String.t(), boolean()) ::
          :full | :strip | :hidden

  # ── D180 — WHAT THE SURVIVING STRIP ACTUALLY DOES ────────────────────────
  #
  # The 44px strip this clause leaves behind carries `phx-click="expand-pane"`,
  # and spd-b47 was filed on the belief that the ladder and `expand-pane`
  # collide: "the ladder is not a pane state — it is driven by
  # `sidebar_user_opened`, which `expand-pane` does not touch." THAT MECHANISM
  # IS FALSE, and so are both outcomes the task predicted from it (a dead
  # control; or the inspector squeezed back under the reading bar). Both are
  # refuted by execution, not by argument.
  #
  # `expand-pane` DOES reach `sidebar_user_opened` — TRANSITIVELY:
  #
  #   Handlers.Scope.expand_pane/2 (scope.ex:170-178) `push_patch`
  #     -> handle_params -> rebuild_panes/1
  #     -> the fall-through clause (shared.ex:806-811)
  #     -> clear_paper_view/1
  #     -> `assign(sidebar_assigns(nil))` (shared/paper.ex:755)
  #
  # and `sidebar_assigns(nil)` re-seeds `sidebar_user_opened: false`. Read off
  # the live socket after the click: `assigns.sidebar_user_opened = false`.
  #
  # So the measured outcome is a THIRD one, which neither option named. At
  # `standard` with this ladder engaged the sole surviving pane is
  # `{idx: 1, "Papers"}`, and clicking it CLOSES THE WHOLE DOCUMENT:
  #
  #   panes AFTER strip click:  ["pane-structure", "pane-papers"]
  #   editor open AFTER:        false
  #   strips AFTER:             []
  #
  # The rail reverts to ordinary full display because there is no longer an
  # editor for it to yield to. The strip is a DOCUMENT-CLOSE, not an
  # inspector-dismiss, and it needs no suppression: expand-pane already
  # implies dismiss.
  #
  # AND THERE IS NO AFFORDANCE LIE. `expand_pane/2` truncates with
  # `Enum.take(nav_path, idx)`; pane 0 IS the root pane and each ordinary
  # segment contributes exactly one pane, so the strip's label names its own
  # destination in every topology measured — ["paper", slug] -> {1, "Papers"}
  # -> the Papers list; ["open", "paper", slug] -> {0, "Structure"} -> the desk
  # root. No off-by-one to fix.
  #
  # SCOPE — WIDENED BY MEASUREMENT (b47), NOT BY ARGUMENT. The figures above
  # were first taken on a 2-SEGMENT paper path (panes = [Structure, Papers]),
  # and this comment used to claim that topology ONLY, because b47 predicted
  # that a DEEPER path would make the surviving strip an INTERMEDIATE pane
  # where `take/2` lands on a list with the document still open.
  #
  # THAT PREDICTION IS REFUTED BY EXECUTION. The clause below hands `:strip`
  # to `idx == num_panes - 1` and `:hidden` to every other index, so the
  # surviving strip is the LAST pane at EVERY depth — it is never an
  # intermediate one, and the ladder cannot produce the case b47 feared.
  # Driven live on a DECLARED desk that nests a `documentTypeList` of papers
  # inside a `list` group, giving three panes:
  #
  #   nav_path BEFORE:  ["library", "papers", <slug>]
  #   panes BEFORE:     ["pane-structure", "pane-library", "pane-papers"]
  #   editor open:      true
  #   strips SUMMONED:  ["pane-papers"]       # the LAST pane, not intermediate
  #   nav_path AFTER:   ["library", "papers"]
  #   panes AFTER:      ["pane-structure", "pane-library", "pane-papers"]
  #   editor open:      false
  #
  # So the ruling now reads: FOR AN ORDINARY PAPER PATH AT ANY DEPTH, the
  # surviving strip is the last pane and its click closes the document,
  # because the last pane is addressed by `Enum.take(nav_path, num_panes - 1)`
  # and that drops exactly the one segment the editor consumed — the doc id.
  #
  # THE RESERVED `["open", "paper", id]` HEAD, NO LONGER INFERRED. This
  # comment previously named that route from source. It is now driven
  # END-TO-END: a materialised inbound edge renders a real Relations
  # backlink row, the row's `open-backlink` click is dispatched, and the head
  # is read off the live socket. The reserved head contributes NO pane, so
  # the root pane IS the last pane, `Enum.take(nav_path, 0) == []`, and the
  # exit lands on the desk root — one level deeper than the ordinary path's
  # exit, and still a document-close:
  #
  #   nav_path AFTER the backlink click: ["open", "paper", <slug>]
  #   panes:                             ["pane-structure"]
  #   nav_path AFTER the strip click:    []
  #   editor open AFTER:                 false
  #
  # STILL NOT MEASURED, AND THIS RULING DOES NOT CLAIM IT: the `["graph", id]`
  # head, which cannot reach the ladder at all (the graph view renders no
  # inspector, so `inspector_open?` never becomes true there).
  #
  # Locked by `studio_live_navigational_truth_test.exs` (depth 2) and
  # `studio_live_strip_topology_test.exs` (depth 3 + the backlink route),
  # which pin the pane ids AND editor-open false AND
  # `sidebar_user_opened == false` — pane ids alone would stay green if the
  # reset chain above were refactored away.
  def display_state(idx, num_panes, true, "standard", true) do
    if idx == num_panes - 1, do: :strip, else: :hidden
  end

  def display_state(idx, num_panes, has_editor?, bucket, _inspector_open?),
    do: display_state(idx, num_panes, has_editor?, bucket)

  @doc """
  Convert a Structure node's children into pane items. Dividers stay as
  `:divider`; plugin-contributed `:plugin_link` items render as
  `:plugin_link` rows the LV turns into outbound navigation (NOT
  `push_patch` — these point at arbitrary paths outside the StudioLive
  catch-all); everything else becomes `:item` with a `drillable` flag.

  `scope_prefix` (the `/w/:ws/p/:proj` prefix, `""` on a flat surface)
  canonicalises `:plugin_link` hrefs at SOURCE via `Paths.plugin_link_href/2`
  — Structure emits them flat (`/studio/<ds>/…`), so the scoped surface
  rewrites them here to the `/d/` canonical rather than at render time.
  The 1-arity form defaults to `""` (flat, unchanged) for legacy callers.
  """
  @spec list_items(map()) :: [map()]
  def list_items(node), do: list_items(node, "")

  @spec list_items(map(), String.t()) :: [map()]
  def list_items(node, scope_prefix) do
    Enum.flat_map(node.items, fn child ->
      case child.type do
        # A desk.hidden type rides the resolution tree so its URL opens; a
        # rendered list never names it (task-9df0043eb4ecf3cc follow-up).
        _ when is_map_key(child, :desk_hidden) and child.desk_hidden == true ->
          []

        :divider ->
          # Carry the optional label through so the renderer can show it as a
          # section break. Legacy host-side dividers omit it (label nil).
          [%{type: :divider, id: child.id, label: Map.get(child, :title)}]

        :plugin_link ->
          [
            %{
              type: :plugin_link,
              id: child.id,
              title: child.title,
              icon: child.icon,
              # PaneBuilder stashes the destination in `:filter` on the Node;
              # surface it here under the more descriptive `:href` key,
              # canonicalised against the current scope at SOURCE.
              href: Paths.plugin_link_href(scope_prefix, child.filter)
            }
          ]

        _ ->
          drillable = child.type in [:list, :document_type_list, :plugin_document_list]

          [
            %{
              type: :item,
              id: child.id,
              title: child.title,
              # `|| "file"` closes the asymmetry that WAS the bug
              # (spd-w18-nil-icon-500): the placed-node paths above already
              # fall back (`node.icon || (schema && schema.icon)`), this
              # forwarding did not, and its render site draws the icon
              # UNCONDITIONALLY — so a nil here 500'd the whole desk column.
              # No schema is in hand at this depth, hence the neutral glyph
              # rather than a schema icon. (`:plugin_link` above stays
              # nil-tolerant on purpose: its render site is wrapped in
              # `if item.icon`, so nil means "draw no glyph" there, a real
              # design state rather than a crash.)
              icon: child.icon || "file",
              drillable: drillable,
              # The TYPE this row stands for, apart from its node id. They
              # differ on the …Rest column (`Structure` ids a row
              # `"rest-<type>"`), and the empty-editor notice names the type,
              # not the node: it used to say "No schema for rest-nosuchtype".
              type_name: Map.get(child, :type_name)
            }
          ]
      end
    end)
  end

  @doc """
  Refresh a saved doc's row in the pane items without rebuilding from DB:
  its title, and the draft state and "Updated …" subtitle the save just
  changed. Hot-path optimisation for autosave — preserves N+1-query-free
  behaviour per IMPL-SPEC Risk #3. Our own save's `document_changed`
  broadcast is skipped (`sender == self()`), so without this the row kept
  saying "published, Updated 3m ago" until a reload. The row keeps its place.
  """
  @spec update_saved_row([map()], String.t(), String.t(), map()) :: [map()]
  def update_saved_row(panes, doc_id, new_title, saved_doc) do
    Enum.map(panes, fn pane ->
      updated_items =
        Enum.map(pane.items, fn item ->
          if Map.get(item, :type) == :doc && Map.get(item, :id) == doc_id do
            Map.merge(item, %{
              title: new_title,
              is_draft: Content.draft?(saved_doc.doc_id),
              status: Map.get(saved_doc, :status),
              updated: relative_updated(saved_doc)
            })
          else
            item
          end
        end)

      %{pane | items: updated_items}
    end)
  end

  @doc """
  Find the URL path segments for a given (type, doc_id) in the
  Structure tree. Recursively searches nested groups (at any depth) for
  the node that lists `type` — a `:document_type_list` or
  `:plugin_document_list` (preferring the unfiltered "All" view over
  filtered sub-views of the same type) or a `:document` singleton
  (whose path omits the doc id: singletons resolve by type name).
  Falls back to `[type, doc_id]` when the type isn't in the tree.
  Used by the `jump-to-user` event handler to resolve a presence
  target back to a navigable URL.
  """
  @spec find_doc_path(map(), String.t(), String.t()) :: [String.t()]
  def find_doc_path(structure, type, doc_id) do
    case find_type_node(structure.items || [], type, []) do
      {path, %{type: :document}} -> path
      {path, _node} -> path ++ [doc_id]
      nil -> [type, doc_id]
    end
  end

  # DFS for the structure node that lists `type`. Returns `{id_path, node}`
  # or nil. At each level direct matches beat descents into sub-lists, and
  # among doc-list siblings of the same type the unfiltered one (the "All"
  # view a filtered group always carries) beats the filtered sub-views.
  defp find_type_node(items, type, acc) do
    direct =
      items
      |> Enum.filter(fn node ->
        node.type in [:document_type_list, :plugin_document_list, :document] and
          (node.type_name == type or node.id == type)
      end)
      |> Enum.sort_by(&(&1.filter != nil))
      |> List.first()

    if direct do
      {acc ++ [direct.id], direct}
    else
      Enum.find_value(items, fn
        %{type: :list, items: children} = node when is_list(children) ->
          find_type_node(children, type, acc ++ [node.id])

        _ ->
          nil
      end)
    end
  end
end
