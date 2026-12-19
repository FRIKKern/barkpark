defmodule Barkpark.Content.Derived.Engine do
  @moduledoc """
  Computes and writes the derived fields `Barkpark.Content.Derived.Rules`
  declares, and finds the documents whose derived fields read another one.

  ## One scope

  Every read here is bound to one `scope`: `"workspace_id"`, `"project_id"`
  and `"dataset"`, compared with `IS NOT DISTINCT FROM`. A referenced id
  resolves only to a published row in that same scope, so a rule can never
  read or write another tenant's document. The rules come only from a schema
  stored for exactly that scope: a workspace-wide, shared or other project's
  schema of the same name never governs these rows.

  A referenced id resolves among the types the `via` field names; an id two
  of them publish resolves to nothing rather than to whichever row comes
  first.

  A value is copied only when everyone who reads the derived field may read
  its source (`Barkpark.Content.Derived.Disclosure`); otherwise the rule
  writes no value and the run logs why. A nested child narrower than the
  derived field is removed from a copied object or array.

  Rules read only authored fields: every derived key is dropped from the
  content before any rule runs, so a value a draft forged for one never
  feeds another.

  ## The write

  Only the published row is written. The row is locked (`FOR UPDATE`), the
  values are computed from what it holds under the lock, and a row whose
  derived values already match is left alone: no revision, no event. A
  changed row gets a new `rev`, a revision (required: no revision, no write)
  and a `mutation_events` row with source `derived` (so webhooks and
  listeners see it), all in one transaction. The write never goes through `Content.publish_document/4`, so it
  fires no `:after_publish` hook and cannot start another run of itself.
  """

  import Ecto.Query

  require Logger

  alias Barkpark.Content
  alias Barkpark.Content.{Broadcast, Document, DraftId, Writer}
  alias Barkpark.Content.Derived.{Disclosure, Rules}
  alias Barkpark.Repo

  # A `via` chain longer than this is treated as a cycle.
  @max_hops 32

  @type scope :: %{required(String.t()) => String.t() | nil}

  @doc "The rules of `type` in `scope`, from the schema stored for exactly that scope."
  @spec rules(scope(), String.t()) :: [Rules.rule()]
  def rules(scope, type), do: scope |> schema(type) |> Rules.for_schema()

  @doc """
  The schema of `type` stored for exactly `scope` (same workspace, project
  and dataset), or nil. Never the workspace-wide, shared or another
  project's schema a read may fall back to.
  """
  @spec schema(scope(), String.t()) :: map() | nil
  def schema(scope, type) when is_binary(type) do
    case Content.get_schema(type, scope["dataset"], schema_opts(scope)) do
      {:ok, schema} -> if owned?(schema, scope), do: schema
      _ -> nil
    end
  end

  def schema(_scope, _type), do: nil

  @doc """
  `content` with every derived field of its schema set by the server: the
  computed value, or no key. A value the caller sent for one never stays.
  Used inside the publish transaction (`Barkpark.Content.Derived.stamp/1`).
  """
  @spec stamp(scope(), String.t(), String.t(), map() | nil) :: map() | nil
  def stamp(scope, doc_id, type, content) do
    case schema(scope, type) do
      nil ->
        content

      schema ->
        content = if is_map(content), do: content, else: %{}
        merge(content, values(scope, {type, doc_id}, content, schema))
    end
  end

  # Every derived field of the schema: its computed value, or nil (no key).
  # A rule that cannot run (a cycle) leaves nil, never the stored value.
  defp values(scope, self, content, schema) do
    blank = Map.new(Rules.derived_fields(schema), &{&1, nil})

    case compute(scope, self, authored(content, schema), Rules.for_schema(schema)) do
      {:ok, values} -> Map.merge(blank, values)
      {:error, _} -> blank
    end
  end

  # The content a rule may read: every derived key dropped first, so a value
  # a draft sent for one (or a stale stored one) never feeds another rule.
  defp authored(content, schema), do: Map.drop(content, Rules.derived_fields(schema))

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
    case published(scope, doc_id, type && [type]) do
      nil ->
        {:ok, :absent}

      %Document{} = doc ->
        case schema(scope, doc.type) do
          nil ->
            {:ok, :no_rules}

          schema ->
            if Rules.for_schema(schema) == [],
              do: {:ok, :no_rules},
              else: write(scope, doc, schema)
        end
    end
  end

  defp write(scope, %Document{} = doc, schema) do
    blank = Map.new(Rules.derived_fields(schema), &{&1, nil})

    Broadcast.write_atomically(fn ->
      with %Document{} = locked <- lock(doc),
           content = if(is_map(locked.content), do: locked.content, else: %{}),
           self = {locked.type, locked.doc_id},
           base = authored(content, schema),
           {:ok, values} <- compute(scope, self, base, Rules.for_schema(schema)) do
        case merge(content, Map.merge(blank, values)) do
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
              :derived,
              nil,
              require_revision: true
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
  The derived values of the document `{type, doc_id}` with `content` (its
  authored fields: no derived key), as `%{field => value}`.
  `{:error, {:cycle, message}}` when a `via` chain leads back to it.
  """
  @spec compute(scope(), {String.t(), String.t()}, map(), [Rules.rule()]) ::
          {:ok, map()} | {:error, {:cycle, String.t()}}
  def compute(scope, {_type, doc_id} = self, content, rules) do
    Enum.reduce_while(rules, {:ok, %{}}, fn rule, {:ok, acc} ->
      ref = rule.via && ref_id(content[rule.via])

      with :ok <- no_cycle(scope, self, ref, rule) do
        parent = ref && published(scope, ref, rule.targets)
        own = rule.from && scrub_own(content[rule.from], rule)

        value =
          case parent && disclosed(scope, doc_id, rule, parent) do
            :refused -> nil
            # No referenced row: no `ref` to append, no `source` to read.
            source -> value(rule, own, parent && ref, source)
          end

        {:cont, {:ok, Map.put(acc, rule.field, value)}}
      else
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  # `from` passed as a whole when the schema was applied; a narrower child
  # inside it still may not reach the derived field.
  defp scrub_own(value, rule),
    do: Disclosure.scrub(value, rule.from_field, rule.schema, rule.audience, true)

  # The referenced document's `source` value, with every nested child fewer
  # readers may read than the derived field removed, or `:refused` when the
  # field as a whole is narrower.
  defp disclosed(scope, doc_id, rule, %Document{} = parent) do
    parent_schema =
      case Content.Schema.get_schema_for_redaction(
             parent.type,
             scope["dataset"],
             schema_opts(scope)
           ) do
        {:ok, schema} -> schema
        :error -> nil
      end

    source =
      parent_schema &&
        Enum.find(parent_schema.fields || [], &match?(%{"name" => n} when n == rule.source, &1))

    if Disclosure.allowed?(Disclosure.audience(source, parent_schema), rule.audience, false) do
      content = if is_map(parent.content), do: parent.content, else: %{}
      Disclosure.scrub(content[rule.source], source, parent_schema, rule.audience, false)
    else
      Logger.warning(
        "derived fields: #{rule.field} of #{doc_id} left empty: #{rule.source} on " <>
          "#{parent.type} #{parent.doc_id} is readable by fewer readers than #{rule.field}"
      )

      :refused
    end
  end

  # `own` is this document's `from` value, `source` the referenced
  # document's `field` value; both already scrubbed.
  defp value(%{kind: "path"} = rule, own, _ref, source) do
    case segment(own) do
      nil ->
        nil

      segment ->
        base =
          case source do
            base when is_binary(base) and base != "" -> base
            _ -> rule.prefix
          end

        String.trim_trailing(base, "/") <> "/" <> segment
    end
  end

  defp value(%{kind: "ancestors"}, _own, nil, _source), do: []
  defp value(%{kind: "ancestors"}, _own, ref, source), do: ids(source) ++ [ref]

  defp value(%{kind: "inherit"}, own, _ref, source),
    do: if(present?(own), do: own, else: source)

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

  # Walks `via` from the referenced document up. Reaching the document
  # itself again, or walking past @max_hops, is a cycle: the values would grow
  # on every pass. A document is its `{type, doc_id}`: a `book` "x" naming a
  # `category` "x" is not a loop. Each hop reads the types its own document's
  # `via` declares, so `a.parent -> b`, `b.parent -> a` is followed too.
  defp no_cycle(_scope, _self, nil, _rule), do: :ok

  defp no_cycle(scope, {_type, doc_id} = self, ref, rule),
    do: walk(scope, doc_id, {ref, rule.targets}, rule, [self], 0)

  defp walk(_scope, _doc_id, {nil, _targets}, _rule, _seen, _hops), do: :ok

  defp walk(_scope, doc_id, {ref, _targets}, rule, seen, hops) when hops >= @max_hops,
    do: cycle(doc_id, rule, [ref | Enum.map(seen, &elem(&1, 1))], "longer than #{@max_hops} hops")

  defp walk(scope, doc_id, {ref, targets}, rule, seen, hops) do
    case published(scope, ref, targets) do
      %Document{type: type, content: content} ->
        if {type, ref} in seen do
          cycle(doc_id, rule, [ref | Enum.map(seen, &elem(&1, 1))], "loops")
        else
          next = if is_map(content), do: ref_id(content[rule.via])
          hop = {next, next && via_targets(scope, type, rule.via)}
          walk(scope, doc_id, hop, rule, [{type, ref} | seen], hops + 1)
        end

      # Not published (yet): only the document itself, being published now,
      # can still close the loop.
      nil ->
        if Enum.any?(seen, fn {type, id} -> id == ref and reads_type?(targets, type) end),
          do: cycle(doc_id, rule, [ref | Enum.map(seen, &elem(&1, 1))], "loops"),
          else: :ok
    end
  end

  # The types `via` on a `type` document may name, by its own schema; [] = any.
  defp via_targets(scope, type, via) do
    fields = List.wrap(Map.get(schema(scope, type) || %{}, :fields))
    fields |> Enum.find(&match?(%{"name" => ^via}, &1)) |> Rules.ref_types()
  end

  # `chain` is newest first.
  defp cycle(doc_id, rule, chain, how) do
    {:error,
     {:cycle,
      "#{rule.field} of #{doc_id}: the #{rule.via} chain #{how} " <>
        "(#{chain |> Enum.reverse() |> Enum.join(" -> ")}); fix the reference, then publish again"}}
  end

  @doc """
  One page of published documents whose rules read `doc_id` (of
  `source_type`) through `via`, as `{pk, doc_id, type}`, after the pk
  `after_pk`. At most `limit` rows. A `via` field that names other types
  never reads it.
  """
  @spec referrers(scope(), String.t(), String.t() | nil, String.t() | nil, pos_integer()) :: [
          {String.t(), String.t(), String.t()}
        ]
  def referrers(scope, doc_id, source_type, after_pk, limit) do
    case referrer_plan(scope, source_type) do
      [] -> []
      plan -> referrer_page(scope, plan, {source_type, doc_id}, after_pk, limit)
    end
  end

  # `{type, [via field]}` for every schema in scope whose rules read a
  # reference that may point at `source_type`.
  defp referrer_plan(scope, source_type) do
    for schema <- schemas(scope),
        vias =
          schema
          |> Rules.for_schema()
          |> Enum.filter(&(&1.via && reads_type?(&1.targets, source_type)))
          |> Enum.map(& &1.via),
        vias != [],
        do: {schema.name, Enum.uniq(vias)}
  end

  defp reads_type?(_targets, nil), do: true
  defp reads_type?([], _type), do: true
  defp reads_type?(targets, type), do: type in targets

  defp referrer_page(scope, plan, {source_type, doc_id}, after_pk, limit) do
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
    |> where(^not_itself(ids, source_type))
    |> where(^linked)
    |> then(fn q ->
      if after_pk, do: where(q, [d], d.id > type(^after_pk, :binary_id)), else: q
    end)
    |> order_by([d], asc: d.id)
    |> limit(^limit)
    |> select([d], {d.id, d.doc_id, d.type})
    |> Repo.all()
  end

  # The source document never refers itself. It is its `{type, doc_id}`: a
  # `book` "x" that names a `category` "x" is a referrer of that category.
  defp not_itself(ids, nil), do: dynamic([d], d.doc_id not in ^ids)
  defp not_itself(ids, type), do: dynamic([d], not (d.doc_id in ^ids and d.type == ^type))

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

  # The published row `doc_id` names among `types` (any type when nil or
  # empty). Two rows, one per type, is ambiguous and resolves to nothing.
  defp published(scope, doc_id, types) do
    scoped(scope)
    |> where([d], d.doc_id == ^DraftId.published_id(doc_id))
    |> then(fn q -> if types not in [nil, []], do: where(q, [d], d.type in ^types), else: q end)
    |> limit(2)
    |> Repo.all()
    |> case do
      [doc] -> doc
      _ -> nil
    end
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

  defp schemas(scope) do
    scope["dataset"]
    |> Content.list_schemas(schema_opts(scope))
    |> Enum.filter(&owned?(&1, scope))
  end

  # Stored for exactly this workspace, project and dataset.
  defp owned?(schema, scope) do
    Map.get(schema, :workspace_id) == scope["workspace_id"] and
      Map.get(schema, :project_id) == scope["project_id"] and
      Map.get(schema, :dataset) == scope["dataset"]
  end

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
