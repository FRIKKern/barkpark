defmodule Barkpark.Content.BoundBodyQuery do
  @moduledoc """
  Query access to stored PortableDoc projections. A projection can copy any
  field of its host document. Inline valuerefs can also carry values from
  other documents, including snapshots whose target has since disappeared.
  """

  import Ecto.Query

  alias Barkpark.Content.{CallerContext, Envelope, Schema}
  alias Barkpark.PortableDoc.BodyWalk

  @fields ~w(body_html blocks body preview)
  @valueref_marker "data-valueref="

  def path?([root | _]), do: root in @fields

  def path?(path) when is_binary(path),
    do: path |> String.replace_prefix("content.", "") |> String.split(".", parts: 2) |> path?()

  def path?(_), do: false

  def privileged?(:internal), do: true
  def privileged?(%CallerContext{is_admin: true}), do: true
  def privileged?(_), do: false

  @doc """
  Restrict the input of a REST operation on a body projection to rows whose
  sources the reader can see. Owner-only access is evaluated on each row.
  """
  def scope(query, type, dataset, opts) do
    caller = opts[:caller_context]

    if is_struct(caller, CallerContext) and not privileged?(caller) and requested?(opts) do
      scope_type(query, type, dataset, opts, caller)
    else
      query
    end
  end

  defp scope_type(query, type, dataset, opts, caller) when is_binary(type) do
    schema =
      case Schema.get_schema_for_redaction(type, dataset, opts) do
        {:ok, schema} -> schema
        :error -> nil
      end

    scope_readable(query, schema, caller)
  end

  defp scope_type(query, _type, _dataset, _opts, _caller), do: where(query, [d], false)

  defp requested?(opts) do
    opts[:bound_body_collapse] == true or path?(opts[:collapse]) or
      Enum.any?(List.wrap(opts[:facet_fields]), &path?/1) or
      Enum.any?(List.wrap(opts[:facet_ranges]), fn {field, _} -> path?(field) end) or
      order_reads_body?(opts[:order]) or filter_reads_body?(opts[:filter_map])
  end

  defp order_reads_body?({:field, field, _dir}), do: path?(field)
  defp order_reads_body?({:field, field, _dir, _collation}), do: path?(field)
  defp order_reads_body?({order, _collation}), do: order_reads_body?(order)
  defp order_reads_body?(orders) when is_list(orders), do: Enum.any?(orders, &order_reads_body?/1)
  defp order_reads_body?(_), do: false

  defp filter_reads_body?(filters) when is_map(filters) do
    Enum.any?(filters, fn
      {"$or", branches} when is_list(branches) -> Enum.any?(branches, &filter_reads_body?/1)
      {field, _} -> path?(field)
    end)
  end

  defp filter_reads_body?(_), do: false

  defp scope_readable(query, schema, caller) do
    uid = caller.user_id

    cond do
      Envelope.body_sources_readable?(schema, caller, nil) ->
        without_valuerefs(query)

      is_binary(uid) and Envelope.body_sources_readable?(schema, caller, uid) ->
        query |> where([d], d.owner_id == ^uid) |> without_valuerefs()

      true ->
        where(query, [d], false)
    end
  end

  # Stored blocks and cached HTML can each carry a pinned fallback. The
  # presence of a valueref is sufficient to exclude the row for non-admins:
  # the host schema cannot authorize the snapshot of an external field.
  defp without_valuerefs(query) do
    where(
      query,
      [d],
      not fragment(
        ~S|coalesce(jsonb_path_exists(?, 'strict $.** \? (@.type == "valueref")', '{}', true), false)|,
        d.content
      ) and
        fragment("strpos(coalesce(?->>'body_html', ''), ?) = 0", d.content, @valueref_marker) and
        fragment("strpos(coalesce(?->>'body', ''), ?) = 0", d.content, @valueref_marker)
    )
  end

  @doc "Remove unreadable projections before GROQ evaluates filters and sorts."
  def redact(rendered, row, schema, caller) do
    cond do
      privileged?(caller) or not Enum.any?(@fields, &Map.has_key?(rendered, &1)) ->
        rendered

      Envelope.body_sources_readable?(schema, caller, row.owner_id) and
          not has_valuerefs?(row.content) ->
        rendered

      true ->
        Map.drop(rendered, @fields)
    end
  end

  defp has_valuerefs?(content) do
    has_marker?(Map.get(content, "body_html")) or
      has_marker?(body_html(Map.get(content, "body"))) or
      BodyWalk.collect(content, fn
        %{"type" => "valueref"} -> [true]
        _ -> []
      end) != []
  end

  defp body_html(%{"html" => html}), do: html
  defp body_html(body), do: body

  defp has_marker?(value), do: is_binary(value) and String.contains?(value, @valueref_marker)
end
