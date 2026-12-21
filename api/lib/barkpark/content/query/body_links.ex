defmodule Barkpark.Content.Query.BodyLinks do
  @moduledoc false
  import Ecto.Query

  # Match BlockOps.field_blocks and Edges.structural_ref_targets. Only
  # wikilinks fall back to picker ids and then the displayed target.
  @targets ~S"""
  SELECT COALESCE(
    CASE WHEN jsonb_typeof(node->'_ref') = 'string' THEN NULLIF(node->>'_ref', '') END,
    CASE WHEN node->>'type' = 'wikilink' THEN COALESCE(
      CASE WHEN jsonb_typeof(attrs->'docId') = 'string' THEN NULLIF(attrs->>'docId', '') END,
      CASE WHEN jsonb_typeof(attrs->'doc_id') = 'string' THEN NULLIF(attrs->>'doc_id', '') END,
      CASE WHEN jsonb_typeof(attrs->'target') = 'string' THEN NULLIF(attrs->>'target', '') END
    ) END
  ) AS target
  FROM unnest(?::text[]) AS fields(name)
  CROSS JOIN LATERAL (SELECT ?->fields.name AS body) AS field
  CROSS JOIN LATERAL jsonb_path_query(
    CASE WHEN jsonb_typeof(body) = 'array' THEN body
         WHEN jsonb_typeof(body->'blocks') = 'array' THEN body->'blocks' END,
    'strict $.** \? (exists(@._ref) || @.type == "wikilink")'
  ) AS links(node)
  CROSS JOIN LATERAL (SELECT CASE WHEN jsonb_typeof(node->'attrs') = 'object'
                                  THEN node->'attrs' ELSE node END AS attrs) AS link
  """

  defmacrop match_sql do
    "EXISTS (SELECT 1 FROM (" <> @targets <> ") AS links WHERE target = ANY(?))"
  end

  def matches(name, ids) do
    dynamic([d], fragment(match_sql(), ^[name], d.content, ^ids))
  end

  # Keep the walk correlated only to the document. The target array is a
  # filter, never an outer relation that could repeat the walk for every id.
  defmacrop pairs_sql do
    "(SELECT regexp_replace(target, '^drafts[.]', '') AS id FROM (" <>
      @targets <> ") AS links OFFSET 0)"
  end

  def pairs(scoped, ids, bodies) do
    names = Enum.map(bodies, fn {:body, name} -> name end)

    from(d in scoped,
      inner_lateral_join: link in fragment(pairs_sql(), ^names, d.content),
      on: true,
      where:
        link.id in ^ids and link.id != fragment("regexp_replace(?, '^drafts[.]', '')", d.doc_id),
      select: %{id: link.id, doc: fragment("regexp_replace(?, '^drafts[.]', '')", d.doc_id)}
    )
  end
end
