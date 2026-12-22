defmodule Barkpark.MigrationOutsideTransactionTest do
  @moduledoc """
  A migration with `@disable_ddl_transaction true` may only build or drop
  indexes `CONCURRENTLY`.

  `Barkpark.MigrationLocks` keeps a change from holding up saves by letting it
  wait 5 seconds for a table, undoing it and trying again. It cannot do that
  for a change outside a transaction, because nothing undoes the steps that are
  already done. An index build that runs beside the saves does not need it. An
  `ALTER TABLE` or a trigger does: one long read, and every save stands behind
  it.

  The check reads the source. It looks at each SQL string in the file and at
  each `Ecto.Migration` call, and names what it does not allow. A statement put
  together from variables can get past it, so it is a reminder at the right
  moment and not a proof.
  """

  use ExUnit.Case, async: true

  @priv_root Path.expand("../../priv", __DIR__)

  # Merged before this check. A migration that has run somewhere is never
  # edited (migration_manifest_test.exs), so these stay as they are. Never add
  # a name here: a new change goes in a file of its own, without the attribute.
  @merged_before ~w(
    20260527134000_flip_uniqueness_to_dataset_id.exs
    20260527141000_add_documents_scoped_list_index.exs
    20260527142000_add_documents_null_dataset_partial_index.exs
    20260704120000_schema_null_dataset_id_partial_unique.exs
    20260715121000_search_intel_workspace_unique_index.exs
    20260910100000_add_documents_title_trgm_gist_index.exs
    20261010070000_add_sha1_to_media_files.exs
    20261013170000_add_source_id_to_media_files.exs
    20261014150000_add_documents_search_slots.exs
    20261016130000_search_refresh_outside_schema_write.exs
    20261016190000_store_title_search_folds.exs
    20261017120000_index_media_asset_file_id.exs
    20261023120000_add_documents_content_refs_trgm_index.exs
    20261209110000_redact_portable_doc_search_copies.exs
  )

  # Statements that may stand outside a transaction, and words that only read.
  @allowed_sql ~r/\A(CREATE\s+(UNIQUE\s+)?INDEX\s+CONCURRENTLY|DROP\s+INDEX\s+CONCURRENTLY|REINDEX\s+\w+\s+CONCURRENTLY|ANALYZE|SELECT|SHOW|SET|RESET)\b/i
  @statement ~r/\A(ALTER|CREATE|DROP|REINDEX|TRUNCATE|LOCK|CLUSTER|VACUUM|COMMENT|GRANT|REVOKE|REFRESH|UPDATE|INSERT|DELETE|MERGE|COPY|DO|CALL)\b/i
  @writes_inside ~r/\b(UPDATE\s+[\w."]+\s+(AS\s+)?\w*\s*SET|INSERT\s+INTO|DELETE\s+FROM)\b/i

  @index_calls [:create, :create_if_not_exists, :drop, :drop_if_exists]
  @other_calls [:alter, :rename, :modify, :execute_file]

  test "a new migration outside a transaction holds only index builds that run beside the saves" do
    found =
      for dir <- Barkpark.MigrationPaths.all(priv_root: @priv_root),
          file <- Path.wildcard(Path.join(dir, "*.exs")),
          source = File.read!(file),
          source =~ "@disable_ddl_transaction true",
          not_allowed = not_allowed(source),
          not_allowed != [],
          do: {Path.basename(file), not_allowed}

    new = for {file, what} <- found, file not in @merged_before, do: "  #{file}: #{hd(what)}"

    assert new == [],
           """
           A migration with `@disable_ddl_transaction true` may only build or drop
           indexes CONCURRENTLY. These do something else:

           #{Enum.join(new, "\n")}

           Move the rest to a migration of its own, without that attribute, before or
           after this one. There it waits at most 5 seconds for a table and is tried
           again, so a long read cannot make saves wait. Out here it can.
           """

    # A name that no longer needs to be here would hide the next one.
    assert Enum.sort(@merged_before) == found |> Enum.map(&elem(&1, 0)) |> Enum.sort()
  end

  describe "what the check sees" do
    test "index builds beside the saves, and the words around them, are allowed" do
      assert not_allowed(~S'''
             defmodule A do
               @moduledoc "ALTER TABLE is mentioned here, and CREATE TRIGGER."
               @disable_ddl_transaction true
               def up do
                 # ALTER TABLE documents
                 repo().query!("SET statement_timeout = 0", [], timeout: :infinity)
                 repo().query!("CREATE INDEX CONCURRENTLY IF NOT EXISTS #{@index} ON documents (id)")
                 execute("""
                   create unique index concurrently a on b (c)
                 """)
                 create index(:documents, [:id], concurrently: true)
                 drop_if_exists(index(:documents, [:id], concurrently: true))
                 repo().query!("SELECT 1 FROM pg_index WHERE NOT indisvalid")
                 repo().query!("RESET statement_timeout")
                 raise "UPDATE this message"
               end
             end
             ''') == []
    end

    for {name, code} <- [
          {"a column", ~S|execute("ALTER TABLE documents ADD COLUMN x text")|},
          {"a column, the Ecto way", ~S|alter table(:documents), do: add(:x, :text)|},
          {"a trigger", ~S|repo().query!("  DROP TRIGGER IF EXISTS t ON documents")|},
          {"a function", ~S|execute("CREATE OR REPLACE FUNCTION f() RETURNS int AS $$ 1 $$")|},
          {"an index that stops saves", ~S|execute("CREATE INDEX a ON documents (id)")|},
          {"the same, the Ecto way", ~S|create index(:documents, [:id])|},
          {"the same, piped", ~S'index(:documents, [:id]) |> create()'},
          {"a table", ~S|create table(:x), do: add(:y, :text)|},
          {"a rule", ~S|create constraint(:documents, :c, check: "true")|},
          {"rows", ~S|repo().query!("UPDATE documents SET title = ''")|},
          {"rows inside a longer statement",
           ~S|repo().query!("WITH a AS (SELECT 1) UPDATE documents d SET title = '' FROM a")|},
          {"a second statement",
           ~S|execute("CREATE INDEX CONCURRENTLY a ON b (c); ALTER TABLE b ADD d int")|},
          {"a statement with a name put in", ~S|execute("ALTER TABLE #{@table} ADD x int")|}
        ] do
      test "not allowed: #{name}" do
        code = unquote(code)
        source = "defmodule A do\n  def up do\n    #{code}\n  end\nend"
        assert [_ | _] = not_allowed(source), "the check let this through: #{code}"
      end
    end
  end

  # ── the check ───────────────────────────────────────────────────────────

  defp not_allowed(source) do
    {_ast, found} =
      source
      |> Code.string_to_quoted!()
      |> Macro.prewalk(&unpipe/1)
      |> Macro.prewalk([], fn
        # Text about the migration, not part of it.
        {:@, _, [{name, _, _}]}, found when name in [:moduledoc, :doc] ->
          {nil, found}

        {:raise, _, _}, found ->
          {nil, found}

        {:<<>>, _, parts} = node, found ->
          text = Enum.map_join(parts, &if(is_binary(&1), do: &1, else: "x"))
          {if(found_in(text) == [], do: node, else: nil), found ++ found_in(text)}

        text, found when is_binary(text) ->
          {text, found ++ found_in(text)}

        {call, _, [_ | _]} = node, found when call in @other_calls ->
          {node, found ++ ["#{call}(...)"]}

        {call, _, [what | _]} = node, found when call in @index_calls ->
          {node, found ++ if(beside_the_saves?(what), do: [], else: ["#{call} #{name(what)}"])}

        node, found ->
          {node, found}
      end)

    Enum.uniq(found)
  end

  defp unpipe({:|>, _, [left, {call, meta, args}]}) when is_list(args),
    do: {call, meta, [left | args]}

  defp unpipe(node), do: node

  defp beside_the_saves?({kind, _, args})
       when kind in [:index, :unique_index] and is_list(args) do
    case List.last(args) do
      opts when is_list(opts) -> Keyword.keyword?(opts) and opts[:concurrently] == true
      _ -> false
    end
  end

  defp beside_the_saves?(_other), do: false

  defp name({kind, _, _}) when is_atom(kind), do: "#{kind}(...)"
  defp name(_other), do: "something"

  defp found_in(text) do
    for statement <- String.split(text, ";"),
        statement = String.trim(statement),
        not (statement =~ @allowed_sql) or statement =~ @writes_inside,
        statement =~ @statement or statement =~ @writes_inside,
        do: statement |> String.split() |> Enum.take(6) |> Enum.join(" ")
  end
end
