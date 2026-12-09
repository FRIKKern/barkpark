defmodule Barkpark.Groq.DocumentSource.BatchProbe do
  @moduledoc false

  import Ecto.Query

  alias Barkpark.Content.DraftId
  alias Barkpark.Groq.Pushdown

  # A projection can ask for the same join with dozens of different parent
  # values. An OR of their separate index predicates can cost enough that
  # Postgres scans the type and repeatedly detoasts each row. Merge the
  # positive probes into one list per index. A row that matches any key
  # still passes the combined probe. The original per-key SQL conditions
  # run on the copy before admission, and GROQ rechecks the rendered rows.
  def narrow_batch([_, _ | _] = keys, :key, perspective) do
    case union_probes(keys, &key_probes/1) do
      nil -> nil
      probes -> batch_probe_condition(Enum.uniq(probes), perspective)
    end
  end

  def narrow_batch(_keys, _mode, _perspective), do: nil

  # One jsonpath probes all the content values together. An @> ANY list
  # reads the stored value once per alternative on a bitmap recheck or
  # sequential scan. The lax path is a superset of the containment tests.
  defp batch_probe_condition(probes, perspective) do
    {maps, other} = Enum.split_with(probes, &is_map/1)

    with [_ | _] <- maps,
         test when is_binary(test) <- probes_test(maps) do
      dynamic(^stored_jsonpath("lax $ ? (" <> test <> ")") or ^stored_probes(other, perspective))
    else
      _ -> stored_probes(probes, perspective)
    end
  end

  # One conjunct is sufficient to narrow a key, but every disjunct must
  # supply a probe. A missing probe for any key keeps the existing plan.
  defp key_probes({_types, ids, _eq, _any, _checks}) when is_list(ids), do: [{:ids, ids}]
  defp key_probes({_types, _ids, _eq, [probes | _], _checks}), do: probes

  defp key_probes({_types, _ids, eq, _any, checks}) do
    Enum.find_value(eq, fn
      {["title"], _value} -> nil
      {path, value} -> [Pushdown.nest(path, value)]
    end) ||
      Enum.find_value(checks, fn
        {:or, branches} -> union_probes(branches, &key_probes(cache_key(&1)))
        _check -> nil
      end)
  end

  defp union_probes(items, probes_for) do
    Enum.reduce_while(items, [], fn item, acc ->
      case probes_for.(item) do
        nil -> {:halt, nil}
        probes -> {:cont, probes ++ acc}
      end
    end)
  end

  # A constraint set as a stable cache key: sorted lists, no duplicates.
  def cache_key(c) do
    {
      c.types && c.types |> Enum.uniq() |> Enum.sort(),
      c.ids && c.ids |> Enum.uniq() |> Enum.sort(),
      c.eq |> Enum.uniq() |> Enum.sort(),
      c.any |> Enum.map(fn probes -> probes |> Enum.uniq() |> Enum.sort() end) |> Enum.sort(),
      c.checks |> Enum.uniq() |> Enum.sort()
    }
  end

  # A probe list of containment maps as one jsonpath term, or nil. Each map
  # is one chain from `Pushdown.nest/2`, `{"a": [{"b": v}]}`, read as
  # `@."a"[*]."b" == v`. An empty list matches nothing.
  def probes_test([]), do: "false"

  def probes_test(probes) do
    terms = Enum.map(probes, &probe_term(&1, "@"))
    if Enum.all?(terms, &is_binary/1), do: "(" <> Enum.join(terms, " || ") <> ")"
  end

  defp probe_term(map, at) when is_map(map) and map_size(map) == 1 do
    [{key, value}] = Map.to_list(map)
    probe_term(value, at <> "." <> Jason.encode!(key))
  end

  defp probe_term([value], at), do: probe_term(value, at <> "[*]")

  defp probe_term(value, at) when is_binary(value) or is_number(value) or is_boolean(value),
    do: at <> " == " <> Jason.encode!(value)

  defp probe_term(_value, _at), do: nil

  def stored_jsonpath(path),
    do: dynamic([d], fragment("? @\\? CAST(? AS jsonpath)", d.content, type(^path, :string)))

  def stored_probes(probes, perspective) do
    {maps, refs, ids} = split_probes(probes)

    [
      maps != [] &&
        dynamic(
          [d],
          fragment(
            "? @> ANY(CAST(? AS jsonb[]))",
            d.content,
            type(^Enum.map(maps, &Jason.encode!/1), {:array, :string})
          )
        ),
      # The `_ref` and wikilink arms of `references_any/1`, on the stored row.
      refs != [] &&
        dynamic(
          [d],
          fragment(
            "jsonb_path_query_array(?, 'strict $.** \\? (exists(@._ref))._ref') \\?| ?",
            d.content,
            type(^refs, {:array, :string})
          ) or
            fragment(
              "jsonb_path_query_array(?, 'strict $.** \\? (@.type == \"wikilink\").keyvalue() \\? (@.key == \"docId\" || @.key == \"target\").value') \\?| ?",
              d.content,
              type(^refs, {:array, :string})
            )
        ),
      ids != [] && ids_condition(ids, perspective)
    ]
    |> Enum.reject(&(&1 == false))
    |> Enum.reduce(dynamic(false), fn c, acc -> dynamic(^acc or ^c) end)
  end

  def split_probes(probes) do
    {maps, refs, ids} =
      Enum.reduce(probes, {[], [], []}, fn
        {:refs, r}, {m, rs, is} -> {m, rs ++ r, is}
        {:ids, i}, {m, rs, is} -> {m, rs, is ++ i}
        map, {m, rs, is} -> {[map | m], rs, is}
      end)

    {Enum.reverse(maps), Enum.uniq(refs), Enum.uniq(ids)}
  end

  def ids_condition(ids, :drafts) do
    all = Enum.flat_map(ids, fn id -> [id, DraftId.draft_id(id)] end)
    dynamic([d], d.doc_id in ^all)
  end

  def ids_condition(ids, _perspective), do: dynamic([d], d.doc_id in ^ids)
end
