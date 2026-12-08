defmodule Barkpark.Content.Query.StructuralReferences do
  @moduledoc false

  import Ecto.Query

  alias Barkpark.Content.{Document, DraftId, Scope, WriteScope}
  alias Barkpark.Repo

  # Edges re-reads each candidate under its type's owner scope and checks
  # the stored field shapes against its schema before rewriting it.
  def structural_reference_candidates(pub_id, dataset, opts) do
    ids = [pub_id, DraftId.draft_id(pub_id)]

    scoped =
      Document
      |> WriteScope.scope_to_dataset(dataset, opts)
      |> Scope.scope_to_workspace(opts[:workspace_id], opts[:project_id])
      |> Scope.maybe_scope_to_grants(opts)
      |> where([d], d.doc_id not in ^ids)
      |> select([d], {d.doc_id, d.type})

    # Keep the indexed GROQ expressions together so Postgres can use both indexes.
    indexed =
      where(
        scoped,
        [d],
        fragment(
          "jsonb_path_query_array(?, 'strict $.** \\? (exists(@._ref))._ref') \\?| ?",
          d.content,
          type(^ids, {:array, :string})
        ) or
          fragment(
            "jsonb_path_query_array(?, 'strict $.** \\? (@.type == \"wikilink\").keyvalue() \\? (@.key == \"docId\" || @.key == \"target\").value') \\?| ?",
            d.content,
            type(^ids, {:array, :string})
          )
      )

    # A custom block's declared reference field can also hold a bare id. Its
    # discriminator narrows this probe, and the schema check confirms the field.
    additional =
      where(
        scoped,
        [d],
        fragment(
          ~S"""
          jsonb_path_exists(?, 'strict $.** \? (
            (@.type == "wikilink" && (
              @.doc_id == $ids[*] || @.attrs.docId == $ids[*] ||
              @.attrs.doc_id == $ids[*] || @.attrs.target == $ids[*]
            )) ||
            ((exists(@._type) || exists(@.type)) &&
              exists(@.keyvalue() \? (@.value == $ids[*])))
          )', jsonb_build_object('ids', ?::text[]))
          """,
          d.content,
          type(^ids, {:array, :string})
        )
      )

    indexed
    |> union(^additional)
    |> Repo.all()
  end
end
