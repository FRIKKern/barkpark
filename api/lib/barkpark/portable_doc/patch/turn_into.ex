defmodule Barkpark.PortableDoc.Patch.TurnInto do
  @moduledoc """
  `turn-into`: an acknowledged conversion of one block into another type (seam 2
  rule 3). A port of Agility's `src/ops/turn-into.js` and the conversion
  contracts in `src/model/contracts.js`; `Barkpark.PortableDoc.Patch`
  dispatches to it.

      {"op": "turn-into", "id": "b9", "type": "quote",
       "map": {"content": "content"}, "drops": ["align"]}

  Each type with a contract declares the fields a conversion may write and the
  binding modes it carries. `map` copies source paths (dotted, `a.b`) to
  declared target paths; `binding` carries over when both types share its
  mode. Every other stored field is lost, and `drops` must list exactly those
  losses, sorted, or the op is refused. The new block is
  `{id, type, …mapped fields}`.

  `id` names the block anywhere in the tree. An optional `section` narrows it,
  as in Agility, to a direct child of that section. Errors, in Patch's shapes:

  - `id` not a non-empty string: `{:invalid_op, op}`;
  - no such block (or no such section): `{:block_not_found, id, "turn-into"}`;
  - the id on more than one block: `{:duplicate_id, id, "turn-into"}`;
  - a template-locked block, or a block holding one that the conversion would
    drop, change or move: `{:locked_block, locked_id, "turn-into"}`;
  - a type with no contract, an unsafe or missing `map` path, or a `drops` that
    is not the loss ledger: `{:constraint, message, "turn-into"}` with
    Agility's message.
  """

  alias Barkpark.PortableDoc.Patch

  @contracts %{
    "heading" => {~w(heading text content level align label), ~w(text)},
    "paragraph" => {~w(text content align), ~w(text rich)},
    "figure" => {~w(caption child src alt width height fit crop), ~w(media)},
    "image" => {~w(src alt width height), ~w(media)},
    "action" => {~w(href label priority size style), ~w(link)},
    "quote" => {~w(attribution cite text content), ~w(text rich)},
    "callout" => {~w(title tone text content slots.body collapsed collapsible), ~w(text rich)},
    "cards" => {~w(items slots.title slots.body slots.media slots.action), []}
  }

  @reserved ~w(id type binding)
  @unsafe ~w(__proto__ constructor prototype)
  @segment ~r/\A[a-zA-Z_][a-zA-Z0-9_-]*\z/
  @verb "turn-into"
  @map_shape "map must be an object of source and destination paths"

  @doc "The block types with a conversion contract."
  def types, do: @contracts |> Map.keys() |> Enum.sort()

  @doc "Apply one `turn-into` op to a block list."
  @spec apply(Patch.blocks(), Patch.op()) :: {:ok, Patch.blocks()} | Patch.error()
  def apply(blocks, %{"id" => id} = op) when is_binary(id) and id != "" do
    cond do
      Patch.id_count(blocks, id) > 1 -> {:error, {:duplicate_id, id, @verb}}
      Patch.locked_at_id?(blocks, id) -> {:error, {:locked_block, id, @verb}}
      true -> convert_in(blocks, id, op)
    end
  end

  def apply(_blocks, op), do: {:error, {:invalid_op, op}}

  defp convert_in(_blocks, _id, %{"section" => section} = op) when not is_binary(section),
    do: {:error, {:invalid_op, op}}

  defp convert_in(blocks, id, %{"section" => section} = op) do
    result =
      Patch.update_block(blocks, section, fn
        %{"blocks" => children} = parent when is_list(children) ->
          case Enum.find_index(children, &match?(%{"id" => ^id}, &1)) do
            nil ->
              {:error, {:block_not_found, id, @verb}}

            index ->
              with {:ok, block} <- convert(Enum.at(children, index), op),
                   do: {:ok, %{parent | "blocks" => List.replace_at(children, index, block)}}
          end

        _not_a_parent ->
          {:error, {:block_not_found, id, @verb}}
      end)

    if result == :not_found, do: {:error, {:block_not_found, id, @verb}}, else: result
  end

  defp convert_in(blocks, id, op) do
    case Patch.update_block(blocks, id, &convert(&1, op)) do
      :not_found -> {:error, {:block_not_found, id, @verb}}
      result -> result
    end
  end

  defp convert(block, op) do
    with {:ok, fields, drops} <- plan(block, Map.get(op, "type"), Map.get(op, "map", %{})) do
      if Map.get(op, "drops") == drops,
        do: keep_locks(block, Map.merge(fields, %{"id" => block["id"], "type" => op["type"]})),
        else: refuse("turn-into needs the exact sorted loss ledger")
    end
  end

  # A locked block nested in the converted one must survive unchanged, in place.
  defp keep_locks(block, next) do
    case Patch.lost_locked_descendant(block, next) do
      nil -> {:ok, next}
      {:lost, locked_id} -> {:error, {:locked_block, locked_id, @verb}}
    end
  end

  # contracts.js `planTurnInto`: the mapped fields, the carried binding and the
  # sorted loss ledger.
  defp plan(block, target_type, map) do
    with {:ok, {_fields, source_modes}} <- contract(block["type"], "source"),
         {:ok, {target_fields, target_modes}} <- contract(target_type, "target"),
         :ok <- if(is_map(map), do: :ok, else: refuse(@map_shape)),
         {:ok, fields, kept} <- map_fields(block, map, target_fields) do
      {fields, kept} =
        if Map.has_key?(block, "binding") and
             carries_binding?(block["binding"], source_modes, target_modes),
           do: {Map.put(fields, "binding", block["binding"]), MapSet.put(kept, "binding")},
           else: {fields, kept}

      {:ok, fields, block |> losses(kept, "") |> Enum.sort()}
    end
  end

  defp contract(type, side) do
    case is_binary(type) and Map.fetch(@contracts, type) do
      {:ok, contract} -> {:ok, contract}
      _none -> refuse("the #{side} block type has no conversion contract")
    end
  end

  defp map_fields(block, map, target_fields) do
    map
    |> Enum.sort()
    |> Enum.reduce_while({:ok, %{}, MapSet.new(~w(id type)), MapSet.new()}, fn {from, to},
                                                                               {:ok, fields, kept,
                                                                                written} ->
      with {:ok, parts} <- safe_source(from, to, target_fields, written),
           {:ok, value} <- read(block, parts) do
        {:cont,
         {:ok, write(fields, String.split(to, "."), value), MapSet.put(kept, from),
          MapSet.put(written, to)}}
      else
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, fields, kept, _written} -> {:ok, fields, kept}
      error -> error
    end
  end

  defp safe_source(from, to, target_fields, written) do
    parts = path_parts(from)

    if parts == nil or hd(parts) in @reserved or to not in target_fields or
         MapSet.member?(written, to),
       do: refuse("map needs a safe source and a unique path declared by the target"),
       else: {:ok, parts}
  end

  defp path_parts(path) when is_binary(path) do
    parts = String.split(path, ".")
    if Enum.all?(parts, &(Regex.match?(@segment, &1) and &1 not in @unsafe)), do: parts
  end

  defp path_parts(_path), do: nil

  defp read(value, []), do: {:ok, value}

  defp read(value, [part | rest]) when is_map(value) do
    case Map.fetch(value, part) do
      {:ok, next} -> read(next, rest)
      :error -> refuse("each mapped source path must name an existing field")
    end
  end

  defp read(_value, _parts), do: refuse("each mapped source path must name an existing field")

  defp write(fields, [leaf], value), do: Map.put(fields, leaf, value)

  defp write(fields, [key | rest], value),
    do: Map.put(fields, key, write(Map.get(fields, key, %{}), rest, value))

  defp carries_binding?(%{} = binding, source, target) do
    field_ok? = path_parts(Map.get(binding, "field")) != nil
    fallback_ok? = not Map.has_key?(binding, "fallback") or is_binary(binding["fallback"])

    mode_ok? =
      case Map.fetch(binding, "mode") do
        :error -> source != [] and Enum.all?(source, &(&1 in target))
        {:ok, mode} -> is_binary(mode) and mode in source and mode in target
      end

    field_ok? and fallback_ok? and mode_ok?
  end

  defp carries_binding?(_binding, _source, _target), do: false

  # Each unmapped field, or whole unmapped subtree. A dot or backslash in a
  # stored key is escaped so it cannot read as a mapped path.
  defp losses(fields, kept, prefix) do
    Enum.flat_map(fields, fn {key, value} ->
      path = prefix <> (key |> String.replace("\\", "\\\\") |> String.replace(".", "\\."))

      cond do
        MapSet.member?(kept, path) -> []
        Enum.any?(kept, &String.starts_with?(&1, path <> ".")) -> losses(value, kept, path <> ".")
        true -> [path]
      end
    end)
  end

  defp refuse(message), do: {:error, {:constraint, message, @verb}}
end
