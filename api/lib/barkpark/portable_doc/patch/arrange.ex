defmodule Barkpark.PortableDoc.Patch.Arrange do
  @moduledoc """
  The four arrangement verbs of Agility's seam 2 (`docs/SEAMS.md`): `place`,
  `relate`, `unrelate` and `pin-frame`, each acting on one section's
  `layout`. A port of Agility's `src/ops/place.js` `applyOp`, so both engines
  write the same layout and refuse the same ops; `Barkpark.PortableDoc.Patch`
  dispatches to it.

  | `"op"`      | Keys                                                         |
  | ----------- | ------------------------------------------------------------ |
  | `place`     | `section`, `frame`, `id`, `area` (`null` takes the place out), optional `z`, `focal` (`null` takes them out), `derived` (the boxes of a derived frame) |
  | `relate`    | `section`, `relation`, optional `at` (default: the end)      |
  | `unrelate`  | `section`, `index`                                           |
  | `pin-frame` | `section`, `frame`, `pin` (`{by, reason}`, or `null` to unpin), optional `places` |

  `place` on a derived frame writes `derived` as the frame's places first, so
  the frame is pinned and nothing jumps (seam 2 rule 1). `pin-frame` with
  `pin: null` takes the places out too, so the frame is derived again (rule 2).

  In Agility an op acts on the one section it is handed; here `section` names
  it, at any depth. Errors, in Patch's shapes:

  - no `section` string, a `place` without a string `id`, or a `pin` that is
    neither an object nor `null`: `{:invalid_op, op}`;
  - no block `section`: `{:block_not_found, section, verb}`;
  - every other refusal Agility makes (no layout, no such frame, a derived
    frame without its boxes, an index outside the list, no relation list, or
    a result with a seam 1 finding the section did not have,
    `Barkpark.PortableDoc.Patch.Seam1`): `{:constraint, message, verb}` with
    Agility's message.
  """

  alias Barkpark.PortableDoc.Patch
  alias Barkpark.PortableDoc.Patch.Js
  alias Barkpark.PortableDoc.Patch.Seam1

  @verbs ~w(place relate unrelate pin-frame)

  @doc "The four verbs."
  def verbs, do: @verbs

  @doc "Apply one arrangement op to a block list."
  @spec apply(Patch.blocks(), Patch.op()) :: {:ok, Patch.blocks()} | Patch.error()
  def apply(blocks, %{"op" => verb, "section" => section} = op) when is_binary(section) do
    case Patch.update_block(blocks, section, &arrange(&1, verb, op)) do
      :not_found -> {:error, {:block_not_found, section, verb}}
      result -> result
    end
  end

  def apply(_blocks, op), do: {:error, {:invalid_op, op}}

  defp arrange(section, verb, op) do
    with {:ok, layout} <- layout_of(section, verb),
         {:ok, next_layout} <- verb(verb, layout, op) do
      next = Map.put(section, "layout", next_layout)
      before = MapSet.new(Seam1.findings(section), &key/1)

      case Enum.reject(Seam1.findings(next), &MapSet.member?(before, key(&1))) do
        [] -> {:ok, next}
        [fault | _] -> refuse(verb, "#{verb} would break seam 1: #{fault.message}")
      end
    end
  end

  defp layout_of(%{"layout" => layout}, _verb) when is_map(layout), do: {:ok, layout}
  defp layout_of(_section, verb), do: refuse(verb, "the section has no layout to arrange")

  defp key(%{code: code, path: path}), do: {code, path}

  # ── place ──────────────────────────────────────────────────────────────────

  defp verb("place", layout, op) do
    with {:ok, name, frame} <- frame_of(layout, op, "place"),
         {:ok, id} <- place_id(op) do
      area = fetch(op, "area")

      if Seam1.pinned?(frame),
        do: place_pinned(layout, name, frame, id, area, op),
        else: place_derived(layout, name, frame, id, area, op)
    end
  end

  defp verb("relate", layout, op) do
    with {:ok, list} <- relations_of(layout, "relate") do
      at = if fetch(op, "at") in [:undefined, nil], do: length(list), else: op["at"]

      if Js.integer?(at) and at >= 0 and at <= length(list) do
        relation = Map.get(op, "relation")
        {:ok, Map.put(layout, "relations", List.insert_at(list, Js.to_integer(at), relation))}
      else
        refuse(
          "relate",
          "#{Js.str(at)} is not a place in the relation list (0..#{length(list)})"
        )
      end
    end
  end

  defp verb("unrelate", layout, op) do
    with {:ok, list} <- relations_of(layout, "unrelate") do
      index = fetch(op, "index")

      if Js.integer?(index) and index >= 0 and index < length(list) do
        {:ok, Map.put(layout, "relations", List.delete_at(list, Js.to_integer(index)))}
      else
        refuse(
          "unrelate",
          "#{Js.str(index)} is not a relation of this section (0..#{length(list) - 1})"
        )
      end
    end
  end

  defp verb("pin-frame", layout, op) do
    with {:ok, name, frame} <- frame_of(layout, op, "pin-frame"),
         {:ok, pin} <- pin(op) do
      places =
        case {fetch(op, "places"), pin} do
          {:undefined, nil} -> nil
          {:undefined, _pin} -> fetch(frame, "places")
          {given, _pin} -> given
        end

      if places == :undefined do
        refuse("pin-frame", "#{name} is derived: pinning it needs its boxes")
      else
        frame =
          frame
          |> Map.drop(["pin", "places"])
          |> put_unless_nil("pin", pin)
          |> put_unless_nil("places", places)

        {:ok, put_frame(layout, name, frame)}
      end
    end
  end

  defp place_derived(layout, name, frame, id, area, op) do
    derived = Map.get(op, "derived")

    cond do
      not is_map(derived) ->
        refuse("place", "#{name} is derived: place needs its boxes")

      area == nil ->
        refuse("place", "#{name} is derived: it has no place to take out")

      true ->
        {:ok, put_frame(layout, name, Map.put(frame, "places", write(derived, id, op)))}
    end
  end

  defp place_pinned(layout, name, %{"places" => places} = frame, id, nil, _op) do
    if is_map(places[id]),
      do: {:ok, put_frame(layout, name, %{frame | "places" => Map.delete(places, id)})},
      else: refuse("place", "#{id} has no place in #{name} to take out")
  end

  defp place_pinned(layout, name, %{"places" => places} = frame, id, _area, op),
    do: {:ok, put_frame(layout, name, %{frame | "places" => write(places, id, op)})}

  # Agility's `write`: one place, keeping the fields the op leaves out. An absent
  # `z` keeps the old one, a `null` one drops it; `focal: null` drops the focal.
  # An absent `area` is written absent, as JSON drops an undefined one.
  defp write(places, id, op) do
    old = if is_map(places[id]), do: places[id], else: %{}
    rest = Map.drop(old, ["area", "z"])

    z =
      case fetch(op, "z") do
        :undefined -> fetch(old, "z")
        z -> z
      end

    rest =
      case fetch(op, "focal") do
        :undefined -> rest
        nil -> Map.delete(rest, "focal")
        focal -> Map.put(rest, "focal", focal)
      end

    place =
      rest
      |> put_unless_absent("area", fetch(op, "area"))
      |> put_unless_nil("z", if(z == :undefined, do: nil, else: z))

    Map.put(places, id, place)
  end

  # ── helpers ────────────────────────────────────────────────────────────────

  defp frame_of(layout, op, verb) do
    name = Map.get(op, "frame")
    frames = layout["frames"]
    frame = if is_map(frames) and is_binary(name), do: frames[name]

    if is_map(frame),
      do: {:ok, name, frame},
      else: refuse(verb, "#{Js.str(fetch(op, "frame"))} is not a frame of this section")
  end

  defp place_id(%{"id" => id}) when is_binary(id), do: {:ok, id}
  defp place_id(op), do: {:error, {:invalid_op, op}}

  defp pin(%{"pin" => nil}), do: {:ok, nil}
  defp pin(%{"pin" => pin}) when is_map(pin), do: {:ok, pin}
  defp pin(op), do: {:error, {:invalid_op, op}}

  defp relations_of(%{"relations" => list}, _verb) when is_list(list), do: {:ok, list}
  defp relations_of(_layout, verb), do: refuse(verb, "the section has no relation list")

  defp put_frame(layout, name, frame), do: put_in(layout, ["frames", name], frame)

  defp fetch(map, key) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> :undefined
    end
  end

  defp put_unless_nil(map, _key, nil), do: map
  defp put_unless_nil(map, key, value), do: Map.put(map, key, value)

  defp put_unless_absent(map, _key, :undefined), do: map
  defp put_unless_absent(map, key, value), do: Map.put(map, key, value)

  defp refuse(verb, message), do: {:error, {:constraint, message, verb}}
end
