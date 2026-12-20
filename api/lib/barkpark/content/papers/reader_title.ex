defmodule Barkpark.Content.Papers.ReaderTitle do
  @moduledoc """
  SQL can use the stored title only where it cannot copy a hidden heading.
  A value reference can depend on another document's policy. Treat titles
  that may copy restricted bindings as missing before matching or paging.
  """

  import Ecto.Query
  alias Barkpark.Content.{BoundBodyQuery, Envelope, Schema}

  def policy(type, dataset, opts) do
    caller = BoundBodyQuery.caller(opts[:caller_context])

    cond do
      type not in [nil, "paper"] or BoundBodyQuery.privileged?(caller) ->
        :open

      is_list(opts[:types]) and opts[:types] != [] and "paper" not in opts[:types] ->
        :open

      true ->
        schema =
          case Schema.get_schema_for_redaction("paper", dataset, opts) do
            {:ok, schema} -> schema
            :error -> nil
          end

        policy_for(schema, caller)
    end
  end

  def policy_for(schema, caller) do
    cond do
      not Envelope.paper_headings_readable?(schema, caller) -> :restricted_blocks
      not Envelope.content_field_readable?(schema, "title", caller) -> :private
      Envelope.body_sources_readable?(schema, caller, nil) -> :external
      true -> :bound
    end
  end

  def filter(query, %{"title" => _}, type, dataset, opts) do
    case policy(type, dataset, opts) do
      :open -> query
      policy -> where(query, ^dynamic([d], not (^hidden(policy))))
    end
  end

  def filter(query, _, _, _, _), do: query

  def order(order, type, dataset, opts) do
    if "title" in BoundBodyQuery.order_fields(order),
      do: order(order, policy(type, dataset, opts)),
      else: order
  end

  def order(order, :open), do: order
  def order(specs, policy) when is_list(specs), do: Enum.map(specs, &order(&1, policy))
  def order({:field, "title", dir}, policy), do: {:reader_title, dir, nil, policy}
  def order({:field, "title", dir, coll}, policy), do: {:reader_title, dir, coll, policy}
  def order(spec, _), do: spec

  def column(type, dataset, opts, fields) do
    if "title" in fields, do: column(policy(type, dataset, opts)), else: column(:open)
  end

  def column(:open), do: dynamic([d], d.title)

  def column(policy),
    do: dynamic([d], fragment("CASE WHEN NOT ? THEN ? END", ^hidden(policy), d.title))

  # Search uses the same expression inside count(DISTINCT ...) as list
  # queries use in WHERE and ORDER BY. Only inspect bindings in the block
  # tree Envelope reads. Local fields need no guard on an unrestricted schema.
  defmacro hidden_row(row, policy) do
    quote do
      fragment(
        ~S"""
        CASE WHEN ? <> 'paper' OR ? THEN false
             WHEN ? THEN true
             WHEN NOT bp_document_has_portable_doc_bindings(?) THEN false
             WHEN ? THEN true
             ELSE coalesce(jsonb_path_exists(
               CASE WHEN jsonb_typeof(?->'blocks') = 'array' THEN ?->'blocks' ELSE ?->'body' END,
               '$.** \? (@.type == "valueref")'), false)
        END
        """,
        unquote(row).type,
        ^(unquote(policy) == :open),
        ^(unquote(policy) in [:private, :restricted_blocks]),
        unquote(row).content,
        ^(unquote(policy) == :bound),
        unquote(row).content,
        unquote(row).content,
        unquote(row).content
      )
    end
  end

  def hidden(policy), do: dynamic([d], hidden_row(d, policy))

  def bindings, do: dynamic([d], fragment("bp_document_has_portable_doc_bindings(?)", d.content))
end
