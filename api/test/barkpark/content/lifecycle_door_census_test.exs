defmodule Barkpark.Content.LifecycleDoorCensusTest do
  @moduledoc """
  Every caller of a lifecycle door in `api/lib` is classified here
  (task-500780ff96309744).

  `LiveWriteGate.check_seat/1` judges the seat in `opts[:caller_context]`, and
  when opts carry none it lets the write through (`Tenancy.Auth.publish_refused?/2`,
  its false arm). So a door caller that rebuilds opts from scope
  (`Keyword.take(opts, [:workspace_id, :project_id])`, `MediaFile.scope_opts/1`)
  drops the seat and the gate never sees it. `live_write_gate_census_test.exs`
  keys on `Document.changeset(` and cannot see these.

  The doors: `Content.publish_document/4`, `write_and_publish/5`, `publish_built_draft/4`,
  `unpublish_document/4`, `delete_document/4`, `delete_resolved_document/5`,
  `apply_mutations/3`, and any
  `update_all` on documents. A function that hands its own opts parameter to a
  door unchanged is a door too, so its callers are censused the same way.

  A caller is one of:

    * `:caller` - its opts carry the caller: they come from a builder that sets
      `:caller_context` (`@carriers`, or a same-module helper that does), or are
      the function's own opts parameter,
      passed on unchanged, or keep it (`Keyword.take(opts, [:caller_context])`).
      Checked from the source; a function that also takes opts without
      `:caller_context` (or drops it) is not taken on trust.
    * `{:system, why}` - no caller seat drives the write.
    * `{:pending, task_id, why}` - drops `:caller_context` today; its task fixes it.
      Reds once the site carries the caller ("fixed — flip to :caller"), so
      the fix's PR flips it and nothing stays pending by accident.

  An unclassified caller reds the first test; a `:caller` that stops carrying
  the caller reds the second.

  Scope, stated: a door caller is found by the door's name with a `Content.` (or
  same-module) call; a call through `apply/3` or a captured fun is not seen. The
  carrier check is per function, not per argument. The `update_all` census
  finds functions whose query names `Document` or `"documents"`, and every
  `update_all` in `barkpark/tasks.ex` and `barkpark/tasks/` even if another
  function builds the query.
  """
  # Reads the whole tree. The group starts when every test file is loaded, so the
  # 60 s clock does not run while this lane is still compiling them.
  use ExUnit.Case, async: true, group: :whole_tree

  @lib Path.expand("../../../lib", __DIR__)

  # The door modules themselves: their calls between doors are the door.
  # Track the handoff from write_and_publish to the publish door.
  @internal ~w(barkpark/content.ex barkpark/content/lifecycle.ex barkpark/content/mutations.ex)
  @internal_callers [{"barkpark/content/lifecycle.ex", :write_and_publish}]

  # {module, door} => index of the opts argument.
  @doors %{
    {"Content", :publish_document} => 3,
    {"Content", :write_and_publish} => 3,
    {"Content", :publish_built_draft} => 3,
    {"Content", :unpublish_document} => 3,
    {"Content", :delete_document} => 3,
    {"Content", :apply_mutations} => 2,
    {"Lifecycle", :publish_document} => 3,
    {"Lifecycle", :publish_named_tag} => 3,
    {"Lifecycle", :write_and_publish} => 3,
    {"Lifecycle", :publish_built_draft} => 3,
    {"Lifecycle", :unpublish_document} => 3,
    {"Lifecycle", :delete_document} => 3,
    {"Lifecycle", :delete_resolved_document} => 4,
    {"Mutations", :apply_mutations} => 2
  }

  # Builders whose opts carry `:caller_context` (pinned by the last test), and a
  # literal `caller_context:` key.
  @carriers [:hook_opts, :scope_opts, :scope_opts_from_assigns, :resolve_write_scope]
  # Called by module name, only these count: `MediaFile.scope_opts/1` is scope
  # without the caller.
  @carrier_modules [:ScopeHelpers, :Shared]

  @census %{
    "barkpark/content/lifecycle.ex write_and_publish/5 → publish_built_draft" => :caller,
    "barkpark/content/papers/value_writeback.ex publish_with_patch/3 → publish_document" =>
      :caller,
    "barkpark/content/papers/value_writeback.ex writeback/6 → apply_mutations" => :caller,
    "barkpark/content/papers/value_writeback.ex writeback/6 → publish_with_patch" => :caller,
    "barkpark/content/proposal_service.ex patch/6 → apply_mutations" => :caller,
    "barkpark/content/proposal_service.ex publish_approved/3 → apply_mutations" => :caller,
    "barkpark/content/scheduled_publishes.ex execute/1 → publish_document" => :caller,
    "barkpark/media/storage/collections.ex create_folder/3 → apply_mutations" => :caller,
    "barkpark/plugins/media/assets.ex delete_for_blob/3 → delete_document" => :caller,
    "barkpark_web/controllers/legacy_controller.ex delete/2 → delete_document" => :caller,
    "barkpark_web/controllers/mutate_controller.ex mutate/2 → reader_checked" => :caller,
    "barkpark_web/controllers/mutate_controller.ex reader_checked/4 → apply_mutations" => :caller,
    "barkpark_web/controllers/sanity_actions_controller.ex create/2 → apply_mutations" => :caller,
    "barkpark_web/controllers/v1/media_collections_controller.ex create/2 → create_folder" =>
      :caller,
    # Resolve, reply edits and reactions share one locked door (#36631):
    # `update/4` passes its opts on, `update_locked/6` adds only `:incumbent`.
    "barkpark/content/comment_state.ex publish/4 → update" => :caller,
    "barkpark/content/comment_state.ex update/4 → update_locked" => :caller,
    "barkpark/content/comment_state.ex update_locked/6 → publish_built_draft" => :caller,
    "barkpark_web/live/studio/studio_live/handlers/delete.ex confirm_delete/2 → delete_open_doc" =>
      :caller,
    "barkpark_web/live/studio/studio_live/handlers/delete.ex delete_open_doc/4 → delete_document" =>
      :caller,
    # The desk's bulk bar (task-4224c3aa5a788cd9): `work/6` builds its opts
    # from the page's socket (`Shared.hook_opts/1`), `write/5` passes them on.
    "barkpark_web/live/studio/desk/bulk_run.ex work/6 → write" => :caller,
    "barkpark_web/live/studio/desk/bulk_run.ex write/5 → publish_document" => :caller,
    "barkpark_web/live/studio/desk/bulk_run.ex write/5 → unpublish_document" => :caller,
    # Reply, edit, react and delete (#36631): opts from `Shared.hook_opts/1`.
    "barkpark_web/live/studio/desk/comment_actions.ex write/4 → apply_mutations" => :caller,
    "barkpark_web/live/studio/desk/comment_actions.ex update/4 → update" => :caller,
    "barkpark_web/live/studio/desk/comment_actions.ex delete/3 → apply_mutations" => :caller,
    "barkpark_web/live/studio/desk/comments_panel.ex state/2 → update_state" => :caller,
    "barkpark_web/live/studio/desk/comments_panel.ex update_state/5 → publish_document" =>
      :caller,
    "barkpark_web/live/studio/desk/comments_panel.ex update_state/5 → publish" => :caller,
    "barkpark_web/live/studio/desk/field_comments.ex post/2 → apply_mutations" => :caller,
    "barkpark_web/live/studio/desk/task_create.ex file/3 → write" => :caller,
    "barkpark_web/live/studio/desk/task_create.ex write/4 → apply_mutations" => :caller,
    "barkpark_web/live/studio/studio_live/handlers/doc.ex publish_open_doc/1 → publish_document" =>
      :caller,
    "barkpark_web/live/studio/studio_live/handlers/doc.ex publish_tag_under_name/3 → publish_named_tag" =>
      :caller,
    "barkpark_web/live/studio/studio_live/handlers/paper.ex valueref_writeback/2 → writeback" =>
      :caller,
    "barkpark_web/live/studio/studio_live/shared.ex bulk_action/2 → publish_document" => :caller,
    "barkpark_web/live/studio/studio_live/shared.ex bulk_action/2 → unpublish_document" =>
      :caller,
    "barkpark_web/live/studio/studio_live/shared.ex do_unpublish/2 → unpublish_open_doc" =>
      :caller,
    "barkpark_web/live/studio/studio_live/shared.ex unpublish_open_doc/4 → unpublish_document" =>
      :caller,
    "barkpark_web/live/studio/studio_live/shared/paper.ex ensure_label_registered/2 → register_label" =>
      :caller,
    "barkpark_web/live/studio/studio_live/shared/paper.ex paper_publish/1 → publish_document" =>
      :caller,
    "barkpark_web/live/studio/studio_live/shared/paper.ex register_label/4 → register" => :caller,
    "barkpark_web/live/studio/studio_live/shared/paper/label_registration.ex register/3 → write_and_publish" =>
      :caller,
    # Pending: each drops :caller_context today.
    # Fixed: #24166 (masters), #24165 (share), #24164 (media delete).
    "barkpark/plugins/bulldocs/masters.ex save_master/4 → write_and_publish" => :caller,
    "barkpark/media/storage/share.ex write_share_link/4 → write_and_publish" => :caller,
    "barkpark/media.ex admitted_delete_file/2 → delete_found_file" => :caller,
    "barkpark/media.ex commit_pending_delete/2 → delete_row_with_asset_doc" => :caller,
    "barkpark/media.ex delete_found_file/4 → delete_row_with_asset_doc" => :caller,
    "barkpark/media.ex delete_row_with_asset_doc/3 → delete_asset_doc" => :caller,
    "barkpark/media.ex delete_asset_doc/2 → delete_for_blob" => :caller,
    # task-597c98acab512fbf: the delete-many batch. `seat` is the caller's
    # :caller_context, threaded the same way as the one-file path above.
    "barkpark/media.ex admitted_delete_files/2 → delete_files_batch" => :caller,
    "barkpark/media.ex delete_files_batch/6 → delete_rows_with_asset_docs" => :caller,
    "barkpark/media.ex delete_rows_with_asset_docs/3 → delete_asset_doc" => :caller,
    "barkpark/plugins/media.ex after_media_delete/1 → delete_for_blob" =>
      {:system,
       "a second, idempotent pass over the asset doc delete_asset_doc/2 already deleted " <>
         "with the seat, in the same transaction"},
    # No caller seat.
    "barkpark/media/sanity_image_asset_doc.ex write/4 → apply_mutations" =>
      {:system,
       "derived: the sanityImageAsset doc a saved image ref points at; metadata of an " <>
         "uploaded file, not editorial content, so the save's own seat check covers it"},
    "barkpark/sync/applier.ex apply_upsert/4 → apply_mutations" =>
      {:system, "Sync worker replays another server's listen stream"},
    "barkpark/sync/applier.ex apply_delete/4 → delete_document" =>
      {:system, "Sync worker replays another server's listen stream"},
    "barkpark/tenancy/dataset_delete.ex delete_documents/1 → delete_resolved_document" =>
      {:system, "dataset deletion, behind the :scoped_admin owner/admin seat gate"},
    "barkpark/tenancy/workspace_documents.ex delete_documents/1 → delete_document" =>
      {:system, "workspace deletion, behind its own admin check"},
    "barkpark/tenancy/workspace_documents.ex delete_managed/2 → delete_resolved_document" =>
      {:system, "workspace deletion, behind its own admin check"},
    "barkpark/plugins/onixedit/mix_tasks/onix.import.ex handle_withdrawal/3 → delete_document" =>
      {:system, "mix task"},
    "mix/tasks/barkpark.bench.write_path.ex run/1 → run_mode" => {:system, "mix task"},
    "mix/tasks/barkpark.bench.write_path.ex run/1 → seed_brands!" => {:system, "mix task"},
    "mix/tasks/barkpark.bench.write_path.ex run_mode/7 → apply_mutations" =>
      {:system, "mix task"},
    "mix/tasks/barkpark.bench.write_path.ex seed_brands!/1 → apply_mutations" =>
      {:system, "mix task"}
  }

  @update_all %{
    "barkpark/content/papers/block_ops.ex fenced_paper_update/4" =>
      {:gated, "LiveWriteGate.check/2 before the write"},
    "barkpark/content/writer.ex fenced_update/3" =>
      {:drafts_only, "every write target goes through DraftId.draft_id/1"},
    "barkpark/content/reseal.ex upgrade_one/1" =>
      {:system, "operator reseal of encrypted fields"},
    "barkpark/content/reseal.ex reseal_one/1" => {:system, "operator reseal of encrypted fields"},
    "barkpark/content/sessions.ex append_event/5" =>
      {:system,
       "append-only type:session event trail: no draft layer, and an append never " <>
         "rewrites what a seat published"},
    "barkpark/content/sessions.ex touch_conversation/5" =>
      {:system,
       "type:session conversation registry: whitelisted, server-stamped fields; no " <>
         "draft layer, and it never rewrites what a seat published"},
    "barkpark/cycle_fleet.ex materialize_paper_locked/1" => {:system, "cycle fleet ledger"},
    "barkpark/cycle_fleet.ex restore_release_document_in_scope/4" =>
      {:system, "cycle fleet ledger"},
    "barkpark/tasks/internal.ex admitted_fenced_content_write/4" =>
      {:gated, "fenced_content_write/4 checks the resolved task with the request caller"}
  }

  setup_all do
    texts =
      for path <- Barkpark.RawPath.wildcard(Path.join(@lib, "**/*.ex")),
          into: %{},
          do: {path, Barkpark.RawFile.read!(path)}

    callers = door_callers(texts)
    %{callers: callers, update_all: update_all_writers(texts)}
  end

  test "every lifecycle-door caller is classified", %{callers: callers} do
    unclassified = Map.keys(callers) -- Map.keys(@census)

    assert unclassified == [],
           "these call a lifecycle door but are not in @census: #{inspect(unclassified)}. " <>
             "Pass the caller's opts (with :caller_context) and mark it :caller, or say " <>
             "why no caller seat drives the write."
  end

  test "every :caller still carries the caller", %{callers: callers} do
    dropped = for {key, :caller} <- @census, Map.get(callers, key) == :drops, do: key

    assert dropped == [],
           "these no longer pass the caller's opts to the door: #{inspect(dropped)}. " <>
             "Without :caller_context, LiveWriteGate.check_seat/1 lets the write through."
  end

  test "every classified caller still exists", %{callers: callers} do
    gone =
      for {key, class} <- @census, not pending?(class), not Map.has_key?(callers, key), do: key

    assert gone == []
  end

  test "no caller stays pending once fixed", %{callers: callers} do
    fixed = for {key, {:pending, _, _}} <- @census, Map.get(callers, key) == :carries, do: key
    assert fixed == [], "fixed — flip to :caller: #{inspect(fixed)}"

    gone = for {key, {:pending, _, _}} <- @census, not Map.has_key?(callers, key), do: key
    assert gone == [], "gone — classify the site that replaced it: #{inspect(gone)}"
  end

  test "every update_all on documents is classified", %{update_all: found} do
    assert found -- Map.keys(@update_all) == []

    gone = for {key, class} <- @update_all, not pending?(class), key not in found, do: key
    assert gone == []

    for {key, {:gated, _}} <- @update_all do
      [path | _] = String.split(key, " ")
      assert Barkpark.RawFile.read!(Path.join(@lib, path)) =~ "LiveWriteGate.", key
    end
  end

  test "the task census also catches update_all with an opaque query" do
    source = """
    defmodule Example do
      def write(id, attrs), do: query(id) |> Repo.update_all(set: attrs)
    end
    """

    for rel <- ["barkpark/tasks.ex", "barkpark/tasks/example.ex"] do
      assert update_all_writers(%{Path.join(@lib, rel) => source}) == ["#{rel} write/2"]
    end
  end

  test "the carriers set :caller_context" do
    assert Keyword.has_key?(
             BarkparkWeb.ScopeHelpers.scope_opts_from_assigns(%{}),
             :caller_context
           )

    assert calls?(fun_body("barkpark_web/live/studio/studio_live/shared.ex", :hook_opts), [
             :scope_opts
           ])

    assert calls?(
             fun_body("barkpark_web/controllers/mutate_controller.ex", :resolve_write_scope),
             [:scope_opts]
           )
  end

  defp pending?({:pending, _, _}), do: true
  defp pending?(_), do: false

  # key => :carries | :drops. A function that forwards its opts parameter to a
  # door becomes a door, until no new one appears. Only files that name a door
  # are parsed.
  defp door_callers(texts) do
    Enum.reduce_while(1..10, {@doors, %{}, %{}}, fn _, {doors, _, asts} ->
      names = doors |> Map.keys() |> Enum.map(&"#{elem(&1, 1)}(") |> Enum.uniq()

      asts =
        for {path, text} <- texts,
            rel = Path.relative_to(path, @lib),
            Enum.any?(names, &String.contains?(text, &1)),
            into: asts,
            do: {rel, Map.get_lazy(asts, rel, fn -> parse(text) end)}

      {doors2, callers} = scan(asts, doors)

      if map_size(doors2) == map_size(doors),
        do: {:halt, callers},
        else: {:cont, {doors2, callers, asts}}
    end)
  end

  defp scan(asts, doors) do
    for {rel, {mod, ast}} <- asts,
        {name, params, body} <- defs(ast),
        rel not in @internal or {rel, name} in @internal_callers,
        {key, args} <- door_calls(body, mod, name, doors),
        reduce: {doors, %{}} do
      {doors, callers} ->
        arg = Enum.at(args, doors[key])
        fwd = arg && forwarded(arg, params, body)
        doors = if fwd, do: Map.put_new(doors, {mod, name}, fwd), else: doors
        v = if fwd != nil or carries?(arg, body, ast), do: :carries, else: :drops
        k = "#{rel} #{name}/#{length(params)} → #{elem(key, 1)}"
        {doors, Map.update(callers, k, v, &if(:drops in [&1, v], do: :drops, else: :carries))}
    end
  end

  # The function's opts carry the caller, or the opts are built by a helper in
  # the same module whose body does (`write_opts(opts)`).
  defp carries?(nil, _body, _ast), do: false

  defp carries?(arg, body, ast) do
    keeps? = fn b -> calls?(b, @carriers) and not trims?(b) end

    keeps?.(body) or
      case arg do
        {f, _, args} when is_atom(f) and is_list(args) ->
          helpers = for {^f, _, b} <- defs(ast), do: b
          helpers != [] and Enum.all?(helpers, keeps?)

        _ ->
          false
      end
  end

  # Calls one of `funs`, keeps `:caller_context` through `Keyword.take/2`, or
  # sets a `caller_context:` key.
  defp calls?(ast, funs) do
    {_, hit} =
      Macro.prewalk(ast, false, fn
        _, true ->
          {nil, true}

        {:caller_context, _} = n, _ ->
          {n, true}

        {{:., _, [{:__aliases__, _, [:Keyword]}, :take]}, _, [_ | _] = args} = n, _ ->
          keys = List.last(args)

          {n, is_list(keys) and :caller_context in keys}

        {{:., _, [{:__aliases__, _, parts}, f]}, _, args} = n, _ when is_list(args) ->
          {n, f in funs and List.last(parts) in @carrier_modules}

        {f, _, args} = n, _ when is_atom(f) and is_list(args) ->
          {n, f in funs}

        n, acc ->
          {n, acc}
      end)

    hit
  end

  # A `Keyword.take/2` that leaves out `:caller_context`, or a drop/delete of
  # it, rebuilds opts without the caller: such a function is not taken on trust.
  defp trims?(body) do
    {_, hit} =
      Macro.prewalk(body, false, fn
        _, true ->
          {nil, true}

        {{:., _, [{:__aliases__, _, [:Keyword]}, :take]}, _, [_ | _] = args} = n, _ ->
          keys = List.last(args)

          {n, not (is_list(keys) and :caller_context in keys)}

        {{:., _, [{:__aliases__, _, [:Keyword]}, f]}, _, [_ | _] = args} = n, _
        when f in [:drop, :delete] ->
          keys = List.last(args)

          {n, keys == :caller_context or (is_list(keys) and :caller_context in keys)}

        n, acc ->
          {n, acc}
      end)

    hit
  end

  defp door_calls(body, mod, name, doors) do
    {_, found} =
      Macro.prewalk(body, [], fn
        {{:., _, [{:__aliases__, _, parts}, f]}, _, args} = c, acc when is_list(args) ->
          key = {to_string(List.last(parts)), f}
          {c, if(Map.has_key?(doors, key), do: [{key, args} | acc], else: acc)}

        {f, _, args} = c, acc when is_atom(f) and is_list(args) ->
          key = {mod, f}
          {c, if(Map.has_key?(doors, key) and f != name, do: [{key, args} | acc], else: acc)}

        n, acc ->
          {n, acc}
      end)

    found
  end

  # The index of the parameter passed on unchanged (`opts` or `[k: v] ++ opts`),
  # or nil when opts are built here or the parameter is rebound first.
  defp forwarded(arg, params, body) do
    var =
      case arg do
        {v, _, c} when is_atom(v) and is_atom(c) -> v
        {:++, _, [_, {v, _, c}]} when is_atom(v) and is_atom(c) -> v
        _ -> nil
      end

    idx = var && Enum.find_index(params, &(param_name(&1) == var))
    if idx != nil and not rebinds?(body, var), do: idx
  end

  defp param_name({:\\, _, [p, _]}), do: param_name(p)
  defp param_name({v, _, c}) when is_atom(v) and is_atom(c), do: v
  defp param_name(_), do: nil

  defp rebinds?(body, var) do
    {_, hit} =
      Macro.prewalk(body, false, fn
        {:=, _, [{^var, _, c}, _]} = n, _ when is_atom(c) -> {n, true}
        n, acc -> {n, acc}
      end)

    hit
  end

  # An update_all whose query names Document or "documents", or is a variable
  # in a function that does.
  defp update_all_writers(texts) do
    for {path, text} <- texts,
        String.contains?(text, "update_all"),
        {_mod, ast} = parse(text),
        {name, params, body} <- defs(ast),
        rel = Path.relative_to(path, @lib),
        update_all_on_documents?(body) or (task_module?(rel) and calls_update_all?(body)),
        uniq: true,
        do: "#{rel} #{name}/#{length(params)}"
  end

  defp task_module?(rel),
    do: rel == "barkpark/tasks.ex" or String.starts_with?(rel, "barkpark/tasks/")

  # Task writers must stay classified even if a helper builds the query.
  defp calls_update_all?(body) do
    Enum.any?(Macro.prewalker(body), fn
      {{:., _, [_, :update_all]}, _, _} -> true
      {:update_all, _, args} when is_list(args) -> true
      _ -> false
    end)
  end

  defp update_all_on_documents?(body) do
    {_, queries} =
      Macro.prewalk(body, [], fn
        {{:., _, [_, :update_all]}, _, [q | _]} = n, acc -> {n, [q | acc]}
        {:|>, _, [q, {{:., _, [_, :update_all]}, _, _}]} = n, acc -> {n, [q | acc]}
        n, acc -> {n, acc}
      end)

    Enum.any?(queries, fn
      {v, _, c} when is_atom(v) and is_atom(c) -> names_documents?(body)
      q -> names_documents?(q)
    end)
  end

  defp names_documents?(ast) do
    {_, hit} =
      Macro.prewalk(ast, false, fn
        _, true -> {nil, true}
        {:__aliases__, _, parts} = n, _ -> {n, List.last(parts) == :Document}
        "documents" = n, _ -> {n, true}
        n, acc -> {n, acc}
      end)

    hit
  end

  defp fun_body(rel, fun) do
    {_mod, ast} = parse(Barkpark.RawFile.read!(Path.join(@lib, rel)))
    for {^fun, _, b} <- defs(ast), do: b
  end

  defp parse(text) do
    {:ok, ast} = Code.string_to_quoted(text)

    mod =
      case ast do
        {:defmodule, _, [{:__aliases__, _, parts} | _]} -> to_string(List.last(parts))
        _ -> nil
      end

    {mod, ast}
  end

  defp defs(ast) do
    {_, acc} =
      Macro.prewalk(ast, [], fn
        {kind, _, [head | body]} = n, acc when kind in [:def, :defp] ->
          {name, params} =
            case head do
              {:when, _, [{nm, _, p} | _]} -> {nm, p || []}
              {nm, _, p} -> {nm, p || []}
            end

          {n, [{name, params, body} | acc]}

        n, acc ->
          {n, acc}
      end)

    acc
  end
end
