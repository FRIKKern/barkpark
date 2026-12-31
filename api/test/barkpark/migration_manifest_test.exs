defmodule Barkpark.MigrationManifestTest do
  @moduledoc """
  Checks for edits to shipped migrations and unbounded lock waits in new ones.

  ## The incident

  `20260719010000_add_cycle_correction_quarantine_promotion.exs` shipped in
  `2e0ca88c7a` and was then edited IN PLACE by six later commits
  (`a0357fff38`, `5a7aa8616a`, `223c1264da`, `fbd25ff938`, `d3b7cb1789`,
  `d6c6f94af9`). Its `barkpark_bind_document_revision()` trigger function
  changed shape in the process. Migrations never re-run: every database that
  applied the version before the last edit keeps the OLD object forever, while
  `mix ecto.migrations` reports zero pending — that check reads a row in
  `schema_migrations`, not the object the migration claims to have produced. It
  cost PDS wave 22 an entire wrong root cause (a phantom "OTP 28 divergence").

  ## What this test does

  It hashes every file in each migrations directory and compares against that
  directory's committed `MANIFEST.sha256`. Editing a shipped migration's bytes
  now reds HERE, at the edit, naming the file — instead of silently forking the
  fleet's schema for months.

  The same scan checks migrations that disable Ecto's transaction. Only
  concurrent index changes belong there. Put other statements in a separate
  migration so Barkpark.MigrationLocks can limit how long they wait for a lock.

  The directories are `Barkpark.MigrationPaths.all/1`: `priv/repo/migrations`
  plus every `priv/plugins/<name>/migrations` and
  `priv/capabilities/<name>/migrations` folder on disk. That is every directory
  the migrator can apply. A plugin switched off on one instance is switched on
  on another, so its shipped files need the same protection; each folder carries
  its own `MANIFEST.sha256`.

  ## Regenerate (from the repo root) after ADDING a migration

      ( cd api/priv/repo/migrations && shasum -a 256 *.exs ) > api/priv/repo/migrations/MANIFEST.sha256

  For a plugin folder, substitute its directory, e.g.
  `api/priv/plugins/<name>/migrations`.

  (`sha256sum` emits the identical `<hash>  <name>` format, if that is what you
  have.) Regenerating is the right response to a NEW file. It is NOT the right
  response to a CHANGED one — see the failure message.
  """

  use ExUnit.Case, async: true

  @priv_root Path.expand("../../priv", __DIR__)
  @api_root Path.expand("../..", __DIR__)

  # These shipped before the rule. The manifest still checks every digest.
  @legacy [
    # These change tables, extensions, functions or statistics.
    "repo/migrations/20260910100000_add_documents_title_trgm_gist_index.exs",
    "repo/migrations/20261010070000_add_sha1_to_media_files.exs",
    "repo/migrations/20261013170000_add_source_id_to_media_files.exs",
    "repo/migrations/20261014150000_add_documents_search_slots.exs",
    "repo/migrations/20261016130000_search_refresh_outside_schema_write.exs",
    "repo/migrations/20261016190000_store_title_search_folds.exs",
    "repo/migrations/20261017120000_index_media_asset_file_id.exs",
    "repo/migrations/20261023120000_add_documents_content_refs_trgm_index.exs",
    "repo/migrations/20261209110000_redact_portable_doc_search_copies.exs",
    # These use helpers, direct repo queries or generated SQL we cannot verify.
    "repo/migrations/20260902001000_add_documents_task_parent_id_index.exs",
    "repo/migrations/20260902001100_add_mutation_events_task_feed_index.exs",
    "repo/migrations/20260902120100_add_revisions_rev_index.exs",
    "repo/migrations/20260907090000_add_media_files_cursor_index.exs",
    "repo/migrations/20261013180000_add_documents_groq_pushdown_indexes.exs",
    "repo/migrations/20261015170000_add_documents_search_label_trgm_gist_index.exs",
    "repo/migrations/20261019150000_add_documents_workspace_dataset_type_index.exs",
    "repo/migrations/20261027020000_add_revisions_doc_history_index.exs",
    "repo/migrations/20261030160000_rebuild_invalid_documents_content_wikilinks_index.exs",
    "repo/migrations/20261030200000_index_fks_into_dataset_delete_tables.exs",
    "repo/migrations/20261211120100_index_mutation_events_changes_feed.exs"
  ]

  test "the directory set starts with priv/repo/migrations" do
    assert hd(Barkpark.MigrationPaths.all(priv_root: @priv_root)) ==
             Path.join(@priv_root, "repo/migrations")
  end

  for migrations_dir <- Barkpark.MigrationPaths.all(priv_root: @priv_root) do
    @migrations_dir migrations_dir
    @manifest Path.join(migrations_dir, "MANIFEST.sha256")
    @rel "api/" <> Path.relative_to(migrations_dir, @api_root)
    @regen "Regenerate (repo root): ( cd #{@rel} && shasum -a 256 *.exs ) > #{@rel}/MANIFEST.sha256"

    test "#{@rel}: shipped migrations are unchanged and new opt-outs use concurrent indexes" do
      recorded = read_manifest(@manifest)
      actual = hash_migrations(@migrations_dir)

      changed =
        for {name, hash} <- recorded, Map.has_key?(actual, name), actual[name] != hash, do: name

      assert changed == [],
             """
             a shipped migration was edited in place — add a forward migration instead

             Changed: #{Enum.join(changed, ", ")}

             A migration already applied on some database will NEVER re-run there.
             Editing its bytes changes only what FUTURE databases get, and leaves
             every existing one holding the old object with `mix ecto.migrations`
             still reporting clean. Ship the change as a NEW migration that
             CREATE OR REPLACEs / ALTERs the object forward — see
             priv/repo/migrations/20260901140000_replace_bind_document_revision_trigger_function.exs
             for the shape.

             If you are deliberately rewriting history on a migration that has
             provably never left your machine, say so in the PR and then:
             #{@regen}
             """
    end

    test "#{@rel}: MANIFEST.sha256 lists exactly the migration files on disk" do
      recorded = read_manifest(@manifest) |> Map.keys() |> Enum.sort()
      actual = migration_files(@migrations_dir) |> Enum.map(&Path.basename/1) |> Enum.sort()

      assert recorded == actual,
             """
               MANIFEST.sha256 is out of date with #{@rel}.

             Added, not yet recorded: #{inspect(actual -- recorded)}
             Recorded, now missing:   #{inspect(recorded -- actual)}

             Adding a migration is normal — record it: #{@regen}
             A file going MISSING is not: a deleted migration is the same
             permanent-divergence hazard as an amended one, because the databases
             that already ran it keep its effects.
             """
    end
  end

  @tag :tmp_dir
  test "a new migration cannot block saves after a concurrent index", %{tmp_dir: dir} do
    name = "20990101000000_add_titles.exs"

    File.write!(Path.join(dir, name), """
    defmodule AddTitles do
      use Ecto.Migration
      @disable_ddl_transaction true

      def up do
        create index(:docs, [:title], concurrently: true)
        execute("ALTER TABLE docs ADD subtitle text")
      end
    end
    """)

    error = assert_raise ExUnit.AssertionError, fn -> hash_migrations(dir) end
    assert error.message =~ name
    assert error.message =~ "ALTER TABLE docs ADD subtitle text"
    refute error.message =~ "index(:docs"
  end

  describe "lock waits outside Ecto's transaction" do
    @probe "repo/migrations/20990101000000_probe.exs"
    @create ~s|execute("CREATE UNIQUE INDEX CONCURRENTLY titles ON docs (title)")|
    @drop ~s|execute("DROP INDEX CONCURRENTLY titles")|
    @alter ~s|execute("ALTER TABLE docs ADD title text")|

    test "checks change, up and down, including optional and unique indexes" do
      for {callback, command} <- [
            {:change, "create"},
            {:up, "create_if_not_exists"},
            {:down, "drop"},
            {:down, "drop_if_exists"}
          ],
          kind <- ["index", "unique_index"] do
        index = "#{kind}(:docs, [:title]"

        for options <- ["", ", concurrently: false", ", concurrently: flag()"] do
          rejects("def #{callback}, do: #{command}(#{index}#{options}))", kind)
        end

        accepts("def #{callback}, do: #{command}(#{index}, concurrently: true))")
      end
    end

    test "a limit in a different statement cannot make an unprotected table change safe" do
      for prefix <- [
            "",
            ~s|execute("SET LOCAL lock_timeout = '5s'")|,
            ~s|execute("SET statement_timeout = 0")|
          ] do
        body = "def up do\n#{prefix}\n#{@alter}\nend"
        rejects(body, "ALTER TABLE")
        accepts(body, "")
      end

      rejects("def change, do: alter(table(:docs), do: add(:title, :text))", "alter")
      accepts("def change, do: alter(table(:docs), do: add(:title, :text))", "")
    end

    test "checks every SQL statement and both directions of execute" do
      for sql <- [
            "CREATE INDEX titles ON docs (title)",
            "DROP INDEX titles",
            "DROP TRIGGER t ON docs",
            "CREATE TRIGGER t BEFORE UPDATE ON docs EXECUTE FUNCTION audit()",
            "LOCK TABLE docs IN EXCLUSIVE MODE",
            "DROP INDEX CONCURRENTLY titles; ALTER TABLE docs DROP title"
          ] do
        rejects(~s|def up, do: execute("#{sql}")|, sql)
      end

      rejects("def up, do: #{@create}\ndef down, do: #{@alter}", "ALTER TABLE")
      rejects("def up(), do: #{@alter}", "ALTER TABLE")
      rejects("def up do\n#{@create}\n#{@alter}\nend", "ALTER TABLE")
      rollback = ~s|def change, do: execute("DROP INDEX CONCURRENTLY titles", "DROP INDEX x")|
      rejects(rollback, "DROP INDEX x")
      accepts("def up, do: #{@create}\ndef down, do: #{@drop}")

      accepts(~S'''
      def change do
        execute("""
        create unique
        index concurrently titles ON docs (title);
        """, "DROP INDEX CONCURRENTLY titles")
      end
      ''')
    end

    test "requires visible statements instead of trusting a helper or dynamic SQL" do
      for call <- [
            "Helpers.change_table()",
            "build_index()",
            ~S|execute("CREATE INDEX CONCURRENTLY #{name()} ON docs (title)")|,
            ~s|repo().query!("ALTER TABLE docs DROP title")|,
            ~s|execute(fn -> change_table() end)|,
            "create(index(:docs, columns(), concurrently: true))"
          ] do
        body = "def up, do: #{call}"
        rejects(body, hd(String.split(call, "(")))
        accepts(body, "")
      end
    end

    test "checks explicit opt-outs and leaves transactional migrations alone" do
      body = "def up, do: #{@alter}"
      rejects(body, "ALTER TABLE", "@disable_ddl_transaction flag()")
      put = "Module.put_attribute(__MODULE__, :disable_ddl_transaction, true)"
      rejects(body, "ALTER TABLE", put)
      accepts("def up, do: #{@create}", put)
      accepts("def up, do: #{@create}", "@disable_ddl_transaction true\nalias MyApp.Docs")
      accepts(body, "Module.put_attribute(__MODULE__, :disable_ddl_transaction, false)")
      accepts(body, "use Helpers")
      accepts(body, "require Helpers\nHelpers.configure()")
      accepts(body, "import Helpers\nconfigure()")
      accepts("def up, do: Helpers.change_table()", "require Helpers")
      accepts("def up, do: change_table()", "import Helpers")
      accepts(body, "@disable_ddl_transaction false")
      accepts(body, "# @disable_ddl_transaction true")
      accepts(body, ~s|@moduledoc "@disable_ddl_transaction true"|)
    end

    test "requires files and confines each exception to its original directory" do
      assert_raise ExUnit.AssertionError, ~r/no migration files/, fn -> check_locks!([]) end
      name = "20261010070000_add_sha1_to_media_files.exs"
      source = probe("def up, do: #{@alter}", "@disable_ddl_transaction true")
      legacy = {"repo/migrations/#{name}", source}
      assert_raise ExUnit.AssertionError, ~r/no migration files/, fn -> check_locks!([legacy]) end
      assert :ok = check_locks!([legacy, {@probe, probe("def change, do: :ok", "")}])

      for folder <- ["plugins", "capabilities"] do
        assert_raise ExUnit.AssertionError, ~r/ALTER TABLE/, fn ->
          check_locks!([{"#{folder}/probe/migrations/#{name}", source}])
        end
      end
    end

    defp probe(body, attribute) do
      """
      defmodule Probe do
        use Ecto.Migration
        #{attribute}
        #{body}
      end
      """
    end

    defp rejects(body, statement, attribute \\ "@disable_ddl_transaction true") do
      error =
        assert_raise ExUnit.AssertionError, fn ->
          check_locks!([{@probe, probe(body, attribute)}])
        end

      assert error.message =~ @probe
      assert error.message =~ statement
      assert error.message =~ "concurrently: true"
      assert error.message =~ "transaction"
    end

    defp accepts(body, attribute \\ "@disable_ddl_transaction true") do
      assert :ok = check_locks!([{@probe, probe(body, attribute)}])
    end
  end

  # MigrationLocks only bounds the wait inside Ecto's transaction. Read the
  # syntax without expanding macros or running migration code in the test VM.
  defp check_locks!(files) do
    files = Enum.reject(files, fn {path, _} -> path in @legacy end)
    assert files != [], "no migration files to check"

    Enum.each(files, fn {path, source} ->
      ast = Code.string_to_quoted!(source, file: path)

      if Enum.any?(Macro.prewalker(ast), &outside_transaction?/1) do
        unsafe = Enum.reject(statements(ast), &concurrent_index?/1)

        assert unsafe == [],
               "#{path} can hold up saves outside a transaction:\n" <>
                 Enum.map_join(unsafe, "\n", &Macro.to_string/1) <>
                 "\nUse concurrently: true or INDEX CONCURRENTLY. Move other changes to a " <>
                 "separate migration with the default transaction so lock_timeout applies."
      end
    end)
  end

  defp outside_transaction?({:@, _, [{:disable_ddl_transaction, _, [value]}]}), do: value != false

  defp outside_transaction?({{:., _, [_, :put_attribute]}, _, [_, :disable_ddl_transaction, v]}),
    do: v != false

  defp outside_transaction?(_), do: false

  defp statements({:__block__, _, nodes}), do: Enum.flat_map(nodes, &statements/1)
  defp statements({:defmodule, _, [_, [do: body]]}), do: statements(body)

  defp statements({:def, _, [{name, _, args}, [do: body]]})
       when name in [:change, :up, :down] and args in [nil, []],
       do: statements(body)

  defp statements({:use, _, [{:__aliases__, _, [:Ecto, :Migration]}]}), do: []
  defp statements({kind, _, _}) when kind in [:@, :alias, :require, :import], do: []
  defp statements({{:., _, [_, :put_attribute]}, _, [_, :disable_ddl_transaction, _]}), do: []
  defp statements(:ok), do: []
  defp statements(statement), do: [statement]

  defp concurrent_index?({command, _, [{kind, _, [_, _, opts] = args}]})
       when command in [:create, :create_if_not_exists, :drop, :drop_if_exists] and
              kind in [:index, :unique_index] do
    Macro.quoted_literal?(args) and Keyword.keyword?(opts) and
      Keyword.get_values(opts, :concurrently) == [true]
  end

  defp concurrent_index?({:execute, _, args}) when length(args) in [1, 2] do
    Enum.all?(args, fn sql ->
      is_binary(sql) and
        sql =~ ~r/\A\s*(?:CREATE\s+(?:UNIQUE\s+)?|DROP\s+)INDEX\s+CONCURRENTLY\s+[^;]+;?\s*\z/i
    end)
  end

  defp concurrent_index?(_), do: false

  defp read_manifest(manifest) do
    manifest
    |> File.read!()
    |> String.split("\n", trim: true)
    |> Map.new(fn line ->
      [hash, name] = String.split(line, "  ", parts: 2)
      {String.trim(name), hash}
    end)
  end

  defp migration_files(dir), do: Path.wildcard(Path.join(dir, "*.exs"))

  defp hash_migrations(migrations_dir) do
    files =
      for path <- migration_files(migrations_dir) do
        {Path.relative_to(path, @priv_root), File.read!(path)}
      end

    check_locks!(files)

    Map.new(files, fn {path, source} ->
      digest = :crypto.hash(:sha256, source) |> Base.encode16(case: :lower)
      {Path.basename(path), digest}
    end)
  end
end
