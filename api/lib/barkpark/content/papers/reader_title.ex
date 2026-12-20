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
        {saved, _stale} = saved_titles(Query.scope_as_id_read(Document, dataset, opts))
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
  Papers saved before #37319 can keep a title copied from a heading that
  was later deleted, including a heading with a hidden bound value. Once
  the last binding is gone, nothing marks that text as hidden.

  Scan Papers without bindings and return `{keys, stale}`: the row and
  revision keys whose stored title still follows the save rule, and how
  many rows do not. A row edited after the scan has a new revision, so it
  stays hidden until the next scan. Rows whose stored title equals their
  string content title are left to `hidden_row/2`, which allows them in SQL.
  """
  def saved_titles(base) do
    base
    |> exclude(:select)
    |> exclude(:order_by)
    |> where([d], d.type == "paper")
    |> where(^dynamic([d], not (^bindings())))
    |> where(^dynamic([d], not (^content_title())))
    |> order_by([d], asc: d.id)
    |> limit(@scan_size)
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
    |> collect_saved(nil, {[], 0})
  end

  defp collect_saved(query, cursor, acc) do
    page = if cursor, do: where(query, [d], d.id > ^cursor), else: query
    rows = Repo.all(page)

    acc =
      Enum.reduce(rows, acc, fn row, {keys, stale} ->
        if is_binary(row.rev) and saved_title?(row),
          do: {[row.id <> ":" <> row.rev | keys], stale},
          else: {keys, stale + 1}
      end)

    if length(rows) == @scan_size,
      do: collect_saved(query, List.last(rows).id, acc),
      else: acc
  end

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

  # A Paper without bindings shows its title in SQL only when the column
  # equals its string content title, which the save rule prefers. Any other
  # unbound row needs a key from `saved_titles/1`, as bound rows do.
  defmacro hidden_row(row, policy) do
    quote do
      fragment(
        """
        CASE WHEN ? IS DISTINCT FROM 'paper' OR ? THEN false
             WHEN ? THEN true
             WHEN ? AND NOT bp_document_has_portable_doc_bindings(?)
                  AND jsonb_typeof(?->'title') = 'string' AND ?->>'title' <> ''
                  AND ?->>'title' = ? THEN false
             ELSE NOT coalesce((?::text || ':' || ?) = ANY(?::text[]), false)
        END
        """,
        unquote(row).type,
        ^(unquote(policy) == :open),
        ^(unquote(policy) in [:private, :restricted_blocks]),
        ^match?({:bindings, _}, unquote(policy)),
        unquote(row).content,
        unquote(row).content,
        unquote(row).content,
        unquote(row).content,
        unquote(row).title,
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

  defp content_title do
    dynamic(
      [d],
      fragment(
        "coalesce(jsonb_typeof(?->'title') = 'string' AND ?->>'title' <> '' AND ?->>'title' = ?, false)",
        d.content,
        d.content,
        d.content,
        d.title
      )
    )
  end
end
