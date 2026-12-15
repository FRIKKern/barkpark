defmodule Barkpark.PortableDoc.Validate.FieldRef do
  @moduledoc """
  Checks field names, identifier contents and JSON Pointers during the value walk.
  The schema walk checks required fields, types, empty ids and duplicate ids.
  """

  alias Barkpark.PortableDoc.Spec.Fields

  @fields Fields.all()["field-ref"]

  def invalid_keys(ref) do
    for {key, value} <- Enum.sort(ref),
        key != "type",
        invalid?(Map.get(@fields, key), value),
        do: to_string(key)
  end

  defp invalid?(nil, _), do: true

  defp invalid?(:identifier, id) when is_binary(id) and id != "",
    do: String.trim(id) == "" or String.contains?(id, <<0>>)

  defp invalid?(:json_pointer, path) when is_binary(path),
    do: not Regex.match?(Fields.json_pointer(), path)

  defp invalid?(_, _), do: false
end
