defmodule Barkpark.Search.DocumentsRetriever.Vectors do
  @moduledoc false

  import Ecto.Query, only: [dynamic: 2]

  alias Barkpark.Content.Papers.ReaderTitle

  # Keep the indexed probe. A hidden title invalidates all its copies. Even
  # when the column is readable, a rename can leave the previous title in
  # the preview (weight D). Check both before counting or paging hits.
  def vec_match({index, policy}, text) do
    indexed = vec_match(index, text)
    clean = paper_content(policy)

    dynamic(
      [d],
      ^indexed and
        fragment(
          """
          CASE WHEN ? THEN
            coalesce(bp_public_search_vector(?, ?, ?, NULL, ?), bp_search_vector_of(NULL, ?)) @@ (?::text)::tsquery
          WHEN ? THEN ? @@ (?::text)::tsquery
          ELSE true END
          """,
          ^ReaderTitle.hidden(policy),
          d.type,
          d.dataset,
          d.dataset_id,
          ^clean,
          ^clean,
          ^text,
          ^stale_preview(),
          ^preview_vector(index),
          ^text
        )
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

  # Both engines discard the legacy body if either the source (body) or
  # its promotion destination (blocks) is restricted. SQL field redaction
  # alone only checks the stored name.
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

  # Missing copies are harmless. A non-null copy with a NULL column is
  # stale. Keep other document types off the JSON path in mixed searches.
  defp stale_preview do
    dynamic(
      [d],
      fragment(
        "CASE WHEN ? = 'paper' THEN ? OR ? ELSE false END",
        d.type,
        ^stale_title(),
        ^stale_alt()
      )
    )
  end

  defp stale_title do
    dynamic(
      [d],
      fragment(
        "coalesce(? #>> '{preview,title}', ?) IS DISTINCT FROM ?",
        d.content,
        d.title,
        d.title
      )
    )
  end

  defp stale_alt do
    dynamic(
      [d],
      fragment(
        "coalesce(? #>> '{preview,image,alt}', ?) IS DISTINCT FROM ?",
        d.content,
        d.title,
        d.title
      )
    )
  end

  # Called only for a stale preview. Keep the description and any matching
  # copy so a stale alt alone cannot change the current title's rank.
  defp without_stale_copies do
    dynamic(
      [d],
      fragment(
        """
        CASE WHEN NOT ? THEN ? #- '{preview,image,alt}'
             WHEN NOT ? THEN ? #- '{preview,title}'
             ELSE ? #- '{preview,title}' #- '{preview,image,alt}' END
        """,
        ^stale_title(),
        d.content,
        ^stale_alt(),
        d.content,
        d.content
      )
    )
  end

  # The names slots cannot come from a nested preview. Reuse them only
  # where the original public index also permits the full vector.
  defp preview_vector(:public_content) do
    dynamic([_d], fragment("ts_filter(?, '{B,C,D}')", ^preview_vector(:public)))
  end

  defp preview_vector(_index) do
    clean = without_stale_copies()

    dynamic(
      [d],
      fragment(
        """
        CASE WHEN ?.public_search_vector IS NULL THEN
          bp_search_names_vector(?.search_names_tsv, ?) || bp_search_vector_of(?, ?)
        ELSE coalesce(bp_public_search_vector(?, ?, ?, ?, ?), bp_search_vector_of(?, ?)) END
        """,
        d,
        d,
        d.title,
        d.title,
        ^clean,
        d.type,
        d.dataset,
        d.dataset_id,
        d.title,
        ^clean,
        d.title,
        ^clean
      )
    )
  end

  # A configured near-miss score can read the preview directly, including
  # through a parent path such as content.preview.image.
  def similarity_content({_, _}, ["preview" | _]) do
    dynamic(
      [d],
      fragment(
        "CASE WHEN ? THEN ? ELSE ? END",
        ^stale_preview(),
        ^without_stale_copies(),
        d.content
      )
    )
  end

  def similarity_content(_, _), do: dynamic([d], d.content)

  # The caller masks the entire score for a hidden title. For a readable
  # title use the same vector for frequency and adjacency as for matching.
  def rank_vector({index, _policy}) do
    dynamic(
      [_d],
      fragment(
        "CASE WHEN ? THEN ? ELSE ? END",
        ^stale_preview(),
        ^preview_vector(index),
        ^rank_vector(index)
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
