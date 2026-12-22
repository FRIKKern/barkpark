defmodule BarkparkWeb.Studio.StudioLive.Handlers.ArrayItems do
  @moduledoc """
  An array item's menu and handle, as the TanStack Studio's
  (`SortableRows.tsx`): Duplicate, Add item before and after, Copy, and a
  move from one place to another (`ArrayItemMenu`, `ArrayItemDialog`).

  THE SAME WAY IN AS THE OLD BUTTONS. Duplicate, the two adds and the move
  are `array_op` presses, like Add, Remove, Move up and Move down. They carry
  the document's mark (`PostIdentity.pressed/3`), and `Handlers.Fields.array_op/2`
  reads the list from the editor's buffer, changes it and saves it through
  the Studio's autosave, with its guards, exactly as before. This module
  only says what the new list is (`apply_op/6`).

    * `duplicate_row`: a copy of the item at `index` after it. A copy of an
      object with a `_key` gets a new one, and so does every keyed row
      inside it (a nested list, an object's list, a rich text's blocks,
      spans and markDefs, with the spans' marks following), so no `_key`
      in the field names two rows; everything else is kept as it is. A
      copy of a reference row is written only for a target of a type the
      member's `to` allows, and keeps `_weak` and `_type` only where the
      member declares them.
    * `insert_row`: a new empty item at `index`, the one Add item makes
      (`Fields.add_row/4`), so it has the same `_key` and `_type` rule (in
      a keyed list of references, `{_key, _type: "reference"}`). In
      a list of strings it is the empty string, the TanStack Studio's
      blank row, so the list stays a list of strings.
    * `move_row`: the item at `index` taken out and put at `to`.

  OPENING THE NEW ITEM. A press with `open=item` that adds an object item
  (Add item, Duplicate, an add before or after) is answered, once its save
  has landed, with the event `desk:item-open`: the array's input path and
  the new item's place. `bp-desk-array-menu.js` opens that item's dialog.

  COPY writes nothing. `desk-item-copy` names the array's path and the
  item's place, and its `_key` in a keyed list (the row with that key is
  copied, wherever a peer's edit put it); the answer is the event
  `desk:field-copied`, the item as a clipboard item
  (`FieldClip.item_copy/5`), which `bp-desk-field-actions.js` writes to the
  clipboard as it writes a field's copy. Only an item of an array the open
  document's schema declares is copied, as the store has it at the press
  (`DocClip.to_copy/1`), as Copy field and Copy document do.
  """
  use Gettext, backend: BarkparkWeb.Gettext

  import Phoenix.LiveView, only: [push_event: 3, put_flash: 3]

  require Logger

  alias Barkpark.Content.DraftId
  alias BarkparkWeb.Components.FieldInputs
  alias BarkparkWeb.Studio.Desk.DocClip
  alias BarkparkWeb.Studio.Desk.FieldClip
  alias BarkparkWeb.Studio.Desk.Refs
  alias BarkparkWeb.Studio.StudioLive
  alias BarkparkWeb.Studio.StudioLive.Handlers.Fields
  alias BarkparkWeb.Studio.StudioLive.Shared
  alias BarkparkWeb.Studio.StudioLive.ViewerClamp

  @open "desk:item-open"
  @copied "desk:field-copied"

  @doc """
  The list after one of this module's actions, or `current` unchanged for
  an index that is not one of its items.
  """
  @spec apply_op(String.t(), list(), integer() | nil, map(), map(), boolean(), term()) :: list()
  def apply_op(action, current, idx, field, params, keyed_parent?, clock \\ nil)

  def apply_op("duplicate_row", current, idx, field, _params, _keyed?, _clock)
      when is_list(current) and idx >= 0 and idx < length(current) do
    item = Enum.at(current, idx)
    List.insert_at(current, idx + 1, item |> rekey() |> ref_copy(ref_member(field, item)))
  end

  def apply_op("insert_row", current, idx, field, params, keyed?, clock)
      when is_list(current) and idx >= 0 and idx <= length(current) do
    case Fields.add_row(current, field, params["member"], keyed?, clock) do
      added when length(added) == length(current) + 1 ->
        List.insert_at(current, idx, blank(typed(List.last(added), field, params["kind"]), field))

      _ ->
        current
    end
  end

  def apply_op("move_row", current, idx, _field, params, _keyed?, _clock)
      when is_list(current) and idx >= 0 and idx < length(current) do
    case Shared.parse_idx(params["to"]) do
      to when to >= 0 and to < length(current) and to != idx ->
        {item, rest} = List.pop_at(current, idx)
        List.insert_at(rest, to, item)

      _ ->
        current
    end
  end

  def apply_op(_action, current, _idx, _field, _params, _keyed?, _clock), do: current

  # A new item of the type chosen in "Add item...": the member's type select
  # (`options.typeField`) set to one of its own options; anything else is
  # not set.
  defp typed(row, %{"of" => %{"options" => %{"typeField" => name}} = of}, kind)
       when is_map(row) and is_binary(name) and is_binary(kind) do
    select = Enum.find(List.wrap(of["fields"]), &match?(%{"name" => ^name}, &1))
    kinds = Barkpark.Content.SelectOptions.values((select || %{})["options"])
    if kind in kinds, do: Map.put(row, name, kind), else: row
  end

  defp typed(row, _field, _kind), do: row

  # A copy of a reference row keeps `_weak` only where the member declares
  # the reference weak, and `_type` only when it names the member (#26340
  # review): a copy never carries a key the field does not allow.
  defp ref_copy(%{} = copy, %{} = member) do
    copy
    |> then(&if(member["weak"] == true, do: &1, else: Map.delete(&1, "_weak")))
    |> then(&if(&1["_type"] in ref_type_names(member), do: &1, else: Map.delete(&1, "_type")))
  end

  defp ref_copy(copy, _member), do: copy

  defp ref_type_names(member), do: Enum.filter(["reference", member["name"]], &is_binary/1)

  # The reference member a row of `field` is, or nil when the row is no
  # reference: the single `of`, or in a list of members the one its `_type`
  # names (a bare id is the list's one reference member).
  @doc false
  def ref_member(%{"of" => %{"type" => "reference"} = of}, _row), do: of

  def ref_member(%{"of" => members}, row) when is_list(members) do
    member =
      case row do
        %{"_type" => type} -> Barkpark.Content.Forms.member_for(members, type)
        id when is_binary(id) -> Enum.find(members, &match?(%{"type" => "reference"}, &1))
        _ -> nil
      end

    if match?(%{"type" => "reference"}, member), do: member
  end

  def ref_member(_field, _row), do: nil

  defp blank(nil, %{"of" => %{"type" => type}}) when type in ["string", "text"], do: ""
  defp blank(row, _field), do: row

  # A copy keeps everything but its `_key`s. The copy and every keyed row
  # inside it, at any depth (a list in it, an object in it, a rich text's
  # blocks, spans and markDefs), get fresh ones, so no `_key` in the field
  # names two rows (task-26571dd8ab2894be). A block's spans name its
  # markDefs by key in `marks`; they follow.
  defp rekey(%{} = item) do
    item = item |> Map.new(fn {k, v} -> {k, rekey(v)} end) |> remark(Map.get(item, "markDefs"))

    if Map.has_key?(item, "_key"),
      do: Map.put(item, "_key", StudioLive.Path.new_key()),
      else: item
  end

  defp rekey(list) when is_list(list), do: Enum.map(list, &rekey/1)
  defp rekey(value), do: value

  # `block` with its markDefs re-keyed: each span's `marks` names the new
  # key of the markDef it named (`old`, the block's markDefs before), and
  # keeps a decorator (`strong`, `em`) as it is.
  defp remark(%{"markDefs" => defs, "children" => spans} = block, old)
       when is_list(defs) and is_list(old) and is_list(spans) do
    new =
      for {%{"_key" => was}, %{"_key" => now}} <- Enum.zip(old, defs), into: %{}, do: {was, now}

    Map.put(block, "children", Enum.map(spans, &span_marks(&1, new)))
  end

  defp remark(item, _old), do: item

  defp span_marks(%{"marks" => marks} = span, new) when is_list(marks),
    do: Map.put(span, "marks", Enum.map(marks, &Map.get(new, &1, &1)))

  defp span_marks(span, _new), do: span

  @doc """
  `Fields.array_op/2`, then, for a press that asked for it (`open=item`)
  and added an item whose save landed, the event that opens the new item.
  """
  def array_op(%{"action" => "duplicate_row"} = params, socket) do
    if duplicable?(params, socket),
      do: written(params, socket),
      else: {:noreply, put_flash(socket, :error, not_allowed())}
  end

  def array_op(params, socket), do: written(params, socket)

  defp written(params, socket) do
    before = list_at(socket, params)
    {:noreply, socket} = Fields.array_op(params, socket)

    case opened(params, before, list_at(socket, params), socket) do
      nil -> {:noreply, socket}
      at -> {:noreply, push_event(socket, @open, %{path: params["path"], index: at})}
    end
  end

  # DUPLICATE STAYS INSIDE `to` (#26340 review). A copy of a reference row
  # is a new reference: it is written only when its target is read here
  # and is of a type the member's `to` names (any type, when `to` names
  # none). A target that cannot be read, or of another type (the field's
  # `to` narrowed since it was stored), is refused, and nothing is written.
  # An empty row, and any row that is no reference, is copied as before.
  defp duplicable?(params, socket) do
    with {%{} = field, [_ | _] = path} <- Fields.array_target(params, socket),
         list when is_list(list) <-
           StudioLive.list_value_at(socket.assigns[:editor_form] || %{}, path),
         idx when is_integer(idx) and idx >= 0 and idx < length(list) <-
           Fields.press_idx(
             "duplicate_row",
             list,
             Shared.parse_idx(params["index"]),
             params["key"],
             params
           ),
         row = Enum.at(list, idx),
         %{} = member <- ref_member(field, row),
         id when is_binary(id) and id != "" <- FieldInputs.reference_id(row) do
      allowed_target?(member, id, socket.assigns)
    else
      _ -> true
    end
  end

  defp not_allowed,
    do: gettext("Not duplicated: this field may not point at that document.")

  defp allowed_target?(_member, _id, %{dataset: dataset}) when not is_binary(dataset),
    do: false

  defp allowed_target?(member, id, assigns) do
    case Refs.type_of(id, assigns.dataset, assigns[:scope] || []) do
      type when is_binary(type) ->
        types = FieldInputs.reference_types(member)
        types == [] or type in types

      _ ->
        false
    end
  end

  # Where the new item is, when this press added one and it is saved.
  defp opened(%{"open" => "item", "action" => action} = params, before, now, socket)
       when is_list(before) and is_list(now) and length(now) == length(before) + 1 do
    if socket.assigns[:save_status] == "Saved", do: place(action, params, before)
  end

  defp opened(_params, _before, _now, _socket), do: nil

  # The press's row, by `_key` as the write found it (`Fields.press_idx/5`).
  defp place("add_row", _params, before), do: length(before)
  defp place("duplicate_row", params, before), do: (i = at(params, before)) && i + 1
  defp place("insert_row", params, before), do: at(params, before)
  defp place(_action, _params, _before), do: nil

  defp at(%{"action" => action} = params, before),
    do: Fields.press_idx(action, before, Shared.parse_idx(params["index"]), params["key"], params)

  # The list the press names, as the editor's buffer holds it; nil when the
  # path names no array of the open document.
  defp list_at(socket, params) do
    case key_path(socket, params) do
      nil -> nil
      {_field, path} -> StudioLive.list_value_at(socket.assigns[:editor_form] || %{}, path)
    end
  end

  defp key_path(socket, params) do
    case StudioLive.parse_path(params["path"] || "") do
      [] ->
        nil

      path ->
        case Shared.find_field_by_path(socket, path) do
          %{"type" => type} = field when type in ["arrayOf", "array"] -> {field, path}
          _ -> nil
        end
    end
  end

  @doc """
  The item's Copy: answered with `desk:field-copied` for the field the
  browser named (`field`, its echo), or nothing when the press names no
  item of an array of the open document.
  """
  def copy(params, socket) do
    if is_map(socket.assigns[:editor_doc]) do
      case fresh_viewer(socket) do
        {:ok, viewer} -> copy_for_viewer(params, socket, viewer)
        :error -> {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  @doc false
  def copy_for_viewer(%{"field" => echo, "index" => index} = params, socket, viewer)
      when is_binary(echo) do
    with %{editor_doc: %{}} = assigns <- DocClip.to_copy(socket),
         {field, path} <- key_path(socket, params),
         doc =
           ViewerClamp.for_viewer(DocClip.shown_doc(assigns), assigns[:editor_schema], viewer),
         content = doc.content || %{},
         list when is_list(list) <- StudioLive.list_value_at(content, path),
         idx when is_integer(idx) <- copy_idx(list, Shared.parse_idx(index), params["key"]),
         true <- idx >= 0 and idx < length(list) do
      id = DraftId.published_id(to_string(doc.doc_id))
      name = Enum.join(Enum.filter(path, &is_binary/1), ".")

      answer =
        field
        |> Map.put("name", name)
        |> FieldClip.item_copy(
          Enum.at(list, idx),
          idx,
          id,
          socket.assigns[:editor_type],
          segments(content, path)
        )
        |> Map.put(:field, echo)

      {:noreply, push_event(socket, @copied, answer)}
    else
      %{editor_doc: nil} ->
        gone = %{field: echo, empty: gettext("The document is no longer there")}
        {:noreply, push_event(socket, @copied, gone)}

      _ ->
        {:noreply, socket}
    end
  end

  def copy_for_viewer(_params, socket, _viewer), do: {:noreply, socket}

  # The array's path as Sanity's segments (#26963): `["seo", "links"]`, not
  # `"seo.links"`; a parent item named by its `_key` where it has one, as
  # Sanity names it, else by its place.
  defp segments(form, path), do: segments(form, path, [])

  defp segments(_at, [], acc), do: Enum.reverse(acc)

  defp segments(at, [i | rest], acc) when is_integer(i) do
    row = if is_list(at), do: Enum.at(at, i)

    step =
      case row do
        %{"_key" => key} when is_binary(key) and key != "" -> %{"_key" => key}
        _ -> i
      end

    segments(row, rest, [step | acc])
  end

  defp segments(at, [name | rest], acc),
    do: segments(if(is_map(at), do: Map.get(at, name)), rest, [name | acc])

  # The item Copy names: by its `_key` in a keyed list, as Remove and
  # Duplicate name theirs (`Fields.press_idx/5`), so a peer's insert above it
  # does not copy its neighbour; none when no row holds that key any more.
  # A keyless row, or a key two rows share, goes by the index.
  defp copy_idx(list, idx, key) when is_binary(key) and key != "" do
    case for({%{"_key" => ^key}, j} <- Enum.with_index(list), do: j) do
      [j] -> j
      [] -> nil
      _ -> idx
    end
  end

  defp copy_idx(_list, idx, _key), do: idx

  defp fresh_viewer(socket) do
    {:ok, ViewerClamp.viewer(socket)}
  rescue
    e in [DBConnection.ConnectionError, Postgrex.Error] ->
      Logger.warning(
        "desk item copy: viewer not asked, the store failed: " <> Exception.message(e)
      )

      :error
  end
end
