defmodule Barkpark.RawFileGuardTest do
  @moduledoc """
  A test that lists a source tree with a recursive glob (`**/`) reads it with
  `Barkpark.RawPath.wildcard/1` and `Barkpark.RawFile`, not with
  `Path.wildcard/1`, `File.read/1` or `File.read!/1`.

  Those three wait in line at the VM's one file server, which every async test
  uses. Scans of `api/lib` have timed out in CI on that line alone.

  The rule is per file: once a file scans a tree, none of its reads go through
  the file server. A file that only reads files it names, or lists one folder,
  is free to use `File` and `Path`.

  Not seen: a scan split over two files (one lists, another reads), and a walk
  written by hand with `File.ls!/1`.
  """
  use ExUnit.Case, async: true

  @test_root Path.expand("..", __DIR__)

  # Scans a tree both ways to compare them.
  @exempt ["barkpark/raw_file_test.exs"]

  @listings [{:Path, :wildcard}, {:RawPath, :wildcard}]
  @through_server [{:Path, :wildcard}, {:File, :read}, {:File, :read!}]

  test "no test scans a source tree through the file server" do
    scans =
      for path <- Barkpark.RawPath.wildcard(Path.join(@test_root, "**/*.{ex,exs}")),
          rel = Path.relative_to(path, @test_root),
          rel not in @exempt,
          source = Barkpark.RawFile.read!(path),
          # Every scan has both words in its source, so the rest need no parsing.
          String.contains?(source, "**") and String.contains?(source, "wildcard"),
          {:scan, calls} <- [inspect_source(source)],
          do: {rel, calls}

    # 80 when this was written. Far fewer means this test stopped seeing them.
    assert length(scans) >= 60, "only #{length(scans)} tree scans found under api/test"

    offenders = for {rel, calls} <- scans, {line, call} <- calls, do: "#{rel}:#{line}: #{call}"

    assert offenders == [], """
    These tests scan a source tree and wait in line at the VM's file server:

      #{Enum.join(offenders, "\n  ")}

    Use Barkpark.RawPath.wildcard/1 and Barkpark.RawFile.read!/1 instead. They
    return the same.
    """
  end

  describe "the rule itself" do
    test "a scan that lists or reads through the file server is caught" do
      assert {:scan, [{2, "Path.wildcard"}, {3, "File.read!"}]} =
               inspect_source("""
               for path <-
                     Path.wildcard("lib/**/*.ex"),
                   do: File.read!(path)
               """)

      # Listed directly, but still read through the server: captured, piped, or
      # with the glob in an attribute.
      for read <- ["&File.read!/1", "&(&1 |> File.read!())", "&File.read/1"] do
        assert {:scan, [{2, "File.read" <> _}]} =
                 inspect_source("""
                 @glob "lib/**/*.ex"
                 def all, do: @glob |> Barkpark.RawPath.wildcard() |> Enum.map(#{read})
                 """)
      end

      # `**` as a path part of its own, and a glob built from pieces.
      for glob <- [~S|Path.join([root, "**", "*.ex"])|, ~S|"#{root}/**/*.#{ext}"|] do
        assert {:scan, [{1, "Path.wildcard"}]} = inspect_source("Path.wildcard(#{glob})")
      end
    end

    test "a direct scan is clean, with or without an alias" do
      assert {:scan, []} =
               inspect_source("""
               alias Barkpark.{RawFile, RawPath}
               for path <- RawPath.wildcard("lib/**/*.ex"), do: RawFile.read!(path)
               """)

      assert {:scan, []} =
               inspect_source("""
               for path <- Barkpark.RawPath.wildcard("lib/**/*.ex"),
                   do: Barkpark.RawFile.read!(path)
               """)
    end

    test "a file that scans no tree may use File and Path" do
      for source <- [
            ~S|for p <- Path.wildcard("test/fixtures/*.json"), do: File.read!(p)|,
            ~S|File.read!("lib/barkpark.ex") =~ "**/"|,
            ~S|@moduledoc "Reads lib/**/*.ex"; Path.wildcard("config/*.exs")|
          ] do
        assert inspect_source(source) == :no_scan, "wrongly a scan: #{source}"
      end
    end
  end

  # `{:scan, calls}` for a source that lists a tree with a recursive glob, where
  # `calls` are its `{line, call}`s through the file server; else `:no_scan`.
  defp inspect_source(source) do
    ast = source |> Code.string_to_quoted!() |> without_docs()
    calls = calls(ast)

    lists? = Enum.any?(calls, fn {_, mod, fun} -> {mod, fun} in @listings end)

    if lists? and recursive_glob?(ast) do
      through_server =
        for {line, mod, fun} <- calls, {mod, fun} in @through_server, do: {line, "#{mod}.#{fun}"}

      {:scan, through_server}
    else
      :no_scan
    end
  end

  defp without_docs(ast) do
    Macro.prewalk(ast, fn
      {:@, _, [{doc, _, _}]} when doc in [:moduledoc, :doc, :typedoc] -> nil
      node -> node
    end)
  end

  # `{line, module's last name, function}` of every remote call and capture, in
  # source order.
  defp calls(ast) do
    {_, found} =
      Macro.prewalk(ast, [], fn
        {:., meta, [{:__aliases__, _, names}, fun]} = node, acc when is_atom(fun) ->
          {node, [{meta[:line], List.last(names), fun} | acc]}

        node, acc ->
          {node, acc}
      end)

    Enum.sort(found)
  end

  # A string holding `**/`, or `"**"` as a list element with more path after it.
  defp recursive_glob?(ast) do
    {_, found?} =
      Macro.prewalk(ast, false, fn
        node, acc when is_binary(node) -> {node, acc or String.contains?(node, "**/")}
        [_ | _] = node, acc -> {node, acc or "**" in Enum.drop(node, -1)}
        node, acc -> {node, acc}
      end)

    found?
  end
end
