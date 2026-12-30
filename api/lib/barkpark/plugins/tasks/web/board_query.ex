defmodule Barkpark.Plugins.Tasks.Web.BoardQuery do
  @moduledoc "Reads filters from the task board URL and builds its query parameters."

  @facet_keys [:goal, :priority, :label, :worker]

  def empty_filters, do: Map.new(@facet_keys, fn key -> {key, []} end)

  def parse_filters(params, uri) do
    # Plug keeps only the last shape. In mixed links the old board ignored
    # a final list but used a final plain value. Check for the plain key too.
    query = URI.decode_query(URI.parse(uri).query || "")

    Map.new(@facet_keys, fn key ->
      name = Atom.to_string(key)
      raw = params[name]
      values = if is_list(raw) and Map.has_key?(query, name), do: [], else: facet_values(raw)
      {key, Enum.uniq(values)}
    end)
  end

  # Plug separates label[]=... values for us. Split only the comma-separated form.
  defp facet_values(values) when is_list(values),
    do: Enum.filter(values, &(is_binary(&1) and &1 != ""))

  defp facet_values(raw) when is_binary(raw) do
    raw |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
  end

  defp facet_values(_), do: []

  # Whitelist a facet name to its atom key (never String.to_atom/1 on wire input).
  def facet_key(raw), do: Enum.find(@facet_keys, fn k -> Atom.to_string(k) == raw end)

  def board_query(group_by, filters, task_id, expand_id) do
    group_params = if group_by == :none, do: [], else: [{"group", Atom.to_string(group_by)}]

    facet_params =
      Enum.flat_map(@facet_keys, fn key ->
        facet_params(Atom.to_string(key), Map.get(filters, key, []))
      end)

    peek_params = if is_binary(task_id) and task_id != "", do: [{"task", task_id}], else: []

    expand_params =
      if is_binary(expand_id) and expand_id != "", do: [{"expand", expand_id}], else: []

    group_params ++ facet_params ++ peek_params ++ expand_params
  end

  defp facet_params(_key, []), do: []

  defp facet_params(key, values) do
    if Enum.any?(values, &(String.contains?(&1, ",") or String.trim(&1) != &1)) do
      Enum.map(values, &{key <> "[]", &1})
    else
      [{key, Enum.join(values, ",")}]
    end
  end
end
