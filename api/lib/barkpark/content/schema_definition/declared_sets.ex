defmodule Barkpark.Content.SchemaDefinition.DeclaredSets do
  @moduledoc """
  A field's `fieldset` and `group` name ones the schema declares.

  A typo used to be stored without a word: a field naming fieldset `sizee`
  when the schema declares `size` was drawn on its own by the desk
  (`BarkparkWeb.Studio.Desk.Fieldsets.entries/2`), and a field naming an
  undeclared group sat on no tab. Sanity's schema validator reports both, and
  so does this check. A field's `group` is one name or a list of names.

  Each fieldset and group name is also declared once: two `size` fieldsets
  left the desk to pick one title for both.

  Only top-level fields are checked against the schema's own `fieldsets` and
  `groups`; an object field may declare groups of its own for its subfields.
  The changeset runs this only on a changed `fields` list, so an unrelated
  update to a stored row is never blocked.
  """

  import Ecto.Changeset

  @doc "Refuses undeclared or repeated fieldset and group names."
  @spec validate_declared_sets(Ecto.Changeset.t()) :: Ecto.Changeset.t()
  def validate_declared_sets(changeset) do
    case get_change(changeset, :fields) do
      fields when is_list(fields) ->
        fieldsets = names(get_field(changeset, :fieldsets))
        groups = names(get_field(changeset, :groups))

        (repeated(:fieldsets, "fieldset", fieldsets) ++
           repeated(:groups, "group", groups) ++
           undeclared(fields, "fieldset", fieldsets) ++
           undeclared(fields, "group", groups))
        |> Enum.reduce(changeset, fn {key, msg}, cs -> add_error(cs, key, msg) end)

      _ ->
        changeset
    end
  end

  defp names(list) when is_list(list) do
    for %{} = entry <- list, name = get(entry, "name"), is_binary(name), do: name
  end

  defp names(_list), do: []

  defp repeated(key, kind, names) do
    for {name, count} <- Enum.sort(Enum.frequencies(names)), count > 1 do
      {key,
       ~s(the #{kind} name "#{name}" is declared #{count} times; ) <>
         "each #{kind} needs its own name"}
    end
  end

  defp undeclared(fields, kind, declared) do
    for %{} = field <- fields,
        name <- List.wrap(get(field, kind)),
        is_binary(name),
        name not in declared do
      {:fields,
       ~s("#{get(field, "name")}": the #{kind} "#{name}" is not declared in this schema's ) <>
         "#{kind}s (#{declared_list(declared)})"}
    end
  end

  defp declared_list([]), do: "none are declared"

  defp declared_list(names) do
    "declared: " <> Enum.map_join(Enum.uniq(names), ", ", &~s("#{&1}"))
  end

  # The keys are fixed literals, so a fixed map gives the atom form and no
  # string is ever turned into a new atom (Sobelow DOS.StringToAtom).
  @atoms %{"name" => :name, "fieldset" => :fieldset, "group" => :group}

  defp get(map, key), do: Map.get(map, key, Map.get(map, Map.fetch!(@atoms, key)))
end
