defmodule Barkpark.Content.Papers.ReaderTitle do
  @moduledoc """
  A Paper title can copy a heading or a bound field. Use the column in
  queries only when the reader sees that title and its source.
  """

  import Ecto.Query

  alias Barkpark.Content.{BoundBodyQuery, BoundValues, Document, DraftId, Envelope, Query}
  alias Barkpark.Content.Papers.BlockOps
  alias Barkpark.Content.WriteScope
  alias Barkpark.PortableDoc.Projection
  alias Barkpark.Repo

  @batch_size 100
  @scan_size 500
  @scan_limit 2_000

  # The save rule (`BlockOps.paper_title/2`) in SQL, for the rows SQL can
  # decide exactly: a string content title, the first heading's flat text,
  # or the slug when there is no heading. Anything else is false here and
  # left to the Elixir scan. Placeholders: content, content, content, title,
  # content, title, doc_id, title, content, title, doc_id.
  @saved_sql """
  CASE
    WHEN jsonb_typeof(?->'title') = 'string' AND ?->>'title' <> '' THEN ?->>'title' = ?
    WHEN jsonb_typeof(?->'blocks') IS DISTINCT FROM 'array'
      THEN ? = regexp_replace(?, '^drafts[.]', '')
    ELSE coalesce((
      SELECT coalesce(jsonb_typeof(h.value->'text') = 'string' AND h.value->>'text' <> ''
                      AND h.value->>'text' = ?, false)
      FROM jsonb_array_elements(?->'blocks') WITH ORDINALITY AS h(value, position)
      WHERE h.value->>'type' = 'heading'
      ORDER BY h.position
      LIMIT 1), ? = regexp_replace(?, '^drafts[.]', ''))
  END
  """

  @hidden_sql """
  CASE WHEN ? IS DISTINCT FROM 'paper' OR ? THEN false
       WHEN ? THEN true
       WHEN ? AND NOT bp_document_has_portable_doc_bindings(?)
            AND coalesce(#{@saved_sql}, false) THEN false
       ELSE NOT coalesce((?::text || ':' || ?) = ANY(?::text[]), false)
  END
  """

  defmacrop saved_row(row) do
    quote do
      fragment(
        unquote("coalesce(" <> @saved_sql <> ", false)"),
        unquote(row).content,
        unquote(row).content,
        unquote(row).content,
        unquote(row).title,
        unquote(row).content,
        unquote(row).title,
        unquote(row).doc_id,
        unquote(row).title,
        unquote(row).content,
        unquote(row).title,
        unquote(row).doc_id
      )
    end
  end

  def policy(type, dataset, opts) do
    caller = BoundBodyQuery.caller(opts[:caller_context])
    types = opts[:types]

    cond do
      type not in [nil, "paper"] or BoundBodyQuery.privileged?(caller) ->
        :open

      is_nil(type) and is_list(types) and types != [] and "paper" not in types ->
        :open

      true ->
        scope = Keyword.take(opts, [:workspace_id, :project_id, :dataset_id, :grant_scoped])
        perspective = Keyword.get(opts, :perspective, :published)
        key = {:paper_titles, dataset, scope, caller, perspective}

        WriteScope.request_memo(opts, key, fn ->
          scoped_policy(dataset, opts, caller, perspective)
        end)
    end
  end

  defp scoped_policy(dataset, opts, caller, perspective) do
    schema =
      case Barkpark.Content.Schema.get_schema_for_redaction("paper", dataset, opts) do
        {:ok, schema} -> schema
        :error -> nil
      end

    cond do
      not Envelope.paper_headings_readable?(schema, caller) ->
        :restricted_blocks

      not Envelope.content_field_readable?(schema, "title", caller) ->
        :private

      true ->
        bound = readable_bindings(dataset, opts, schema, caller, perspective)
        %{keys: saved} = saved_titles(Query.scope_as_id_read(Document, dataset, opts))
        {:bindings, bound ++ saved}
    end
  end

  # The partial index on (type, id) finds just the bound rows. Read one
  # block tree per row, without the HTML and preview copies. Legacy bodies
  # promote to blocks under the same policy (both fields passed above).
  defp readable_bindings(dataset, opts, schema, caller, perspective) do
    query =
      Document
      |> Query.scope_as_id_read(dataset, opts)
      |> where([d], d.type == "paper")
      |> where(^bindings())
      |> order_by([d], asc: d.id)
      |> limit(@batch_size)
      |> select([d], %{
        id: d.id,
        rev: d.rev,
        type: d.type,
        doc_id: d.doc_id,
        title: d.title,
        inserted_at: d.inserted_at,
        updated_at: d.updated_at,
        owner_id: d.owner_id,
        workspace_id: d.workspace_id,
        project_id: d.project_id,
        dataset: d.dataset,
        dataset_id: d.dataset_id,
        content:
          fragment(
            """
            jsonb_build_object('title', ?->'title', 'blocks', CASE
              WHEN jsonb_typeof(?->'blocks') = 'array' THEN ?->'blocks'
              WHEN jsonb_typeof(?->'body') = 'array' THEN ?->'body'
              ELSE ?->'body'->'blocks' END)
            """,
            d.content,
            d.content,
            d.content,
            d.content,
            d.content,
            d.content
          )
      })

    collect_readable(query, schema, caller, perspective, nil, [])
  end

  @doc """
  The title a write stores for this content and document id
  (`BlockOps.paper_title/2`). Drafts use the published slug.
  """
  def save_title(content, doc_id) when is_binary(doc_id) do
    content = if is_map(content), do: content, else: %{}
    BlockOps.paper_title(content, DraftId.published_id(doc_id))
  end

  def save_title(_content, _doc_id), do: nil

  @doc """
  SQL masks a hidden title as NULL (`column/1`). A Paper without bindings
  still gets the title its envelope shows: the save-rule title. Rows need
  `:id` and `:title`. Bound Papers keep NULL, and so does every row when
  the reader may not see titles or headings at all.
  """
  def fill_saved_titles(rows, type, dataset, opts) do
    ids = for %{id: id, title: nil} <- rows, do: id

    if ids != [] and match?({:bindings, _}, policy(type, dataset, opts)) do
      saved =
        Document
        |> Query.scope_as_id_read(dataset, opts)
        |> where([d], d.id in ^ids and d.type == "paper")
        |> where(^dynamic([d], not (^bindings())))
        |> select([d], {
          d.id,
          d.doc_id,
          fragment(
            "jsonb_build_object('title', ?->'title', 'blocks', ?->'blocks')",
            d.content,
            d.content
          )
        })
        |> Repo.all()
        |> Map.new(fn {id, doc_id, content} -> {id, save_title(content, doc_id)} end)

      Enum.map(rows, fn row ->
        case Map.fetch(saved, row.id) do
          {:ok, title} -> %{row | title: title}
          :error -> row
        end
      end)
    else
      rows
    end
  end

  @doc """
  Papers saved before #37319 can keep a title copied from a heading that
  was later deleted, including a heading with a hidden bound value. Once
  the last binding is gone, nothing marks that text as hidden.

  SQL decides the common shapes exactly (`@saved_sql`). This scans the
  remaining Papers without bindings, at most `scan_limit/0` of them, and
  returns `%{keys, stale, partial}`:

    * `keys` - row and revision keys whose stored title follows the save
      rule. A row edited after the scan has a new revision and stays hidden.
    * `stale` - scanned rows whose title does not follow it.
    * `partial` - more rows exist than were scanned. Those stay hidden.
  """
  def saved_titles(base) do
    limit = scan_limit()

    query =
      base
      |> exclude(:select)
      |> exclude(:order_by)
      |> where([d], d.type == "paper")
      |> where(^dynamic([d], not (^bindings())))
      |> where([d], not saved_row(d))
      |> order_by([d], asc: d.id)
      |> select([d], %{
        id: d.id,
        rev: d.rev,
        doc_id: d.doc_id,
        title: d.title,
        # The save rule reads only the content title and heading blocks.
        content:
          fragment(
            """
            jsonb_build_object('title', ?->'title', 'blocks', CASE
              WHEN jsonb_typeof(?->'blocks') = 'array' THEN coalesce((
                SELECT jsonb_agg(block.value ORDER BY block.position)
                FROM jsonb_array_elements(?->'blocks') WITH ORDINALITY AS block(value, position)
                WHERE block.value->>'type' = 'heading'), '[]'::jsonb)
              END)
            """,
            d.content,
            d.content,
            d.content
          )
      })

    result = collect_saved(query, limit, nil, %{keys: [], stale: 0, partial: false})

    :telemetry.execute(
      [:barkpark, :paper_titles, :saved_scan],
      %{keys: length(result.keys), stale: result.stale},
      %{partial: result.partial}
    )

    result
  end

  # Only a smaller configured budget may override the ceiling.
  defp scan_limit do
    case Application.get_env(:barkpark, :paper_title_projection_limit) do
      n when is_integer(n) and n in 1..@scan_limit -> n
      _ -> @scan_limit
    end
  end

  defp collect_saved(query, remaining, cursor, acc) do
    page = if cursor, do: where(query, [d], d.id > ^cursor), else: query
    size = min(@scan_size, remaining)
    rows = Repo.all(limit(page, ^(size + 1)))
    {rows, extra} = Enum.split(rows, size)

    acc =
      Enum.reduce(rows, acc, fn row, acc ->
        if is_binary(row.rev) and saved_title?(row),
          do: %{acc | keys: [row.id <> ":" <> row.rev | acc.keys]},
          else: %{acc | stale: acc.stale + 1}
      end)

    cond do
      extra == [] -> acc
      remaining - size <= 0 -> %{acc | partial: true}
      true -> collect_saved(query, remaining - size, List.last(rows).id, acc)
    end
  end

  # The preview title and image alt can copy a stored title, a stale one
  # too, even after the column is corrected. Keep each copy only when it is
  # the title readers get, or the alt text of an image in the blocks.
  def clean_preview(%{"preview" => %{} = preview} = rendered, title, content) do
    preview =
      case preview do
        %{"title" => copy} when is_binary(copy) and copy != title -> Map.delete(preview, "title")
        _ -> preview
      end

    preview =
      case preview do
        %{"image" => %{"alt" => alt} = image} when is_binary(alt) ->
          if alt == title or alt in image_alts(content["blocks"]),
            do: preview,
            else: Map.put(preview, "image", Map.delete(image, "alt"))

        _ ->
          preview
      end

    Map.put(rendered, "preview", preview)
  end

  def clean_preview(rendered, _title, _content), do: rendered

  # Accept an independently authored image alt, including nested images.
  defp image_alts(blocks), do: blocks |> alts([]) |> Enum.uniq()

  defp alts(%{} = node, acc) do
    acc =
      if node["type"] == "image" and is_binary(node["alt"]), do: [node["alt"] | acc], else: acc

    Enum.reduce(node, acc, fn {_key, value}, acc -> alts(value, acc) end)
  end

  defp alts(nodes, acc) when is_list(nodes), do: Enum.reduce(nodes, acc, &alts/2)
  defp alts(_node, acc), do: acc

  @doc "Whether a Paper's stored title is the title its save rule derives."
  def saved_title?(%{title: title, content: content, doc_id: doc_id}) when is_binary(title),
    do: title === save_title(content, doc_id)

  def saved_title?(_), do: false

  defp collect_readable(query, schema, caller, perspective, cursor, acc) do
    page = if cursor, do: where(query, [d], d.id > ^cursor), else: query
    rows = Repo.all(page)

    # A target may be public in one project and private in another. Resolve
    # all targets once per tenant and batch, as in the revision reader.
    acc =
      rows
      |> Enum.group_by(&{&1.workspace_id, &1.project_id, &1.dataset_id, &1.dataset})
      |> Enum.reduce(acc, fn {_, group}, keys ->
        visible = BoundValues.visible_for_versions(group, caller, perspective)

        Enum.reduce(group, keys, fn row, keys ->
          fields = Envelope.render(row, schema, caller, perspective, visible: visible)

          if is_binary(row.rev) and readable?(row, fields),
            do: [row.id <> ":" <> row.rev | keys],
            else: keys
        end)
      end)

    if length(rows) == @batch_size do
      last = List.last(rows).id
      collect_readable(query, schema, caller, perspective, last, acc)
    else
      acc
    end
  end

  @doc """
  Whether a Paper's stored title is usable given its full reader envelope.
  A hidden paragraph can leave the same heading visible. A redacted title
  source stays private even if its fallback happens to equal the column.
  """
  def readable?(%{title: title, content: content}, %{"title" => title} = fields)
      when is_binary(title) do
    title_source(Projection.read_blocks(content)) === title_source(fields["blocks"])
  end

  def readable?(_, _), do: false

  # An empty bound field or template title does not supply the column.
  # Always check the first printable heading too, using the writer's rule.
  # Compare the blocks themselves so a later heading with equal text cannot
  # stand in for a redacted source.
  defp title_source(blocks) when is_list(blocks) do
    {Enum.filter(blocks, &match?(%{"fieldName" => "title"}, &1)),
     Enum.filter(blocks, &match?(%{"role" => "title"}, &1)),
     Enum.find(blocks, &BlockOps.heading_title([&1]))}
  end

  defp title_source(_), do: nil

  def filter(query, %{"title" => _}, type, dataset, opts) do
    # A search has already projected its scoped rows. Reuse that decision
    # for title filters, including OR branches, so the search limit holds.
    case Keyword.get_lazy(opts, :title_policy, fn -> policy(type, dataset, opts) end) do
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

  # A new or concurrently edited binding has no permission from an older
  # projection. Match both the row and revision.
  def allowed({mode, keys}) when mode in [:bindings, :projected], do: keys
  def allowed(_), do: []

  # A Paper without bindings shows its title in SQL only when SQL can tell
  # that the column follows the save rule (`@saved_sql`). Any other unbound
  # row needs a key from `saved_titles/1`, as bound rows do.
  defmacro hidden_row(row, policy) do
    quote do
      fragment(
        unquote(@hidden_sql),
        unquote(row).type,
        ^(unquote(policy) == :open),
        ^(unquote(policy) in [:private, :restricted_blocks]),
        ^match?({:bindings, _}, unquote(policy)),
        unquote(row).content,
        unquote(row).content,
        unquote(row).content,
        unquote(row).content,
        unquote(row).title,
        unquote(row).content,
        unquote(row).title,
        unquote(row).doc_id,
        unquote(row).title,
        unquote(row).content,
        unquote(row).title,
        unquote(row).doc_id,
        unquote(row).id,
        unquote(row).rev,
        type(^Barkpark.Content.Papers.ReaderTitle.allowed(unquote(policy)), {:array, :string})
      )
    end
  end

  def hidden(policy), do: dynamic([d], hidden_row(d, policy))

  def bindings, do: dynamic([d], fragment("bp_document_has_portable_doc_bindings(?)", d.content))

  @doc """
  Whether stored Paper content has a binding. Mirrors the SQL function
  `bp_document_has_portable_doc_bindings/1`: a `valueref` node or mark, or a
  block with a non-empty `fieldName`, at any depth of the block tree.
  """
  def bindings?(content) when is_map(content) do
    body = content["body"]

    binding?(content["blocks"]) or (is_map(body) and binding?(body["blocks"])) or
      (is_list(body) and binding?(body))
  end

  def bindings?(_content), do: false

  defp binding?(%{} = node) do
    node["type"] == "valueref" or
      (is_binary(node["fieldName"]) and node["fieldName"] != "") or
      Enum.any?(node, fn {_key, value} -> binding?(value) end)
  end

  defp binding?(nodes) when is_list(nodes), do: Enum.any?(nodes, &binding?/1)
  defp binding?(_node), do: false
end
