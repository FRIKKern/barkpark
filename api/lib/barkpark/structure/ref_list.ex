defmodule Barkpark.Structure.RefList do
  @moduledoc """
  The rows of a declared `refList` desk item (task-1d6a6fb3ddcfdebc): the
  documents a document's reference array points at, in array order, with the
  array's separators as dividers. Sanity builds this in code:

      S.listItem().title('Meny').child(async () => {
        const {entries} = await client.fetch('*[_id == "menu"][0]')
        return S.list().items(entries.map(e => e._ref ? S.documentListItem()… : S.divider()))
      })

  Declared as

      {"kind": "refList", "title": "Meny", "type": "menu", "documentId": "menu",
       "field": "content.entries", "separators": ["divider", "separator"]}

  The source document is read PUBLISHED, as the desk itself is ("publish to
  apply"). A member with a `_ref` becomes a document row; a member whose
  `_type` is one of `separators` (default `divider` and `separator`) becomes a
  divider titled by its `title`; anything else is left out. A row's title is
  its document's newest (draft first). A reference to no document keeps its
  place as a row that states the missing id; one the viewer may not read is
  left out.

  Every read runs under the caller's whole document scope (workspace,
  project, caller, grants) and the viewer's projection: a source the caller
  may not read lists nothing, and rows show only what the viewer may read.
  """

  alias Barkpark.Content
  alias Barkpark.Content.{DraftId, Schema}
  alias Barkpark.Structure.{DocValues, Node}

  @default_separators ["divider", "separator"]

  @doc "The rows, or `{:error, reason}` when the source cannot be read."
  @spec rows(map(), String.t(), map()) :: [Node.t()] | {:error, String.t()}
  def rows(item, idx, ctx) do
    type = item["type"]
    doc_id = item["documentId"] || type
    field = item["field"]

    with {:type, true} <- {:type, is_binary(type) and type != ""},
         {:field, true} <- {:field, is_binary(field) and field != ""},
         {:ok, doc} <- source(doc_id, type, ctx) do
      doc |> DocValues.read(field) |> List.wrap() |> to_rows(item, idx, ctx)
    else
      {:type, _} -> {:error, "a refList names the document's type in \"type\""}
      {:field, _} -> {:error, "a refList names the array to read in \"field\""}
      {:error, _} = error -> error
    end
  end

  # Read under the caller's whole document scope (`ctx.read_scope`: project,
  # caller, grants), then projected for the viewer: a source the caller may not
  # read, or the viewer's projection drops, reads as not found, so neither its
  # references nor its separator titles show. The rows read the PROJECTED
  # source, so a field the viewer may not read lists nothing.
  defp source(doc_id, type, ctx) do
    scope = read_scope(ctx)

    with true <- visible_type?(type, ctx.dataset, scope),
         {:ok, doc} <- Content.get_document(doc_id, type, ctx.dataset, reader(scope)),
         [doc] <- project([doc], scope) do
      {:ok, doc}
    else
      _ -> {:error, "the published #{type} document #{inspect(doc_id)} was not found"}
    end
  end

  # The schema-visibility gate the reference reads pass through
  # (`Query.scope_as_id_read/3`'s `restrict_to_visible_types`): a caller below
  # the gate (anonymous, `public-read`) reads only a public type's documents,
  # so a private source type lists nothing.
  defp visible_type?(type, dataset, scope) do
    Schema.bypasses_visibility_gate?(scope[:caller_context]) or
      (is_binary(dataset) and
         type in Schema.public_type_names(
           dataset,
           Keyword.take(scope, [:workspace_id, :project_id, :memoize])
         ))
  end

  defp read_scope(ctx), do: Map.get(ctx, :read_scope) || ctx.scope
  defp reader(scope), do: Keyword.delete(scope, :group_projection)

  defp to_rows(entries, item, idx, ctx) do
    separators = List.wrap(item["separators"] || @default_separators)
    docs = referenced(entries, ctx)

    entries
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {%{"_ref" => ref}, _j} when is_binary(ref) and ref != "" ->
        ref_row(ref, Map.get(docs, ref, :missing))

      {%{"_type" => t} = entry, j} ->
        if t in separators,
          do: [%Node{type: :divider, id: "#{idx}-sep-#{j}", title: entry["title"]}],
          else: []

      _other ->
        []
    end)
  end

  defp ref_row(ref, :missing) do
    [
      %Node{
        id: ref,
        title: ref,
        type: :list,
        items: [],
        error: "the referenced document #{inspect(ref)} was not found"
      }
    ]
  end

  defp ref_row(_ref, :hidden), do: []

  defp ref_row(ref, doc) do
    [
      %Node{
        id: ref,
        title: doc.title || ref,
        type: :document,
        type_name: doc.type,
        doc_id: ref,
        visibility: :private
      }
    ]
  end

  # `%{published_id => newest doc | :hidden}`: one read for every reference,
  # draft and published rows both, the draft winning, under the caller's whole
  # document scope. A viewer's projection (`:group_projection`, the Desk's)
  # leaves out what the viewer may not read and redacts the rest; a row is
  # built from the PROJECTED document, so a title the viewer may not read is
  # never shown.
  defp referenced(entries, ctx) do
    ids = for %{"_ref" => ref} <- entries, is_binary(ref) and ref != "", uniq: true, do: ref
    scope = read_scope(ctx)

    found =
      (ids ++ Enum.map(ids, &DraftId.draft_id/1))
      |> Content.get_documents_by_ids(ctx.dataset, reader(scope))
      |> Map.values()
      |> Enum.sort_by(&DraftId.draft?(&1.doc_id))

    visible = found |> project(scope) |> Map.new(&{&1.doc_id, &1})

    Enum.reduce(found, %{}, fn doc, acc ->
      key = DraftId.published_id(doc.doc_id)
      Map.put(acc, key, Map.get(visible, doc.doc_id) || Map.get(acc, key, :hidden))
    end)
  end

  defp project(docs, scope) do
    case scope[:group_projection] do
      nil ->
        docs

      project ->
        docs
        |> Enum.group_by(& &1.type)
        |> Enum.flat_map(fn {type, of_type} -> project.(type, of_type) end)
    end
  end
end
