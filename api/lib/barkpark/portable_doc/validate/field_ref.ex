defmodule Barkpark.PortableDoc.Validate.FieldRef do
  @moduledoc """
  Checks the reference rules outside the shared validator's schema vocabulary.
  The schema checks required fields, types, empty ids and embedded values.
  """

  alias Barkpark.PortableDoc.Spec.Fields

  @fields Fields.all()["field-ref"]

  def invalid_keys(ref) do
    for {key, value} <- Enum.sort(ref),
        key not in ["type", "value"],
        invalid?(Map.get(@fields, key), value),
        do: to_string(key)
  end

  defp invalid?(nil, _), do: true

  defp invalid?(:identifier, id) when is_binary(id) and id != "",
    do: String.trim(id) == "" or String.contains?(id, <<0>>)

  # RFC 6901: the empty pointer selects the root. Only ~0 and ~1 escape.
  defp invalid?(:json_pointer, path) when is_binary(path),
    do: (path != "" and not String.starts_with?(path, "/")) or Regex.match?(~r/~(?![01])/, path)

  defp invalid?(_, _), do: false
end
