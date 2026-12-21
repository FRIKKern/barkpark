defmodule Barkpark.PortableDoc.Validate.Allowed do
  @moduledoc """
  What a refused field allows, in words, for the ratchet's message
  (`Barkpark.PortableDoc.Validate.NewErrors`):
  `value_not_allowed at /blocks/1/mode (heatmap.mode allows one of "calendar")`.

  It reads the shape `Barkpark.PortableDoc.Spec.Fields` declares, the source
  of the published schema. The owner is the nearest map on the error's path
  whose `type` names a block (or alias), else an inline node for its own fields
  (`Fields.inline/0`, `marks`); the rest of the path walks that owner's shape.
  A path that names no declared field (a block itself, an unknown key, a field
  of a block nested in a `:blocks` list, which its own block owns) has no text.

  An error keeps `code` and `path` as `Barkpark.PortableDoc.Validate` gives
  them; `put/2` only adds `allowed`.
  """

  alias Barkpark.PortableDoc.Spec.Fields

  # The codes a field's shape answers. A duplicate id or a depth limit is not
  # about what the field allows.
  @shape_codes ~w(wrong_field_type value_not_allowed missing_required_field)a

  @doc "`error` with `allowed` set to the text for its path in `doc`, for a shape error that has one."
  @spec put(map(), term()) :: map()
  def put(%{code: code, path: path} = error, doc) when code in @shape_codes do
    case text(doc, path) do
      nil -> error
      text -> Map.put(error, :allowed, text)
    end
  end

  def put(error, _doc), do: error

  @doc "`code at path`, then `(field allows …)` when the error carries `allowed`."
  @spec describe(map()) :: String.t()
  def describe(%{allowed: allowed} = error) when is_binary(allowed),
    do: "#{error.code} at #{error.path} (#{allowed})"

  def describe(error), do: "#{error.code} at #{error.path}"

  @doc "`field allows shape` for `path` in the decoded `doc` (a block list or `%{\"blocks\" => …}`), or nil."
  @spec text(term(), String.t()) :: String.t() | nil
  def text(doc, path) when is_binary(path) do
    root = %{"blocks" => blocks(doc)}

    root
    |> stops(segments(path))
    |> Enum.find_value(fn {value, rest} -> owner_text(value, rest) end)
  end

  def text(_doc, _path), do: nil

  # Every {value, rest of the path} along the path, deepest first.
  defp stops(root, segments) do
    {stops, _value} =
      segments
      |> Enum.with_index()
      |> Enum.reduce({[{root, segments}], root}, fn {segment, i}, {stops, value} ->
        child = child(value, segment)
        {[{child, Enum.drop(segments, i + 1)} | stops], child}
      end)

    stops
  end

  # An inline node can share its type with a block (`code`), so its own fields
  # are tried after the block's.
  defp owner_text(%{"type" => type}, [_ | _] = rest) when is_binary(type) do
    [block_fields(type), Fields.inline()]
    |> Enum.find_value(&(&1 && descend({:object, &1}, rest)))
    |> case do
      nil -> nil
      shape -> "#{label(type, rest)} allows #{words(shape)}"
    end
  end

  defp owner_text(_value, _rest), do: nil

  defp block_fields(type) do
    own =
      case Fields.aliases() do
        %{^type => {target, _set}} -> Fields.all()[target]
        _ -> Fields.all()[type]
      end

    own && Map.merge(Fields.common(), own)
  end

  defp descend(shape, []), do: shape

  defp descend({:array, item}, [segment | rest]),
    do: if(index?(segment), do: descend(item, rest))

  defp descend({:object, own}, [key | rest]),
    do: if(shape = own[key], do: descend(shape, rest))

  defp descend({:object, own, _required}, segments), do: descend({:object, own}, segments)
  defp descend({:any_of, shapes}, segments), do: Enum.find_value(shapes, &descend(&1, segments))
  defp descend({:if_const, _field, _value, shape}, segments), do: descend(shape, segments)

  defp descend({:typeless, type}, segments),
    do: descend({:object, block_fields(type) || %{}}, segments)

  defp descend(_shape, _segments), do: nil

  @words %{
    string: "a string",
    integer: "an integer",
    number: "a number",
    boolean: "true or false",
    object: "an object",
    array: "an array",
    any: "any value",
    scalar: "a string or a number",
    identifier: "a non-empty string",
    json_pointer: "a JSON pointer",
    binding_path: "a dotted field path",
    inline: "a list of inline nodes",
    block: "a block",
    blocks: "a list of blocks"
  }

  defp words(shape) when is_map_key(@words, shape), do: @words[shape]
  defp words({:array, item}), do: "a list, each " <> words(item)
  defp words({:object, own}), do: "an object with " <> Enum.join(Enum.sort(Map.keys(own)), ", ")

  defp words({:object, own, required}),
    do: words({:object, own}) <> " (requires #{Enum.join(required, ", ")})"

  defp words({:any_of, shapes}), do: Enum.map_join(shapes, " or ", &words/1)
  defp words({:integer, min}), do: "an integer of at least #{min}"
  defp words({:integer, min, max}), do: "an integer from #{min} to #{max}"
  defp words({:enum, values}), do: "one of " <> Enum.map_join(values, ", ", &Jason.encode!/1)
  defp words({:if_const, _field, _value, _shape}), do: "an object"
  defp words({:typeless, type}), do: "a #{type} without a type"

  defp label(type, rest),
    do: type <> Enum.map_join(rest, &if(index?(&1), do: "[#{&1}]", else: "." <> &1))

  defp blocks(%{"blocks" => blocks}) when is_list(blocks), do: blocks
  defp blocks(blocks) when is_list(blocks), do: blocks
  defp blocks(_doc), do: []

  defp child(map, segment) when is_map(map), do: Map.get(map, segment)

  defp child(list, segment) when is_list(list) do
    if index?(segment), do: Enum.at(list, String.to_integer(segment))
  end

  defp child(_value, _segment), do: nil

  defp index?(segment), do: segment =~ ~r/\A\d+\z/

  defp segments("/" <> path),
    do:
      path
      |> String.split("/")
      |> Enum.map(&(&1 |> String.replace("~1", "/") |> String.replace("~0", "~")))

  defp segments(_path), do: []
end
