defmodule Barkpark.Content.Derived.Engine do
  @moduledoc """
  Computes and writes the derived fields `Barkpark.Content.Derived.Rules`
  declares, and finds the documents whose derived fields read another one.

  ## One scope

  Every read here is bound to one `scope`: `"workspace_id"`, `"project_id"`
  and `"dataset"`, compared with `IS NOT DISTINCT FROM`. A referenced id
  resolves only to a published row in that same scope, so a rule can never
  read or write another tenant's document.

  ## The write

  Only the published row is written. The row is locked (`FOR UPDATE`), the
  values are computed from what it holds under the lock, and a row whose
  derived values already match is left alone: no revision, no event. A
  changed row gets a new `rev`, a revision and a `mutation_events` row with
  source `derived` (so webhooks and listeners see it), all in one
  transaction. The write never goes through `Content.publish_document/4`, so it
  fires no `:after_publish` hook and cannot start another run of itself.
  """

  import Ecto.Query

  alias Barkpark.Content
  alias Barkpark.Content.{Broadcast, Document, DraftId, Writer}
  alias Barkpark.Content.Derived.Rules
  alias Barkpark.Repo

  # A `via` chain longer than this is treated as a cycle.
  @max_hops 32

  @type scope :: %{required(String.t()) => String.t() | nil}

  @doc "The rules of `type` in `scope` (the schema a publish of it resolves)."
  @spec rules(scope(), String.t()) :: [Rules.rule()]
  def rules(scope, type) do
    case Content.resolve_schema(type, scope["dataset"], schema_opts(scope)) do
      {:ok, schema} -> Rules.for_schema(schema)
      _ -> []
    end
  end

  @doc "Whether any schema in the scope's dataset declares a rule."
  @spec any_rules?(scope()) :: boolean()
  def any_rules?(scope), do: scope |> schemas() |> Rules.any?()

  @doc """
  Recompute and store the derived fields of the published `doc_id`.

  Returns `{:ok, :changed}`, `{:ok, :unchanged}`, `{:ok, :absent}` (no
  published row in scope), `{:ok, :no_rules}`, `{:error, {:cycle, message}}`
  or `{:error, reason}` when the write failed.
  """
  @spec recompute(scope(), String.t(), String.t() | nil) :: {:ok, atom()} | {:error, term()}
  def recompute(scope, doc_id, type) do
    case published(scope, doc_id, type) do
      nil ->
        {:ok, :absent}

      %Document{} = doc ->
        case rules(scope, doc.type) do
          [] -> {:ok, :no_rules}
          rules -> write(scope, doc, rules)
        end
    end
  end

  defp write(scope, %Document{} = doc, rules) do
    Broadcast.write_atomically(fn ->
      with %Document{} = locked <- lock(doc),
           content = if(is_map(locked.content), do: locked.content, else: %{}),
           {:ok, values} <- compute(scope, locked.doc_id, content, rules) do
        case merge(content, values) do
          ^content ->
            :unchanged

          merged ->
            locked
            |> Document.changeset(%{"content" => merged, "rev" => Writer.generate_rev()})
            |> Repo.update()
            |> Broadcast.tap_broadcast(
              scope["dataset"],
              locked.type,
              "update",
              locked.rev,
              :derived
            )
        end
      else
        nil -> :absent
        {:error, _} = error -> error
      end
    end)
    |> case do
      {:ok, %Document{}} -> {:ok, :changed}
      :unchanged -> {:ok, :unchanged}
      :absent -> {:ok, :absent}
      {:error, %Ecto.Changeset{} = cs} -> {:error, {:write_refused, changeset_errors(cs)}}
      {:error, _} = error -> error
    end
  end

  # Still published, re-read under the row lock.
  defp lock(%Document{id: id}),
    do:
      Repo.one(
        from(d in Document, where: d.id == ^id and d.status == "published", lock: "FOR UPDATE")
      )

  # nil removes the key, so a document whose rule yields nothing has no stale value.
  defp merge(content, values) do
    Enum.reduce(values, content, fn
      {field, nil}, acc -> Map.delete(acc, field)
      {field, value}, acc -> Map.put(acc, field, value)
    end)
  end

  @doc """
  The derived values of a document with `content`, as `%{field => value}`.
  `{:error, {:cycle, message}}` when a `via` chain leads back to `doc_id`.
  """
  @spec compute(scope(), String.t(), map(), [Rules.rule()]) ::
          {:ok, map()} | {:error, {:cycle, String.t()}}
  def compute(scope, doc_id, content, rules) do
    Enum.reduce_while(rules, {:ok, %{}}, fn rule, {:ok, acc} ->
      ref = rule.via && ref_id(content[rule.via])

      with :ok <- no_cycle(scope, doc_id, ref, rule) do
        parent = ref && published(scope, ref, nil)
        parent_content = (parent && parent.content) || nil
        {:cont, {:ok, Map.put(acc, rule.field, value(rule, content, ref, parent_content))}}
      else
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp value(%{kind: "path"} = rule, content, _ref, parent) do
    case segment(content[rule.from]) do
      nil ->
        nil

      segment ->
        base =
          case parent && parent[rule.source] do
            base when is_binary(base) and base != "" -> base
            _ -> rule.prefix
          end

        String.trim_trailing(base, "/") <> "/" <> segment
    end
  end

  defp value(%{kind: "ancestors"} = rule, _content, ref, parent) do
    case parent do
      nil -> []
      parent -> ids(parent[rule.source]) ++ [ref]
    end
  end

  defp value(%{kind: "inherit"} = rule, content, _ref, parent) do
    own = rule.from && content[rule.from]
    if present?(own), do: own, else: parent && parent[rule.source]
  end

  defp segment(%{"current" => current}), do: segment(current)

  defp segment(value) when is_binary(value) do
    case String.trim(value, "/") |> String.trim() do
      "" -> nil
      segment -> segment
    end
  end

  defp segment(_), do: nil

  defp ids(list) when is_list(list), do: Enum.filter(list, &is_binary/1)
  defp ids(_), do: []

  defp present?(nil), do: false
  defp present?(value) when is_binary(value), do: String.trim(value) != ""
  defp present?(value) when is_list(value) or is_map(value), do: value != [] and value != %{}
  defp present?(_), do: true

  @doc "The id a reference value names: a bare id or `{\"_ref\": id}`, as a published id."
  @spec ref_id(term()) :: String.t() | nil
  def ref_id(%{"_ref" => id}), do: ref_id(id)
  def ref_id(id) when is_binary(id) and id != "", do: DraftId.published_id(id)
  def ref_id(_), do: nil

  # Walks `via` from the referenced document up. Reaching `doc_id` again, or
  # walking past @max_hops, is a cycle: the values would grow on every pass.
  defp no_cycle(_scope, _doc_id, nil, _rule), do: :ok

  defp no_cycle(scope, doc_id, ref, rule), do: walk(scope, doc_id, ref, rule, [doc_id], 0)

  defp walk(_scope, _doc_id, nil, _rule, _seen, _hops), do: :ok

  defp walk(_scope, doc_id, ref, rule, seen, hops) when hops >= @max_hops,
    do: cycle(doc_id, rule, Enum.reverse([ref | seen]), "longer than #{@max_hops} hops")

  defp walk(scope, doc_id, ref, rule, seen, hops) do
    if ref in seen do
      cycle(doc_id, rule, Enum.reverse([ref | seen]), "loops")
    else
      next =
        case published(scope, ref, nil) do
          %Document{content: %{} = content} -> ref_id(content[rule.via])
          _ -> nil
        end

      walk(scope, doc_id, next, rule, [ref | seen], hops + 1)
    end
  end

  defp cycle(doc_id, rule, chain, how) do
    {:error,
     {:cycle,
      "#{rule.field} of #{doc_id}: the #{rule.via} chain #{how} " <>
        "(#{Enum.join(chain, " -> ")}); fix the reference, then publish again"}}
  end

  @doc """
  One page of published documents whose rules read `doc_id` through `via`,
  as `{pk, doc_id, type}`, after the pk `after_pk`. At most `limit` rows.
  """
  @spec referrers(scope(), String.t(), String.t() | nil, pos_integer()) :: [
          {String.t(), String.t(), String.t()}
        ]
  def referrers(scope, doc_id, after_pk, limit) do
    case referrer_plan(scope) do
      [] -> []
      plan -> referrer_page(scope, plan, doc_id, after_pk, limit)
    end
  end

  # `{type, [via field]}` for every schema in scope whose rules read a reference.
  defp referrer_plan(scope) do
    for schema <- schemas(scope),
        vias = schema |> Rules.for_schema() |> Enum.map(& &1.via) |> Enum.reject(&is_nil/1),
        vias != [],
        do: {schema.name, Enum.uniq(vias)}
  end

  defp referrer_page(scope, plan, doc_id, after_pk, limit) do
    ids = [doc_id, DraftId.draft_id(doc_id)]

    linked =
      for {type, vias} <- plan, via <- vias, id <- ids, reduce: dynamic(false) do
        acc ->
          bare = %{via => id}
          ref = %{via => %{"_ref" => id}}

          dynamic(
            [d],
            ^acc or
              (d.type == ^type and
                 (fragment("? @> ?", d.content, type(^bare, :map)) or
                    fragment("? @> ?", d.content, type(^ref, :map))))
          )
      end

    scoped(scope)
    |> where([d], d.doc_id not in ^ids)
    |> where(^linked)
    |> then(fn q ->
      if after_pk, do: where(q, [d], d.id > type(^after_pk, :binary_id)), else: q
    end)
    |> order_by([d], asc: d.id)
    |> limit(^limit)
    |> select([d], {d.id, d.doc_id, d.type})
    |> Repo.all()
  end

  @doc "One page of published documents of `type` in scope, as `{pk, doc_id}`."
  @spec type_page(scope(), String.t(), String.t() | nil, pos_integer()) :: [
          {String.t(), String.t()}
        ]
  def type_page(scope, type, after_pk, limit) do
    scoped(scope)
    |> where([d], d.type == ^type)
    |> then(fn q ->
      if after_pk, do: where(q, [d], d.id > type(^after_pk, :binary_id)), else: q
    end)
    |> order_by([d], asc: d.id)
    |> limit(^limit)
    |> select([d], {d.id, d.doc_id})
    |> Repo.all()
  end

  @doc "How many published documents of `type` the scope holds."
  @spec count(scope(), String.t()) :: non_neg_integer()
  def count(scope, type),
    do: scoped(scope) |> where([d], d.type == ^type) |> select([d], count(d.id)) |> Repo.one()

  defp published(scope, doc_id, type) do
    scoped(scope)
    |> where([d], d.doc_id == ^DraftId.published_id(doc_id))
    |> then(fn q -> if type, do: where(q, [d], d.type == ^type), else: q end)
    |> limit(1)
    |> Repo.one()
  end

  # Published rows of exactly this workspace, project and dataset.
  defp scoped(scope) do
    from(d in Document,
      where:
        d.dataset == ^scope["dataset"] and d.status == "published" and
          not like(d.doc_id, "drafts.%") and
          fragment(
            "? IS NOT DISTINCT FROM ?",
            d.workspace_id,
            type(^scope["workspace_id"], :binary_id)
          ) and
          fragment(
            "? IS NOT DISTINCT FROM ?",
            d.project_id,
            type(^scope["project_id"], :binary_id)
          )
    )
  end

  defp schemas(scope), do: Content.list_schemas(scope["dataset"], schema_opts(scope))

  defp schema_opts(scope) do
    [workspace_id: scope["workspace_id"], project_id: scope["project_id"]]
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
  end

  defp changeset_errors(%Ecto.Changeset{} = cs) do
    Ecto.Changeset.traverse_errors(cs, fn {message, opts} ->
      Enum.reduce(opts, message, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(inspect(value)))
      end)
    end)
  end
end
