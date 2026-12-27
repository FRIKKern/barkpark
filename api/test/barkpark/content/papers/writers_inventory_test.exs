defmodule Barkpark.Content.Papers.WritersInventoryTest do
  @moduledoc """
  Every function in `api/lib` that writes a `documents` row is named in
  `Barkpark.Content.Papers.Writers`, as recording a revision or exempt with a
  reason (#28410). The scan reads the source; nothing runs.

  A write site is a `Repo.update/insert/update_all/insert_all` (or
  `Writers.update_with_revision`) call whose
  target is a document (`Document.changeset`, `from(d in Document)`,
  `%Document{}`, `insert_all(Document, …)`, or a `Repo.update(changeset)` in a
  function that took or built a `%Document{}`), or a raw query or COPY stream
  whose SQL is an `UPDATE`, `INSERT INTO` or `COPY` of `documents`, or of a
  table named at run time (a bundle import), a staging `qi(tmp)` aside. The
  write is named by its module and the `def`/`defp` around it.
  """
  # Reads the whole tree. The group starts when every test file is loaded, so the
  # 60 s clock does not run while this lane is still compiling them.
  use ExUnit.Case, async: true, group: :whole_tree

  alias Barkpark.Content.Papers.Writers

  @lib Path.expand("../../../../lib", __DIR__)

  @write ~r/Repo\.(update|update!|update_all|insert|insert!|insert_all|insert_or_update|insert_or_update!)\(|Writers\.update_with_revision\(/
  @query ~r/(Repo|SQL|repo)\.(query!?|stream)\(/
  @target ~r/Document\.changeset|\bin Document\b|%Document\{\}\s*\|>|_all\(\s*Document\b/
  @changeset_write ~r/Repo\.(update|insert)!?\(\s*changeset/
  @struct_in_scope ~r/%Document\{|Document\.changeset/
  @sql ~r/(UPDATE|INSERT INTO|COPY)\s+(public\.)?"?documents\b/i
  # SQL whose target table is interpolated (a bundle import names its tables at
  # run time): it can write `documents`, so it counts. A staging temp table
  # (`qi(tmp)`) is not a documents write.
  @dynamic_sql ~r/(UPDATE|INSERT INTO|COPY)\s+#\{(?!qi\(tmp\)\})/i
  @def ~r/^\s*defp?\s+([a-z_][a-zA-Z0-9_?!]*)/
  @module ~r/^\s*defmodule\s+([A-Z][\w.]*)\s+do/
  @attr ~r/^\s*@([a-z_]\w*)\s+(~S)?"""/

  @doc false
  def scan(root) do
    root
    |> Path.join("**/*.ex")
    |> Barkpark.RawPath.wildcard()
    |> Enum.flat_map(&scan_file/1)
    |> MapSet.new()
  end

  defp scan_file(path) do
    lines = path |> Barkpark.RawFile.read!() |> String.split("\n")
    indexed = Enum.with_index(lines)
    defs = for {line, i} <- indexed, [_, name] <- [Regex.run(@def, line)], do: {i, name}
    modules = for {line, i} <- indexed, [_, name] <- [Regex.run(@module, line)], do: {i, name}
    sql_attrs = sql_attributes(lines)

    for {line, i} <- indexed,
        not String.starts_with?(String.trim_leading(line), "#"),
        {start, fun} <- [last_before(defs, i)],
        {_, mod} <- [last_before(modules, i)],
        write_site?(line, lines, start, i, sql_attrs) do
      {mod, fun}
    end
  end

  # Module attributes holding a heredoc whose SQL writes `documents`; a query
  # call in a function that names one is a write site.
  defp sql_attributes(lines) do
    {names, _} =
      Enum.reduce(lines, {[], nil}, fn line, {names, open} ->
        case {open, Regex.run(@attr, line)} do
          {nil, [_, name | _]} -> {names, {name, []}}
          {nil, _} -> {names, nil}
          {{name, body}, _} -> close_attribute(names, name, [line | body], line)
        end
      end)

    names
  end

  defp close_attribute(names, name, body, line) do
    cond do
      not String.contains?(line, ~s(""")) -> {names, {name, body}}
      Regex.match?(@sql, Enum.join(body, "\n")) -> {[name | names], nil}
      true -> {names, nil}
    end
  end

  defp last_before(marks, i) do
    marks |> Enum.filter(fn {at, _} -> at <= i end) |> List.last() || {nil, nil}
  end

  defp write_site?(_line, _lines, nil, _i, _sql_attrs), do: false

  defp write_site?(line, lines, start, i, sql_attrs) do
    window = slice(lines, max(start, i - 8), i + 3)

    ecto? =
      Regex.match?(@write, line) and
        (Regex.match?(@target, window) or
           (Regex.match?(@changeset_write, line) and
              Regex.match?(@struct_in_scope, slice(lines, start, i))))

    sql? =
      Regex.match?(@query, line) and
        (Regex.match?(@sql, slice(lines, max(start, i - 15), i + 15)) or
           Regex.match?(@dynamic_sql, slice(lines, start, i + 3)) or
           Enum.any?(sql_attrs, &String.contains?(slice(lines, start, i + 2), "@" <> &1)))

    ecto? or sql?
  end

  defp slice(lines, from, to), do: lines |> Enum.slice(from..to//1) |> Enum.join("\n")

  defp registered do
    MapSet.new(Writers.all(), fn w -> {inspect(w.module), Atom.to_string(w.function)} end)
  end

  test "every documents writer in api/lib is in the list, recording or exempt" do
    missing = MapSet.difference(scan(@lib), registered())

    assert MapSet.size(missing) == 0,
           "add each to Barkpark.Content.Papers.Writers as :records_revision or :exempt " <>
             "with a reason:\n" <> Enum.map_join(missing, "\n", fn {m, f} -> "  #{m}.#{f}" end)
  end

  test "every listed writer is still a documents writer in api/lib" do
    stale = MapSet.difference(registered(), scan(@lib))

    assert MapSet.size(stale) == 0,
           "no longer found as a writer; remove from the list:\n" <>
             Enum.map_join(stale, "\n", fn {m, f} -> "  #{m}.#{f}" end)
  end

  test "each writer is in exactly one group, and every exempt one says why" do
    for w <- Writers.all() do
      assert w.records in [:revision, :exempt], inspect(w)
      assert is_binary(w.reason) and String.length(w.reason) >= 20, inspect(w)
    end

    keys = Enum.map(Writers.all(), &{&1.module, &1.function})
    assert keys == Enum.uniq(keys)
    assert Writers.recording() != [] and Writers.exempt() != []
  end

  test "the scan has something to check and catches a writer that is in neither group" do
    assert MapSet.size(scan(@lib)) >= 20

    dir = Path.join(System.tmp_dir!(), "writers-scan-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    File.write!(Path.join(dir, "new_writer.ex"), """
    defmodule Barkpark.Content.Papers.NewWriter do
      def stamp(doc, content) do
        doc
        |> Document.changeset(%{"content" => content})
        |> Repo.update()
      end
    end
    """)

    File.write!(Path.join(dir, "bundle_writer.ex"), """
    defmodule Barkpark.Tenancy.NewBundle do
      defp copy_docs, do: SQL.stream(Repo, "COPY documents FROM STDIN", [])

      defp copy_table(table, cols) do
        Ecto.Adapters.SQL.stream(Repo, "COPY \#{qi(table)} (\#{cols}) FROM STDIN", [])
      end

      defp move(table, tmp) do
        Repo.query!(
          "INSERT INTO \#{qi(table)} SELECT * FROM \#{qi(tmp)}",
          []
        )
      end

      defp stage(tmp), do: Repo.query!("COPY \#{qi(tmp)} FROM STDIN", [])
    end
    """)

    found = scan(dir)
    assert MapSet.member?(found, {"Barkpark.Content.Papers.NewWriter", "stamp"})
    assert MapSet.member?(found, {"Barkpark.Tenancy.NewBundle", "copy_docs"})
    assert MapSet.member?(found, {"Barkpark.Tenancy.NewBundle", "copy_table"})
    assert MapSet.member?(found, {"Barkpark.Tenancy.NewBundle", "move"})
    refute MapSet.member?(found, {"Barkpark.Tenancy.NewBundle", "stage"})
    refute MapSet.subset?(found, registered())
  end
end
