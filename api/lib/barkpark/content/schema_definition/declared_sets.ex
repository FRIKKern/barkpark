defmodule Barkpark.Content.SchemaDefinition.DeclaredSets do
  @moduledoc """
  A field joins only a fieldset or group its schema declares.

  A top-level field names a fieldset (`"fieldset" => "size"`) and a group
  (`"group" => "seo"` or `["seo", "meta"]`). A name the schema's `fieldsets`
  or `groups` lacks used to be stored without a word: the desk drew the field
  on its own and the group tab never showed. Sanity's schema validator
  reports both, and so does this check. It also refuses a fieldset or group
  name declared twice.

  `problems/3` returns one message per problem. The changeset runs it only
  when `fields`, `fieldsets` or `groups` changed, so an unrelated update to a
  stored row is never blocked.
  """

  @doc "Messages for undeclared and duplicate fieldset and group names."
  @spec problems(list() | nil, list() | nil, list() | nil) :: [String.t()]
  def problems(fields, fieldsets, groups) do
    set_names = names(fieldsets)
    group_names = names(groups)

    duplicates("fieldset", set_names) ++
      duplicates("group", group_names) ++
      Enum.flat_map(List.wrap(fields), &field_problems(&1, set_names, group_names))
  end

  defp field_problems(%{} = field, set_names, group_names) do
    name = get(field, "name")

    sets = field |> get("fieldset") |> wanted()
    groups = field |> get("group") |> wanted()

    undeclared(name, "fieldset", sets, set_names) ++
      undeclared(name, "group", groups, group_names)
  end

  defp field_problems(_field, _set_names, _group_names), do: []

  # A field's fieldset or group: one name, or (group only) a list of names.
  # nil and "" name none.
  defp wanted(name) when is_binary(name) and name != "", do: [name]
  defp wanted(list) when is_list(list), do: Enum.filter(list, &(is_binary(&1) and &1 != ""))
  defp wanted(_), do: []

  defp undeclared(field, kind, wanted, declared) do
    for name <- Enum.uniq(wanted), name not in declared do
      ~s("#{field}": #{kind} "#{name}" is not declared; ) <> declared_list(kind, declared)
    end
  end

  defp declared_list(kind, []), do: "the schema declares no #{kind}s"

  defp declared_list(kind, declared) do
    "the schema's #{kind}s are " <> Enum.map_join(Enum.uniq(declared), ", ", &~s("#{&1}"))
  end

  defp duplicates(kind, names) do
    for {name, count} <- Enum.sort(Enum.frequencies(names)), count > 1 do
      ~s(#{kind} "#{name}" is declared #{count} times; each #{kind} needs its own name)
    end
  end

  defp names(list) do
    for %{} = item <- List.wrap(list), name = get(item, "name"), is_binary(name), do: name
  end

  # The keys are fixed literals, so a fixed map gives the atom form and no
  # string is ever turned into a new atom (Sobelow DOS.StringToAtom).
  @atoms %{"name" => :name, "fieldset" => :fieldset, "group" => :group}

  defp get(map, key), do: Map.get(map, key, Map.get(map, Map.fetch!(@atoms, key)))
end
