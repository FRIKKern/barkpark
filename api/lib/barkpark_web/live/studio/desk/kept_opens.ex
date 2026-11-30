defmodule BarkparkWeb.Studio.Desk.KeptOpens do
  @moduledoc """
  The last few documents the desk's editor opened, kept so that opening one
  again reads nothing (task-9ab81c8272e0aa6b, `/papers/desk-schema-skeleton`
  S3).

  When a click's editor load lands (`DeskLive`'s `:desk_edit`), the document
  and its draft it read (`editor_doc`, `editor_is_draft`,
  `editor_has_published`, exactly what `PaneBuilder` fetched) are kept under
  the desk's key at that load (`EditorBuild.key/3`). When the editor leaves
  the document, the read is kept on only if the editor still holds the same
  read: a save, a publish or a discard by this page moved its `rev` or its
  state, and the read goes. A read kept that way serves the next click's
  load of that document (`for_load/2`, the same one-shot `desk_kept_for` as
  `HoverRead`) if the key still matches, within 30 s of the read itself
  (`read_at`). A load a kept read served keeps that read's time, so toggling
  between documents never makes an old read young again (review round 1).

  A kept read goes the moment the page hears its document changed
  (`drop_doc/2`), open or left: one whose editor was open when it changed is
  read again. At most 8 are kept; the oldest opened goes first.
  """

  @ttl_ms 30_000
  @cap 8

  @typedoc "`{type, id}` → the read, when it was read, the desk's key, the open's order and the leave."
  @type t :: %{optional({String.t(), String.t()}) => map()}

  @doc """
  The editor just loaded `{dataset, type, id}` from `fetched` under
  `build_key`; the store was read for it at `read_at` (now, or the time of the
  kept read that served the load: `served_at/2`, `HoverRead.served_at/2`).
  """
  def opened(
        kept,
        {_dataset, type, id},
        {%{}, _draft?, _published?} = fetched,
        build_key,
        read_at
      ) do
    kept
    |> Map.put({type, id}, %{
      fetched: fetched,
      read_at: read_at,
      key: build_key,
      seq: System.unique_integer([:monotonic]),
      left_at: nil
    })
    |> cap()
  end

  def opened(kept, _target, _fetched, _build_key, _read_at), do: kept

  @doc """
  The editor left `{dataset, type, id}`, holding `held` (its `{editor_doc,
  is_draft, has_published}` then). Kept on only when that is still the read
  it opened with.
  """
  def left(kept, {_dataset, type, id}, held) do
    case kept[{type, id}] do
      %{fetched: fetched, left_at: nil} = entry ->
        if same?(fetched, held),
          do: Map.put(kept, {type, id}, %{entry | left_at: now()}),
          else: Map.delete(kept, {type, id})

      _ ->
        kept
    end
  end

  def left(kept, _target, _held), do: kept

  @doc "The document `doc_id` changed: its kept read goes."
  def drop_doc(kept, doc_id) when is_binary(doc_id) do
    id = Barkpark.Content.published_id(doc_id)
    Map.reject(kept, fn {{_type, kept_id}, _entry} -> kept_id == id end)
  end

  def drop_doc(kept, _doc_id), do: kept

  @doc """
  The kept read for the load a click started (`desk_kept_for`), under
  `build_key`, as `PaneBuilder` takes it; `%{}` for every other load.
  """
  def for_load(assigns, build_key) do
    case served(assigns, build_key) do
      %{fetched: fetched} ->
        %{{elem(assigns.desk_kept_for, 1), elem(assigns.desk_kept_for, 2)} => fetched}

      nil ->
        %{}
    end
  end

  @doc "When the read `for_load/2` hands this load was read; nil when it hands none."
  def served_at(assigns, build_key) do
    case served(assigns, build_key) do
      %{read_at: at} -> at
      nil -> nil
    end
  end

  defp served(%{desk_kept_for: {_dataset, type, id}, desk_opened: kept}, build_key) do
    case kept[{type, id}] do
      %{key: ^build_key, left_at: left, read_at: read} = entry when is_integer(left) ->
        if now() - read < @ttl_ms, do: entry

      _ ->
        nil
    end
  end

  defp served(_assigns, _build_key), do: nil

  # The same document, the same revision, the same draft and published state.
  defp same?({doc, draft?, published?}, {held, draft?, published?}) when is_map(held),
    do: held.doc_id == doc.doc_id and held.rev == doc.rev and held.updated_at == doc.updated_at

  defp same?(_fetched, _held), do: false

  defp cap(kept) when map_size(kept) <= @cap, do: kept

  defp cap(kept) do
    {oldest, _entry} = Enum.min_by(kept, fn {_key, entry} -> entry.seq end)
    cap(Map.delete(kept, oldest))
  end

  @doc false
  def now, do: System.monotonic_time(:millisecond)
end
