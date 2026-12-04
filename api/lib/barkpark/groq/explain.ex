defmodule Barkpark.Groq.Explain do
  @moduledoc """
  Barkpark's own plan for `explain=true` on the GROQ query API: how each
  top-level `*[...]` of a query is read. A top-level read is one outside
  another read's filter or projection; a subquery inside a projection runs
  once per parent and is not listed.

  Each read gives:

    * `filter` — the filter, as GROQ text
    * `read` — `"exact"` when SQL alone keeps exactly the matching documents
      (`Barkpark.Groq.Pushdown.exact/2`), `"narrowed"` when SQL narrows the
      read and the whole filter is checked again in memory
      (`Pushdown.constraints/2`), `"memory"` when SQL narrows nothing
    * `sql` — the `&&` conditions SQL applies
    * `memory` — the conditions only the in-memory check applies
    * `count` — for `count(*[...])`: `"sql"` when SQL counts, `"scan"` when
      the documents are read and tested
    * `slice` — for `*[...][a...b]` and `*[...][n]`, with or without
      `| order(...)`: `"sql"` when one SQL read with LIMIT answers it,
      `"scan"` otherwise

  It reads the query, not the data, so it says what Barkpark plans to do. A
  value from a closed subquery (`_id in *[...]._id`) is taken to be strings,
  and the source may still load a read it planned as exact or counted in SQL
  (a hidden field makes it do so).
  """

  alias Barkpark.Groq.{Evaluator, Parser, Pushdown}

  @doc "The plan of `query` with `params`; `[]` when it does not parse."
  @spec explain(String.t(), map()) :: [map()]
  def explain(query, params) do
    case Parser.parse(query, params) do
      {:ok, tree} ->
        resolve = resolver(DateTime.utc_now())
        tree |> reads() |> Enum.map(&describe(&1, resolve))

      {:error, _} ->
        []
    end
  end

  # ── The reads ────────────────────────────────────────────────────────────

  defp reads({:func, "global", "count", [arg]}) do
    case unmemo(arg) do
      {:filter, {:everything}, expr} -> [{expr, :count}]
      _ -> reads(arg)
    end
  end

  defp reads({:slice, base, l, r, _inclusive?} = node)
       when is_number(l) and is_number(r) and l >= 0 and r >= 0,
       do: sliced(base, node)

  defp reads({:elem, base, i} = node) when is_integer(i) and i >= 0, do: sliced(base, node)
  defp reads({:filter, {:everything}, expr}), do: [{expr, nil}]
  defp reads({:filter, base, _expr}), do: reads(base)
  defp reads({tag, base, _}) when tag in [:projection, :map, :flat_map], do: reads(base)
  defp reads({:value, _}), do: []
  defp reads(node) when is_tuple(node), do: node |> children() |> reads()
  defp reads(list) when is_list(list), do: Enum.flat_map(list, &reads/1)
  defp reads(_), do: []

  # The shapes the evaluator slices at the source: `*[...]`, under an
  # `order()`, a group or a projection.
  defp sliced(base, node) do
    case slice_target(unmemo(base)) do
      {:ok, expr, order} -> [{expr, {:slice, order}}]
      :error -> node |> children() |> reads()
    end
  end

  # A node's children: the elements after its tag, or both halves of a pair
  # such as an array member `{expr, splat?}` or a `select()` branch.
  defp children(node) do
    case Tuple.to_list(node) do
      [tag | rest] when is_atom(tag) -> rest
      all -> all
    end
  end

  defp slice_target({:filter, {:everything}, expr}), do: {:ok, expr, []}
  defp slice_target({:group, inner}), do: slice_target(unmemo(inner))
  defp slice_target({:map, base, _mapped}), do: slice_target(unmemo(base))

  defp slice_target({:pipe, base, "order", args}) do
    case slice_target(unmemo(base)) do
      {:ok, expr, []} -> {:ok, expr, args}
      _ -> :error
    end
  end

  defp slice_target(_), do: :error

  defp unmemo({:memo, inner}), do: unmemo(inner)
  defp unmemo(node), do: node

  # ── One read's plan ──────────────────────────────────────────────────────

  defp describe({expr, op}, resolve) do
    exact? = match?({:ok, _}, Pushdown.exact(expr, resolve))
    {sql, memory} = expr |> and_terms() |> Enum.split_with(&(exact? or pushed?(&1, resolve)))

    read =
      cond do
        exact? -> "exact"
        sql != [] -> "narrowed"
        true -> "memory"
      end

    plan = %{
      filter: text(expr),
      read: read,
      sql: Enum.map(sql, &text/1),
      memory: Enum.map(memory, &text/1)
    }

    case op do
      nil -> plan
      :count -> Map.put(plan, :count, if(exact?, do: "sql", else: "scan"))
      {:slice, order} -> Map.put(plan, :slice, slice_plan(exact?, order))
    end
  end

  defp slice_plan(true, order) do
    if match?({:ok, _}, Pushdown.order_keys(order)), do: "sql", else: "scan"
  end

  defp slice_plan(false, _order), do: "scan"

  defp pushed?(term, resolve) do
    match?({:ok, _}, Pushdown.exact(term, resolve)) or
      Pushdown.constraints(term, resolve) != Pushdown.empty()
  end

  defp and_terms({:and, l, r}), do: and_terms(l) ++ and_terms(r)
  defp and_terms({:group, inner}), do: and_terms(inner)
  defp and_terms(other), do: [other]

  # The resolver the evaluator gives `Pushdown` at the root: `^` is null and
  # `now()` is one instant. A closed subquery would read the data, so it
  # stands for a list of strings here.
  defp resolver(now) do
    ctx = %Evaluator{now: now}
    scope = %{value: nil, parent: %{value: nil, parent: nil, hidden: false}, hidden: false}

    fn expr ->
      if memo?(expr) do
        ["…"]
      else
        try do
          Evaluator.eval(expr, scope, ctx)
        rescue
          _ -> nil
        catch
          _, _ -> nil
        end
      end
    end
  end

  defp memo?({:memo, _}), do: true
  defp memo?({:value, _}), do: false
  defp memo?(node) when is_tuple(node), do: node |> Tuple.to_list() |> Enum.any?(&memo?/1)
  defp memo?(list) when is_list(list), do: Enum.any?(list, &memo?/1)
  defp memo?(_), do: false

  # ── GROQ text ────────────────────────────────────────────────────────────

  defp text({:value, v}) do
    case Jason.encode(v) do
      {:ok, json} -> json
      {:error, _} -> "…"
    end
  end

  defp text({:everything}), do: "*"
  defp text({:this}), do: "@"
  defp text({:parent, n}) when n >= 1, do: String.duplicate("^.", n - 1) <> "^"
  defp text({:attr, nil, name}), do: name
  defp text({:attr, base, name}), do: text(base) <> "." <> name
  defp text({:elem, base, i}) when is_integer(i), do: "#{text(base)}[#{i}]"
  defp text({:filter, base, expr}), do: "#{text(base)}[#{text(expr)}]"
  defp text({:deref, base}), do: text(base) <> "->"
  defp text({:array_coerce, base}), do: text(base) <> "[]"
  defp text({:group, inner}), do: "(" <> text(inner) <> ")"
  defp text({:memo, inner}), do: text(inner)
  defp text({:not, inner}), do: "!" <> text(inner)
  defp text({:and, l, r}), do: text(l) <> " && " <> text(r)
  defp text({:or, l, r}), do: text(l) <> " || " <> text(r)
  defp text({:op, op, l, r}), do: "#{text(l)} #{op} #{text(r)}"
  defp text({:func, "global", name, args}), do: "#{name}(#{Enum.map_join(args, ", ", &text/1)})"
  defp text({:func, ns, name, args}), do: "#{ns}::#{text({:func, "global", name, args})}"

  defp text({:array, elems}),
    do: "[" <> Enum.map_join(elems, ", ", fn {e, splat?} -> splat(splat?) <> text(e) end) <> "]"

  defp text(_node), do: "…"

  defp splat(true), do: "..."
  defp splat(_), do: ""
end
