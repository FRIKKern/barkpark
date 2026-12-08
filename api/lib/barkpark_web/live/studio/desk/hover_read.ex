defmodule BarkparkWeb.Studio.Desk.HoverRead do
  @moduledoc """
  The reads a hovered row runs ahead of its click (`DeskLive`'s `warm`), and
  the document a hovered document row hands the editor (task-9ab81c8272e0aa6b,
  `/papers/desk-schema-skeleton` S2).

  `warm` maps a pane's data key (`PaneComponent.data_key/3`) to
  `{:reading, hovered_at}` while its read is out, then to `{data, hovered_at}`.
  A read is kept 30 s from the hover, for 8 panes at most. The page runs one
  at a time: `DeskLive` holds the latest hover behind the read that is out.

  A document row's read also carries the document and its draft as the
  editor reads them (`:editor_doc`, `{key, {type, id}, fetched}`, where `key`
  is the desk's `EditorBuild.key/3` at the hover). The click hands it to the
  Studio's walk (`EditorBuild.opts/3` → `PaneBuilder`'s `:kept_docs`) when
  the key still matches, so the editor load runs no document read of its own.
  Only the one load a click starts takes it (`for_load/2`: `DeskLive` names
  that load's document in `desk_kept_for` while it runs, and clears it), never
  a rebuild after a write of the page's own (publish, discard). No document
  is kept for the document the editor has open (`landed/5`).
  It is dropped the moment the page hears its document changed (`drop_doc/2`,
  a read still out then is dropped when it lands), and once an editor load
  has used it (`used/2`).
  """

  @ttl_ms 30_000
  @cap 8

  @doc "A kept entry the panes may still take: a read still out always is."
  def fresh?({:reading, _hovered}, _now), do: true
  def fresh?({_data, at}, now), do: now - at < @ttl_ms

  @doc "The read for this entry is still out."
  def reading?(entry), do: match?({:reading, _hovered}, entry)

  @doc """
  The read kept for `key`, as a pane takes it (no editor document), or nil.
  Only for the viewer it was read for (`:viewer`, `ViewerClamp.viewer/1` at
  the hover): a seat cut after the hover leaves a writer's raw read here, and
  the pane, now drawn for a viewer, reads for itself (task-27aec1c173c4e45d).
  """
  def pane_data(warm, key, viewer) do
    case warm[key] do
      {%{} = data, at} ->
        if fresh?({data, at}, now()) and Map.get(data, :viewer) == viewer,
          do: Map.drop(data, [:editor_doc, :viewer])

      _ ->
        nil
    end
  end

  @doc """
  The read for `key` landed, with the desk's key at its hover. Kept only if
  it is still marked out: dropped while out (a save), it may predate the save.
  The document `editing` (the open editor's `{dataset, type, id}`) keeps no
  editor read: the editor's own writes are not heard as changes in time.
  """
  def landed(warm, key, build_key, data, editing) do
    now = now()

    case warm[key] do
      {:reading, hovered} ->
        warm
        |> Map.put(key, {stamp(data, build_key, editing), hovered})
        |> Enum.filter(fn {_key, entry} -> fresh?(entry, now) end)
        |> Enum.sort_by(
          fn {_key, entry} -> if reading?(entry), do: now, else: elem(entry, 1) end,
          :desc
        )
        |> Enum.take(@cap)
        |> Map.new()

      _ ->
        warm
    end
  end

  @doc "The document `doc_id` changed: every read kept of it goes, one still out too."
  def drop_doc(warm, doc_id) when is_binary(doc_id) do
    pane = "doc:" <> Barkpark.Content.published_id(doc_id)
    Map.reject(warm, fn {key, _entry} -> match?({^pane, _type, _dataset, _filter}, key) end)
  end

  def drop_doc(warm, _doc_id), do: warm

  @doc "An editor load used the document `{type, id}`: its kept read serves no second one."
  def used(warm, {_dataset, type, id}) do
    Map.new(warm, fn
      {key, {%{editor_doc: {_key, {^type, ^id}, _fetched}} = data, at}} ->
        {key, {Map.delete(data, :editor_doc), at}}

      entry ->
        entry
    end)
  end

  def used(warm, _target), do: warm

  @doc """
  The kept document for the load a click started (`desk_kept_for`), under
  `build_key`, as `PaneBuilder` takes it; `%{}` for every other load.
  """
  def for_load(%{desk_kept_for: {_dataset, type, id}, warm: warm}, build_key),
    do: Map.take(docs(warm, build_key), [{type, id}])

  def for_load(_assigns, _build_key), do: %{}

  @doc "When the read `for_load/2` hands this load was taken (its hover); nil when none."
  def served_at(%{desk_kept_for: {_dataset, type, id}, warm: warm}, build_key) do
    case kept(warm, build_key) do
      %{{^type, ^id} => {_fetched, at}} -> at
      _none -> nil
    end
  end

  def served_at(_assigns, _build_key), do: nil

  @doc """
  The kept documents read under `build_key`, by `{type, id}`. A document
  hovered in more than one list hands its latest read, the one
  `served_at/2` dates (task-9a702282b674013d).
  """
  def docs(warm, build_key),
    do: Map.new(kept(warm, build_key), fn {doc_key, {fetched, _at}} -> {doc_key, fetched} end)

  defp kept(warm, build_key) do
    now = now()

    for {_key, {%{editor_doc: {^build_key, doc_key, fetched}}, at} = entry} <- warm,
        fresh?(entry, now),
        reduce: %{} do
      acc ->
        case acc do
          %{^doc_key => {_other, later}} when later >= at -> acc
          _ -> Map.put(acc, doc_key, {fetched, at})
        end
    end
  end

  defp stamp(%{editor_doc: {{type, id}, _fetched}} = data, _build_key, {_dataset, type, id}),
    do: Map.delete(data, :editor_doc)

  defp stamp(%{editor_doc: {doc_key, fetched}} = data, build_key, _editing),
    do: %{data | editor_doc: {build_key, doc_key, fetched}}

  defp stamp(data, _build_key, _editing), do: Map.delete(data, :editor_doc)

  defp now, do: System.monotonic_time(:millisecond)
end
