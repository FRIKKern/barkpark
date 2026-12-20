defmodule Barkpark.Content.BoundBodyQuery do
  @moduledoc """
  Access to stored PortableDoc projections in REST and GROQ queries. SQL
  protects body filters and aggregates. Candidate reads in GROQ can also
  narrow where the evaluator rechecks the rendered document.
  """

  import Ecto.Query

  alias Barkpark.Content.{CallerContext, Envelope, Schema}
  alias Barkpark.Content.Papers.ReaderTitle
  alias Barkpark.Groq.DocumentSource.BatchProbe
  alias Barkpark.PortableDoc.FieldVocabulary

  @fields ~w(body_html blocks body preview)

  def projection_keys(%{fields: fields}) when is_list(fields),
    do:
      @fields --
        Enum.map(
          Enum.reject(fields, &FieldVocabulary.blocks_field?/1),
          &(&1["name"] || &1[:name])
        )

  def projection_keys(_schema), do: @fields

  def path?([root | _], keys), do: root in keys

  def path?(path, keys) when is_binary(path),
    do:
      path |> String.replace_prefix("content.", "") |> String.split(".", parts: 2) |> path?(keys)

  def path?(_, _), do: false

  def privileged?(:internal), do: true
  def privileged?(%CallerContext{is_admin: true}), do: true
  def privileged?(_), do: false

  def caller(%CallerContext{} = caller), do: caller
  def caller(:internal), do: :internal
  def caller(_), do: CallerContext.anonymous()

  @doc "Guard the stored values read by one conjunction of REST filters."
  def scope(query, type, dataset, opts) do
    caller = caller(opts[:caller_context])
    fields = Map.keys(opts[:filter_map] || %{})

    if privileged?(caller) or not Enum.any?(fields, &path?(&1, @fields)) do
      query
    else
      {keys, readable} = policy(type, dataset, opts, caller)
      query = if Enum.any?(fields, &path?(&1, keys)), do: where(query, ^readable), else: query

      if Enum.any?(fields, &path?(&1, ["preview"])),
        do: where(query, ^dynamic([d], not (^preview_hidden(type, dataset, opts)))),
        else: query
    end
  end

  # `preview.title` and `preview.image.alt` can copy a Paper's stored title,
  # a stale one too, even after the column is corrected. A Paper matches or
  # sorts on its preview only when the reader sees its title and both copies
  # equal that title. An image's own alt text is withheld here as well.
  defp preview_hidden(type, dataset, opts) do
    hidden = ReaderTitle.hidden(ReaderTitle.policy(type, dataset, opts))

    dynamic(
      [d],
      ^hidden or
        (d.type == "paper" and
           fragment(
             "coalesce(?->'preview'->>'title', ?) IS DISTINCT FROM ? OR coalesce(?->'preview'->'image'->>'alt', ?) IS DISTINCT FROM ?",
             d.content,
             d.title,
             d.title,
             d.content,
             d.title,
             d.title
           ))
    )
  end

  @doc "Body keys that are out of scope are absent from the sort and aggregate input."
  def masked_content(type, dataset, opts, fields) do
    caller = caller(opts[:caller_context])

    if privileged?(caller) or not Enum.any?(fields, &path?(&1, @fields)) do
      dynamic([d], d.content)
    else
      {keys, readable} = policy(type, dataset, opts, caller)

      content =
        if Enum.any?(fields, &path?(&1, keys)) do
          dynamic(
            [d],
            fragment(
              "CASE WHEN ? THEN ? ELSE ? - ? END",
              ^readable,
              d.content,
              d.content,
              type(^keys, {:array, :string})
            )
          )
        else
          dynamic([d], d.content)
        end

      if Enum.any?(fields, &path?(&1, ["preview"])) do
        hidden = preview_hidden(type, dataset, opts)

        dynamic(
          [d],
          fragment(
            "CASE WHEN ? THEN ?::jsonb - 'preview'::text ELSE ? END",
            ^hidden,
            ^content,
            ^content
          )
        )
      else
        content
      end
    end
  end

  @doc "Search can span several schemas. Ignore body sort and aggregate keys for non-admins."
  def search_options(type, dataset, opts) do
    {order, _collation} = opts[:order] || {nil, nil}
    fields = [opts[:collapse] | List.wrap(opts[:facet_fields])] ++ order_fields(order)

    if privileged?(opts[:caller_context]) or not Enum.any?(fields, &path?(&1, @fields)) do
      opts
    else
      keys = projection_keys(schema(type, dataset, opts))

      opts
      |> reject_search_order(keys)
      |> reject_search_collapse(keys)
      |> Keyword.update(
        :facet_fields,
        [],
        &Enum.reject(List.wrap(&1), fn field -> path?(field, keys) end)
      )
    end
  end

  def order_fields(order) do
    Enum.flat_map(List.wrap(order), fn
      {:field, field, _dir} -> [field]
      {:field, field, _dir, _collation} -> [field]
      _ -> []
    end)
  end

  defp reject_search_order(opts, keys) do
    case opts[:order] do
      {order, collation} ->
        kept =
          Enum.reject(List.wrap(order), fn spec ->
            Enum.any?(order_fields(spec), &path?(&1, keys))
          end)

        if kept == [],
          do: Keyword.delete(opts, :order),
          else: Keyword.put(opts, :order, {kept, collation})

      nil ->
        opts
    end
  end

  defp reject_search_collapse(opts, keys) do
    if path?(opts[:collapse], keys), do: Keyword.delete(opts, :collapse), else: opts
  end

  defp policy(type, dataset, opts, caller) do
    schema = schema(type, dataset, opts)
    keys = projection_keys(schema)
    uid = caller.user_id
    external = external_body?(keys)

    readable =
      cond do
        not is_binary(type) ->
          dynamic(false)

        Envelope.body_sources_readable?(schema, caller, nil) ->
          dynamic(not (^external))

        is_binary(uid) and Envelope.body_sources_readable?(schema, caller, uid) ->
          dynamic([d], d.owner_id == ^uid and not (^external))

        true ->
          dynamic(false)
      end

    {keys, readable}
  end

  defp schema(type, dataset, opts) when is_binary(type) do
    case Schema.get_schema_for_redaction(type, dataset, opts) do
      {:ok, schema} -> schema
      :error -> nil
    end
  end

  defp schema(_type, _dataset, _opts), do: nil

  # Either the structured body or its cached HTML can carry a snapshot.
  def external_body?(keys \\ @fields) do
    dynamic(
      [d],
      fragment(
        ~S/coalesce(jsonb_path_exists(jsonb_build_array(?->'blocks', ?->'body'), 'strict $.** \? (@.type == "valueref" || @.type == "embed")', '{}', true), false)/,
        fragment("? - ?", d.content, type(^(@fields -- keys), {:array, :string})),
        fragment("? - ?", d.content, type(^(@fields -- keys), {:array, :string}))
      ) or
        fragment(
          "concat(?, ?, ?) ~ 'data-(valueref|embed)='",
          fragment("CASE WHEN ? THEN ?->>'body_html' END", ^("body_html" in keys), d.content),
          fragment("CASE WHEN ? THEN ?->'body'->>'html' END", ^("body" in keys), d.content),
          fragment("CASE WHEN ? THEN ?->>'body' END", ^("body" in keys), d.content)
        )
    )
  end

  def candidate_key(constraints, caller, schema_for) do
    if privileged?(caller) or not reads_body?(constraints) do
      BatchProbe.cache_key(constraints)
    else
      # Push down positive tests on a stored scalar body where the schema
      # allows it. External snapshots enter the candidate set independent of
      # their text, so admission limits cannot depend on a hidden match.
      public? =
        is_list(constraints.types) and
          Enum.all?(constraints.types, fn type ->
            schema = schema_for.(type)

            "body_html" in projection_keys(schema) and
              Envelope.body_sources_readable?(schema, caller(caller), nil)
          end)

      {eq, body_eq} =
        Enum.split_with(constraints.eq, fn {path, _} -> not path?(path, @fields) end)

      {checks, body_checks} = Enum.split_with(constraints.checks, &(not check_reads_body?(&1)))
      any = Enum.reject(constraints.any, &probes_read_body?/1)

      candidates =
        if public? do
          Enum.flat_map(body_eq, fn
            {["body_html"] = path, value} -> [{:body_candidate, {:eq, path, value}}]
            _ -> []
          end) ++
            for {:match, ["body_html"], _} = check <- body_checks, do: {:body_candidate, check}
        else
          []
        end

      BatchProbe.cache_key(%{constraints | eq: eq, checks: checks ++ candidates, any: any})
    end
  end

  defp check_reads_body?({:or, branches}), do: Enum.any?(branches, &reads_body?/1)
  defp check_reads_body?({:not, check}), do: check_reads_body?(check)
  defp check_reads_body?(check), do: path?(check_path(check), @fields)

  defp reads_body?(constraints),
    do:
      Enum.any?(constraints.eq, fn {path, _} -> path?(path, @fields) end) or
        Enum.any?(constraints.checks, &check_reads_body?/1) or
        Enum.any?(constraints.any, &probes_read_body?/1)

  defp probes_read_body?(probes) do
    Enum.any?(probes, fn
      %{} = probe -> Enum.any?(Map.keys(probe), &path?([&1], @fields))
      _ -> false
    end)
  end

  def projection_fields(fields, caller) when is_list(fields) do
    if not privileged?(caller) and Enum.any?(fields, &path?([&1], @fields)),
      do: :all,
      else: fields
  end

  def projection_fields(fields, _caller), do: fields

  def reads_exact_paths?(constraints, extra, caller, schema) do
    if not privileged?(caller) and
         (reads_body?(constraints) or Enum.any?(extra, &path?(&1, @fields))) do
      false
    else
      case Enum.uniq(filter_paths(constraints) ++ extra) do
        [] ->
          true

        paths ->
          schema = schema.()

          not Envelope.drops_ciphertext?(schema, caller) and
            (Envelope.renders_all_fields?(schema, caller) or
               Enum.all?(paths, &path_readable?(schema, &1, caller)))
      end
    end
  end

  def filter_paths(constraints) do
    eq = Enum.map(constraints.eq, fn {path, _value} -> path end)

    checks =
      Enum.flat_map(constraints.checks, fn
        {:or, branches} -> Enum.flat_map(branches, &filter_paths/1)
        check -> if path = check_path(check), do: [path], else: []
      end)

    Enum.uniq(eq ++ checks)
  end

  defp check_path({:not, check}), do: check_path(check)
  defp check_path({kind, path, _op, _n}) when kind in [:length, :range], do: path
  defp check_path({_kind, path, _arg}), do: path
  defp check_path(_check), do: nil

  # Dotted names cannot represent a segment that itself contains a dot.
  @doc false
  def path_readable?(schema, path, caller) do
    Enum.all?(path, &(is_binary(&1) and not String.contains?(&1, "."))) and
      groq_field_readable?(schema, path, caller)
  end

  # GROQ always reads status from content. REST filters on bare status read the lifecycle.
  defp groq_field_readable?(schema, ["status" | _] = path, %CallerContext{} = caller),
    do: Envelope.content_field_readable?(schema, Enum.join(path, "."), caller)

  defp groq_field_readable?(schema, path, caller),
    do: Envelope.field_readable?(schema, Enum.join(path, "."), caller)
end
