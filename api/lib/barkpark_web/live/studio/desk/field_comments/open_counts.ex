defmodule BarkparkWeb.Studio.Desk.FieldComments.OpenCounts do
  @moduledoc false

  import Ecto.Query

  alias Barkpark.Content.{CallerContext, Document, Query}
  alias Barkpark.Repo
  alias BarkparkWeb.Studio.StudioLive.ViewerClamp

  @identity ~w(documentId documentType fieldPath)
  @probe Map.new(@identity ++ ~w(state parentCommentId), &{&1, ""})

  def count(type, dataset, opts, schema, viewer) do
    # Resolve scope, document filters and draft twins before testing whether
    # the visible row is an open root. Only the per-field totals leave SQL.
    ids = type |> Query.matched_query(dataset, opts) |> select([d], d.id)
    open_root = visible_open_root(schema, viewer)

    from(d in Document,
      where: d.id in subquery(ids),
      where: fragment("jsonb_typeof(?->'documentId') = 'string'", d.content),
      where: fragment("jsonb_typeof(?->'documentType') = 'string'", d.content),
      where: fragment("jsonb_typeof(?->'fieldPath') = 'string'", d.content),
      where: ^open_root,
      group_by: fragment("?->>'fieldPath'", d.content),
      select: {fragment("?->>'fieldPath'", d.content), count()}
    )
    |> Repo.all()
    |> Map.new()
  end

  # ViewerClamp uses the same field policy for every row, with at most two
  # cases for owner_only fields: the viewer owns the row, or they do not.
  defp visible_open_root(schema, viewer) do
    other = readable_fields(schema, viewer, nil)
    owner_id = viewer && viewer.user_id
    owner = if owner_id, do: readable_fields(schema, viewer, owner_id), else: other
    other_root = open_root(other, viewer)

    if owner == other do
      other_root
    else
      owned =
        dynamic([d], fragment("coalesce(? = ?, false)", d.owner_id, type(^owner_id, :binary_id)))

      owner_root = open_root(owner, viewer)
      dynamic((^owned and ^owner_root) or (not (^owned) and ^other_root))
    end
  end

  defp readable_fields(schema, viewer, owner_id) do
    ViewerClamp.for_viewer(%{content: @probe, owner_id: owner_id}, schema, viewer).content
  end

  defp open_root(%{"documentId" => _, "documentType" => _, "fieldPath" => _} = readable, viewer) do
    open =
      if Map.has_key?(readable, "state") do
        dynamic([d], fragment("?->'state' IS DISTINCT FROM '\"resolved\"'::jsonb", d.content))
      else
        dynamic(true)
      end

    root =
      if Map.has_key?(readable, "parentCommentId") do
        blank_parent =
          dynamic(
            [d],
            fragment(
              "coalesce(?->'parentCommentId', 'null'::jsonb) IN ('null'::jsonb, '\"\"'::jsonb)",
              d.content
            )
          )

        if match?(%CallerContext{is_admin: false}, viewer) do
          # ViewerClamp also removes ciphertext, independent of the schema.
          dynamic(
            [d],
            ^blank_parent or
              fragment(
                "jsonb_typeof(?->'parentCommentId') = 'object' AND jsonb_exists(?->'parentCommentId', '_bpenc')",
                d.content,
                d.content
              )
          )
        else
          blank_parent
        end
      else
        dynamic(true)
      end

    dynamic(^open and ^root)
  end

  defp open_root(_readable, _viewer), do: dynamic(false)
end
