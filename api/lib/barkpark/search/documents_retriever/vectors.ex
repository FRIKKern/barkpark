defmodule Barkpark.Search.DocumentsRetriever.Vectors do
  @moduledoc false

  import Ecto.Query, only: [dynamic: 2]

  alias Barkpark.Content.Papers.ReaderTitle

  # Keep the index probe. A Paper can also carry a copy in preview.title
  # (weight D), so stripping weight A alone would still match a hidden title.
  # Recheck affected rows against the public fields without those copies.
  def vec_match({index, policy}, text) do
    indexed = vec_match(index, text)
    clean = paper_content(policy)

    dynamic(
      [d],
      ^indexed and
        (not (^ReaderTitle.hidden(policy)) or
           fragment(
             "coalesce(bp_public_search_vector(?, ?, ?, NULL, ?), bp_search_vector_of(NULL, ?)) @@ (?::text)::tsquery",
             d.type,
             d.dataset,
             d.dataset_id,
             ^clean,
             ^clean,
             ^text
           ))
    )
  end

  # Both stored vectors include the title column at weight A, even when
  # its source field was removed from the public content. Keep the indexed
  # probe and check the remaining weights before counting or paging hits.
  def vec_match(:public_content, text) do
    indexed = vec_match(:public, text)

    dynamic(
      [d],
      ^indexed and
        fragment(
          "ts_filter(coalesce(?.public_search_vector, ?.search_vector), '{B,C,D}') @@ (?::text)::tsquery",
          d,
          d,
          ^text
        )
    )
  end

  # The full index is two vectors: the stored `search_vector` (every content
  # string) and the names vector (the search title and the author slot, in
  # English and folded; migration 20261014150000). A query matches when either
  # vector holds it, each through its own GIN index. A query that needs several
  # words is split per word by the caller (`words_dynamic/3`), so a word in the
  # names vector and a word in the body still match together.
  def vec_match(:full, text),
    do:
      dynamic(
        [d],
        fragment(
          "(?.search_vector @@ (?::text)::tsquery OR bp_search_names_vector(?.search_names_tsv, ?.title) @@ (?::text)::tsquery)",
          d,
          ^text,
          d,
          d,
          ^text
        )
      )

  # The public index is `coalesce(public_search_vector, <full index>)`, spelled
  # as arms so each one is served by its own GIN index (the full vector's, the
  # names vector's, and the partial one on the public vector). The coalesce
  # form is not indexed, and made every non-admin search a filter scan of the
  # whole type. The public vector already holds the slots of the redacted
  # content (`bp_public_search_vector`).
  def vec_match(:public, text),
    do:
      dynamic(
        [d],
        fragment(
          "((?.public_search_vector IS NULL AND (?.search_vector @@ (?::text)::tsquery OR bp_search_names_vector(?.search_names_tsv, ?.title) @@ (?::text)::tsquery)) OR (?.public_search_vector IS NOT NULL AND ?.public_search_vector @@ (?::text)::tsquery))",
          d,
          d,
          ^text,
          d,
          d,
          ^text,
          d,
          d,
          ^text
        )
      )

  # A legacy body is promoted to blocks, so the destination policy applies
  # even when the schema declares no body field. The public vector only
  # redacts by stored field name and cannot enforce this promotion itself.
  defp paper_content({:restricted_blocks, _}), do: paper_content(:restricted_blocks)

  defp paper_content({:owner_blocks, owner_id, _}) do
    owned = paper_content({:projected, []})
    hidden = paper_content(:restricted_blocks)
    dynamic(
      [d],
      fragment("CASE WHEN ? THEN ? ELSE ? END", d.owner_id == ^owner_id, ^owned, ^hidden)
    )
  end

  defp paper_content(:restricted_blocks) do
    dynamic([d], fragment("? - ARRAY['title','preview','body','body_html']", d.content))
  end

  defp paper_content(policy) do
    # When the block tree itself can change, discard its cached projections.
    # The public vector still redacts private fields and pinned block values.
    drop_copies =
      case policy do
        {:projected, _} -> dynamic([_d], true)
        _ -> ReaderTitle.bindings()
      end

    dynamic(
      [d],
      fragment(
        """
        CASE WHEN NOT ? THEN ? - ARRAY['title','preview']
             WHEN jsonb_typeof(?->'blocks') = 'array'
               THEN ? - ARRAY['title','preview','body','body_html']
             WHEN jsonb_typeof(?->'body') = 'object'
               THEN (? - ARRAY['title','preview','body_html']) #- '{body,html}'
             ELSE ? - ARRAY['title','preview','body_html']
        END
        """,
        ^drop_copies,
        d.content,
        d.content,
        d.content,
        d.content,
        d.content,
        d.content
      )
    )
  end

  # The vector the ranking reads: the names vector, then the stored vector.
  # Together they hold the same words, weights and positions as one vector
  # built with the slots, names first (byte for byte on the gyldendal-no copy),
  # so `ts_rank` is unchanged. The names vector reads no content, so no row is
  # detoasted for it.
  def rank_vector(:full),
    do:
      dynamic(
        [d],
        fragment(
          "(bp_search_names_vector(?.search_names_tsv, ?.title) || ?.search_vector)",
          d,
          d,
          d
        )
      )

  def rank_vector(:public),
    do:
      dynamic(
        [d],
        fragment(
          "coalesce(?.public_search_vector, bp_search_names_vector(?.search_names_tsv, ?.title) || ?.search_vector)",
          d,
          d,
          d,
          d
        )
      )
end
