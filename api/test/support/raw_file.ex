defmodule Barkpark.RawFile do
  @moduledoc """
  `File.read/1` and friends without the VM's file server.

  `File.read!/1` sends a request to ONE process, `:file_server_2`, and waits for
  its answer. Every async test shares that process, so a test that reads all of
  `api/lib` waits in line some 1,700 times, and has timed out doing it. These
  functions read in the calling process instead. Results and errors are the
  same.

  A test that lists a source tree with a recursive glob uses this module and
  `Barkpark.RawPath`; `test/barkpark/raw_file_guard_test.exs` checks that. Reading
  one file with `File.read!/1` is fine.

  The names end in `File` and `Path` on purpose: `scripts/elixir-impacted-tests.sh`
  finds the tests that scan the tree by the text `Path.wildcard(` and `File.ls`.
  """

  @doc "Like `File.read/1`."
  @spec read(Path.t()) :: {:ok, binary()} | {:error, File.posix()}
  def read(path), do: :file.read_file(IO.chardata_to_string(path), [:raw])

  @doc "Like `File.read!/1`."
  @spec read!(Path.t()) :: binary()
  def read!(path) do
    case read(path) do
      {:ok, binary} ->
        binary

      {:error, reason} ->
        raise File.Error,
          reason: reason,
          action: "read file",
          path: IO.chardata_to_string(path)
    end
  end

  @doc "Like `File.ls!/1`."
  @spec ls!(Path.t()) :: [binary()]
  def ls!(path) do
    # `:file.list_dir/1` has no `:raw` option. This is the call the file server
    # itself makes to answer it.
    case path |> IO.chardata_to_string() |> :prim_file.list_dir() do
      {:ok, names} ->
        Enum.map(names, &IO.chardata_to_string/1)

      {:error, reason} ->
        raise File.Error,
          reason: reason,
          action: "list directory",
          path: IO.chardata_to_string(path)
    end
  end
end

defmodule Barkpark.RawPath do
  @moduledoc """
  `Path.wildcard/1` without the VM's file server. See `Barkpark.RawFile`.

  A `**` glob asks for a directory listing of every entry it meets, plain files
  included, so listing a tree costs as many requests as reading it.
  """

  @doc "Like `Path.wildcard/1`: the same matches in the same order, dotfiles left out."
  @spec wildcard(Path.t()) :: [binary()]
  def wildcard(glob) do
    glob
    |> IO.chardata_to_string()
    |> String.to_charlist()
    |> :filelib.wildcard(__MODULE__)
    |> Enum.map(&IO.chardata_to_string/1)
  end

  # The three calls `:filelib.wildcard/2` makes on the module it is given, as in
  # Elixir's own `Path.Wildcard`.

  @doc false
  def read_link_info(file), do: :file.read_link_info(file, [:raw])

  @doc false
  def read_file_info(file), do: :file.read_file_info(file, [:raw])

  @doc false
  def list_dir(dir) do
    case :prim_file.list_dir(dir) do
      {:ok, files} -> {:ok, for(file <- files, hd(file) != ?., do: file)}
      other -> other
    end
  end
end
