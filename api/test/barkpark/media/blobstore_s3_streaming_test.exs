defmodule Barkpark.Media.Blobstore.S3StreamingTest do
  @moduledoc """
  task-19d58b8926a7e8eb (#23291): with the media upload ceiling at 500 MB, the
  S3 backend must not hold an original in memory. `put_file/3` streams the
  source file with an explicit `content-length` (S3 needs one; Req refuses a
  streamed body without it), and a cold `ensure_local/1` writes the body to
  disk as it arrives, refusing one past the ceiling.

  `async: false`: the storage backend and the ceiling are app env.
  """
  use Barkpark.DataCase, async: false

  alias Barkpark.Media
  alias Barkpark.Media.Blobstore.S3

  defp put_media_storage do
    previous = Application.get_env(:barkpark, :media_storage)

    Application.put_env(:barkpark, :media_storage,
      backend: :s3,
      s3: [
        endpoint: "https://test.r2.example.com",
        bucket: "bp-test-bucket",
        region: "auto",
        access_key_id: "k",
        secret_access_key: "s",
        req_options: [plug: {Req.Test, __MODULE__}]
      ]
    )

    on_exit(fn -> Application.put_env(:barkpark, :media_storage, previous) end)
  end

  defp put_ceiling(bytes) do
    previous = Application.get_env(:barkpark, :media_upload_ceiling_bytes)
    Application.put_env(:barkpark, :media_upload_ceiling_bytes, bytes)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:barkpark, :media_upload_ceiling_bytes, previous),
        else: Application.delete_env(:barkpark, :media_upload_ceiling_bytes)
    end)
  end

  defp unique_rel(name), do: "test/s3-stream/#{System.unique_integer([:positive])}/#{name}"

  test "put_file/3 streams the source with an explicit content-length" do
    put_media_storage()
    rel = unique_rel("big.tif")
    bytes = :binary.copy("abcdefgh", 40_000)
    src = Path.join(System.tmp_dir!(), "s3-stream-src-#{System.unique_integer([:positive])}")
    File.write!(src, bytes)
    on_exit(fn -> File.rm(src) end)
    on_exit(fn -> File.rm(Media.file_path(rel)) end)
    test_pid = self()

    Req.Test.stub(__MODULE__, fn conn ->
      case conn.method do
        "PUT" ->
          {:ok, body, conn} = Plug.Conn.read_body(conn, length: 10_000_000)
          send(test_pid, {:put, body, conn.req_headers})
          Plug.Conn.send_resp(conn, 200, "")

        "HEAD" ->
          conn
          |> Plug.Conn.put_resp_header("content-length", Integer.to_string(byte_size(bytes)))
          |> Plug.Conn.send_resp(200, "")
      end
    end)

    assert {:ok, %{received: 320_000, stored: 320_000}} =
             S3.put_file(rel, src, content_type: "image/tiff")

    assert_received {:put, ^bytes, headers}
    assert {"content-length", "320000"} in headers
  end

  test "a cold ensure_local/1 writes the body to disk and keeps a body under the ceiling" do
    put_media_storage()
    put_ceiling(1_000_000)
    rel = unique_rel("cold.bin")
    full = Media.file_path(rel)
    on_exit(fn -> File.rm_rf(Path.dirname(full)) end)
    body = :binary.copy("z", 900_000)

    Req.Test.stub(__MODULE__, fn conn -> Plug.Conn.send_resp(conn, 200, body) end)

    assert {:ok, ^full} = S3.ensure_local(rel)
    assert File.read!(full) == body
    assert Path.wildcard(full <> ".part-*") == []
  end

  test "a cold body past the ceiling is refused and nothing is cached" do
    put_media_storage()
    put_ceiling(1_000)
    rel = unique_rel("over.bin")
    full = Media.file_path(rel)
    on_exit(fn -> File.rm_rf(Path.dirname(full)) end)

    Req.Test.stub(__MODULE__, fn conn ->
      Plug.Conn.send_resp(conn, 200, :binary.copy("x", 1_001))
    end)

    assert {:error, :storage_unavailable} = S3.ensure_local(rel)
    refute File.exists?(full)
    assert Path.wildcard(full <> ".part-*") == []
  end

  # R1 P2: a transfer that raises leaves no `.part` behind.
  test "a transfer that raises removes its .part file" do
    put_media_storage()
    rel = unique_rel("boom.bin")
    full = Media.file_path(rel)
    on_exit(fn -> File.rm_rf(Path.dirname(full)) end)

    Req.Test.stub(__MODULE__, fn _conn -> raise "connection torn mid-body" end)

    assert_raise RuntimeError, ~r/torn/, fn -> S3.ensure_local(rel) end
    refute File.exists?(full)
    assert File.dir?(Path.dirname(full))
    assert Path.wildcard(full <> ".part-*") == []
  end
end
