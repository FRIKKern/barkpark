defmodule Barkpark.RawFileTest do
  @moduledoc """
  `Barkpark.RawFile` and `Barkpark.RawPath` give what `File` and `Path` give,
  and ask the VM's file server for nothing.

  This is the one test file that scans a tree both ways, to compare them.
  """
  use ExUnit.Case, async: true

  alias Barkpark.{RawFile, RawPath}

  @globs [
    "test/support/**/*.{ex,exs}",
    "lib/barkpark/tasks/**/*.ex",
    "test/support/*.ex",
    "lib/barkpark/tasks.ex"
  ]

  test "wildcard/1 finds what Path.wildcard/1 finds, in the same order" do
    for glob <- @globs do
      expected = Path.wildcard(glob)
      assert expected != [], "#{glob} matches nothing, so it compares nothing"
      assert RawPath.wildcard(glob) == expected
    end

    assert RawPath.wildcard("no/such/dir/**/*.ex") == []
  end

  @tag :tmp_dir
  test "wildcard/1 treats dotfiles and folders like Path.wildcard/1", %{tmp_dir: dir} do
    for path <- ["top.ex", ".hidden.ex", ".dir/in_hidden.ex", "a/b/deep.ex", "a/folder.ex/x.ex"] do
      file = Path.join(dir, path)
      File.mkdir_p!(Path.dirname(file))
      File.write!(file, path)
    end

    glob = Path.join(dir, "**/*.ex")
    found = RawPath.wildcard(glob)

    assert found == Path.wildcard(glob)

    assert Enum.map(found, &Path.relative_to(&1, dir)) ==
             ["a/b/deep.ex", "a/folder.ex", "a/folder.ex/x.ex", "top.ex"]

    assert Enum.sort(RawFile.ls!(dir)) == Enum.sort(File.ls!(dir))
  end

  test "read/1 and read!/1 give the same bytes and the same errors as File" do
    assert RawFile.read!(__ENV__.file) == File.read!(__ENV__.file)
    assert RawFile.read(__ENV__.file) == File.read(__ENV__.file)

    for missing <- ["no/such/file.ex", "lib"] do
      assert {:error, _reason} = RawFile.read(missing)
      assert RawFile.read(missing) == File.read(missing)

      assert error_of(fn -> RawFile.read!(missing) end) ==
               error_of(fn -> File.read!(missing) end)
    end

    assert error_of(fn -> RawFile.ls!("no/such/dir") end) ==
             error_of(fn -> File.ls!("no/such/dir") end)
  end

  test "nothing here asks the file server" do
    glob = "test/support/**/*.ex"

    # CONTROL: the count sees the requests File and Path make.
    assert file_server_requests(fn -> File.read!("mix.exs") end) > 0
    assert file_server_requests(fn -> File.ls!("test/support") end) > 0
    assert file_server_requests(fn -> Path.wildcard(glob) end) > 100

    assert file_server_requests(fn -> RawFile.read!("mix.exs") end) == 0
    assert file_server_requests(fn -> RawFile.ls!("test/support") end) == 0
    assert file_server_requests(fn -> RawPath.wildcard(glob) end) == 0
  end

  defp error_of(fun), do: Exception.message(catch_error(fun.()))

  # The messages `fun` sends to `:file_server_2`, counted by tracing the process
  # that runs it.
  defp file_server_requests(fun) do
    test = self()
    server = Process.whereis(:file_server_2)

    pid =
      spawn_link(fn ->
        receive do: (:go -> :ok)
        fun.()
        send(test, {:done, self()})
        receive do: (:stop -> :ok)
      end)

    :erlang.trace(pid, true, [:send])
    send(pid, :go)
    assert_receive {:done, ^pid}, 10_000

    # Trace messages may arrive after `:done`; this one arrives after them all.
    ref = :erlang.trace_delivered(pid)
    assert_receive {:trace_delivered, ^pid, ^ref}, 10_000
    send(pid, :stop)

    count_sends(pid, [server, :file_server_2], 0)
  end

  defp count_sends(pid, targets, count) do
    receive do
      {:trace, ^pid, :send, _message, to} ->
        count_sends(pid, targets, if(to in targets, do: count + 1, else: count))
    after
      0 -> count
    end
  end
end
