defmodule Barkpark.Content.Query.Order do
  @moduledoc false

  import Ecto.Query

  # Locale-aware text order (task-4973be61eff3bbe5). Without `:collation` the
  # database collation decides `title:asc`; on the Gyldendal instance
  # (gyl.barkpark.cloud) that files Å under A and Ø under O and skips leading
  # punctuation, which is wrong for a Norwegian catalogue, and a client cannot
  # re-sort across server-side pages. A
  # collation is a SQL identifier, never a bound parameter, so the accepted
  # values are this allowlist and each compiles to its own literal fragment in
  # `sort/2`. The ICU collations ship with any PostgreSQL built with ICU.
  @order_collations [{"nb", "nb-x-icu"}, {"nn", "nn-x-icu"}]

  @collation_names Enum.map(@order_collations, &elem(&1, 0))

  @doc "The accepted `:collation` values, as `?collation=` spells them."
  def order_collations, do: @collation_names

  # Only content-field terms are text; `_updatedAt`, `_createdAt` and the view
  # counts keep their order whatever the collation.
  def with_collation(order, nil), do: order

  def with_collation(specs, collation) when is_list(specs),
    do: Enum.map(specs, &with_collation(&1, collation))

  # An id is an identifier, not language: no collation (task-7432da7989196de0).
  def with_collation({:field, "_id", _dir} = spec, _collation), do: spec
  def with_collation({:field, field, dir}, collation), do: {:field, field, dir, collation}
  def with_collation({:hop, path, dir}, collation), do: {:hop, path, dir, collation}

  def with_collation({:reader_title, dir, _, policy}, collation),
    do: {:reader_title, dir, collation, policy}

  def with_collation(other, _collation), do: other

  # Multi-field sort: a list of specs applied in order. Ecto's order_by accumulates
  # across calls, so reducing builds primary, then secondary tiebreak, etc.
  def sort(q, {specs, content}) when is_list(specs),
    do: Enum.reduce(specs, q, fn spec, acc -> sort(acc, {spec, content}) end)

  def sort(q, {:updated_at_desc, _content}), do: order_by(q, [d], desc: d.updated_at)
  def sort(q, {:updated_at_asc, _content}), do: order_by(q, [d], asc: d.updated_at)
  def sort(q, {:created_at_desc, _content}), do: order_by(q, [d], desc: d.inserted_at)
  def sort(q, {:created_at_asc, _content}), do: order_by(q, [d], asc: d.inserted_at)

  # View counts (task-5feac4e826cff9a5): `_views7d`, `_views30d` and
  # `_popularity` (alias `popularity`) sort by the document's row in
  # `document_popularity`, 0 without one. A draft sorts by its published id.
  def sort(q, {{:views, column, dir}, _content}) do
    q
    |> Barkpark.Search.Views.join_popularity(false)
    |> order_by(^[{dir, Barkpark.Search.Views.joined_value(column)}])
  end

  # Content-field ordering: `title`/`status` are promoted columns (mirroring the
  # filter ops above); every other field sorts by its JSONB value. `field` rides
  # as a bound parameter in the fragment, so it is injection-safe.
  # `_id` sorts by the `doc_id` column (task-7432da7989196de0): the stable key
  # a caller pages by, as in Sanity's `order(_id asc)`.
  def sort(q, {{:reader_title, dir, collation, policy}, _content}),
    do:
      order_by(
        q,
        ^[{dir, collate(Barkpark.Content.Papers.ReaderTitle.column(policy), collation)}]
      )

  def sort(q, {{:field, "_id", dir}, _content}), do: order_by(q, [d], [{^dir, d.doc_id}])
  def sort(q, {{:field, "title", dir}, _content}), do: order_by(q, [d], [{^dir, d.title}])
  def sort(q, {{:field, "status", dir}, _content}), do: order_by(q, [d], [{^dir, d.status}])

  def sort(q, {{:field, "title", dir, collation}, _content}) when collation in @collation_names,
    do: order_by(q, ^[{dir, collate(dynamic([d], d.title), collation)}])

  def sort(q, {{:field, "status", dir, collation}, _content}) when collation in @collation_names,
    do: order_by(q, ^[{dir, collate(dynamic([d], d.status), collation)}])

  def sort(q, {{:field, field, dir}, content}),
    do: order_by(q, ^content_terms(content, field, dir, nil))

  def sort(q, {{:field, field, dir, collation}, content}) when collation in @collation_names,
    do: order_by(q, ^content_terms(content, field, dir, collation))

  # One reference hop (task-062d72c129fae3a9): `ReferenceHop.resolve_order/4`
  # built `rows`, each listing row's `src_id` beside its target's columns. A
  # row whose target is missing joins nothing and sorts as a missing field.
  def sort(q, {{:hop_rows, rows, path, dir, collation}, _content}) do
    q = join(q, :left, [d], h in subquery(rows), on: h.src_id == d.id)

    case path do
      "_id" ->
        order_by(q, ^[{dir, dynamic([..., h], h.doc_id)}])

      "_type" ->
        order_by(q, ^hop_column("type", dir, collation))

      "_createdAt" ->
        order_by(q, ^[{dir, dynamic([..., h], h.inserted_at)}])

      "_updatedAt" ->
        order_by(q, ^[{dir, dynamic([..., h], h.updated_at)}])

      column when column in ["title", "status"] ->
        order_by(q, ^hop_column(column, dir, collation))

      _content ->
        order_by(q, ^content_terms(dynamic([..., h], h.content), path, dir, collation))
    end
  end

  # Fail LOUD on an unsupported order term, mirroring InvalidFilterError's
  # precedent for an unsupported FILTER (an unsupported SORT is the same
  # defect class) and the identical-shaped fail-loud catch-all already at
  # `Barkpark.Tasks.Queue.apply_order/2`. This catch-all used to silently
  # default to `updated_at desc` for ANY unrecognised term — unreachable from
  # the HTTP door (QueryController normalises `?order=` and 422s a bad spec
  # before the query is ever built), but latent for any other caller that
  # passes a raw `:order` option straight through `list_documents_page/3`.
  def sort(_q, {other, _content}),
    do: raise(ArgumentError, "unsupported order: #{inspect(other)}")

  # JSON numbers sort numerically. The text key orders the other values.
  defp content_terms(content, field, dir, collation) do
    segs = field |> String.replace_prefix("content.", "") |> String.split(".")

    numeric =
      dynamic(
        fragment(
          "CASE WHEN jsonb_typeof(jsonb_extract_path(?, VARIADIC ?)) = 'number' THEN (jsonb_extract_path_text(?, VARIADIC ?))::numeric END",
          ^content,
          ^segs,
          ^content,
          ^segs
        )
      )

    text = dynamic(fragment("jsonb_extract_path_text(?, VARIADIC ?)", ^content, ^segs))
    [{dir, numeric}, {dir, collate(text, collation)}]
  end

  defp hop_column(column, dir, collation) do
    value = dynamic([..., h], field(h, ^String.to_existing_atom(column)))
    [{dir, collate(value, collation)}]
  end

  defp collate(text, nil), do: text

  for {name, collation} <- @order_collations do
    sql = "(?) COLLATE \"#{collation}\""
    defp collate(text, unquote(name)), do: dynamic(fragment(unquote(sql), ^text))
  end
end
