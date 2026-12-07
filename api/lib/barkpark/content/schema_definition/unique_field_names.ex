defmodule Barkpark.Content.SchemaDefinition.UniqueFieldNames do
  @moduledoc """
  Each field name appears once in its list.

  A schema with two `title` fields, or two same-named subfields in one object
  or array member, used to be stored, and the desk then drew two inputs with
  one id and one value. Sanity refuses such a schema, and so does this check.

  `problems/1` names each repeated field by its path (`title`, `seo.title`,
  `rows[].label`), at any depth, in the places `SchemaDefinition.parse/2`
  parses: the top-level list, a composite's, image's or file's `fields`, an
  `arrayOf`'s `of` shape, and each member of an `of` list (whose own names
  must differ too). The same name in two different objects is fine. The
  changeset runs it only on a changed `fields` list, so an unrelated update
  to a stored row is never blocked.
  """

  # The types whose `fields` `SchemaDefinition.parse/2` parses as fields.
  @with_fields ~w(composite image file)

  @doc "One message per field name repeated in one list, by path."
  @spec problems([map()]) :: [String.t()]
  def problems(fields) when is_list(fields), do: list_problems(fields, [])
  def problems(_fields), do: []

  defp list_problems(fields, prefix) when is_list(fields) do
    named = for %{} = f <- fields, name = get(f, "name"), is_binary(name), do: {name, f}

    counts = named |> Enum.map(&elem(&1, 0)) |> Enum.frequencies() |> Enum.sort()

    own =
      for {name, count} <- counts, count > 1 do
        path = Enum.join(prefix ++ [name], ".")

        ~s("#{path}": the field name "#{name}" is used #{count} times in one list; ) <>
          "each field needs its own name"
      end

    own ++ Enum.flat_map(named, fn {name, f} -> field_problems(f, prefix ++ [name]) end)
  end

  defp list_problems(_fields, _prefix), do: []

  # A field, or an `of` shape at `at` (a shape has no name of its own).
  defp field_problems(field, at) do
    case get(field, "type") do
      "arrayOf" ->
        item = List.update_at(at, -1, &(&1 <> "[]"))

        case get(field, "of") do
          %{} = shape -> field_problems(shape, item)
          list when is_list(list) -> members_problems(list, item)
          _ -> []
        end

      type when type in @with_fields ->
        list_problems(get(field, "fields"), at)

      _ ->
        []
    end
  end

  defp members_problems(members, item) do
    names = for %{} = m <- members, name = get(m, "name"), is_binary(name), do: name

    path = Enum.join(item, ".")

    own =
      for {name, count} <- Enum.sort(Enum.frequencies(names)), count > 1 do
        ~s("#{path}": the member name "#{name}" is used #{count} times in `of`; ) <>
          "each member needs its own name"
      end

    own ++ Enum.flat_map(for(%{} = m <- members, do: m), &field_problems(&1, item))
  end

  # The keys are fixed literals, so a fixed map gives the atom form and no
  # string is ever turned into a new atom (Sobelow DOS.StringToAtom).
  @atoms %{"name" => :name, "type" => :type, "of" => :of, "fields" => :fields}

  defp get(map, key), do: Map.get(map, key, Map.get(map, Map.fetch!(@atoms, key)))
end
