defmodule Barkpark.Media.BlobstoreListPrefixTest do
  @moduledoc """
  `Blobstore.list_prefix/1`, the store-side listing the Barkifact orphan
  sweep compares against rows (#36382). The S3 backend is driven against a
  `Req.Test` stub through the config's `req_options` seam, as in
  `Barkpark.Media.Blobstore.S3Test`; `async: false` for the same reason
  (the backend switch is process-global config).
  """
  use ExUnit.Case, async: false

  alias Barkpark.Media.Blobstore

  defp put_storage(storage) do
    previous = Application.get_env(:barkpark, :media_storage)
    Application.put_env(:barkpark, :media_storage, storage)
    on_exit(fn -> Application.put_env(:barkpark, :media_storage, previous) end)
  end

  test "S3 follows continuation tokens and strips the bucket namespace" do
    put_storage(
      backend: :s3,
      s3: [
        endpoint: "https://test.r2.example.com",
        bucket: "bp-test-bucket",
        region: "auto",
        access_key_id: "k",
        secret_access_key: "s",
        key_prefix: "tenant-a",
        req_options: [plug: {Req.Test, __MODULE__}]
      ]
    )

    parent = self()

    Req.Test.stub(__MODULE__, fn conn ->
      query = URI.decode_query(conn.query_string)
      send(parent, {:listed, conn.method, conn.request_path, query})

      body =
        case query["continuation-token"] do
          nil ->
            page(
              [{"tenant-a/barkifact/d1/aa", 3, "2026-01-02T03:04:05.000Z"}],
              "true",
              "next&amp;1"
            )

          "next&1" ->
            page([{"tenant-a/barkifact/d1/bb", 7, "2026-02-01T00:00:00.000Z"}], "false", nil)
        end

      conn
      |> Plug.Conn.put_resp_content_type("application/xml")
      |> Plug.Conn.send_resp(200, body)
    end)

    assert {:ok, objects} = Blobstore.list_prefix("barkifact/")

    assert objects == [
             %{key: "barkifact/d1/aa", size: 3, modified_at: ~U[2026-01-02 03:04:05.000Z]},
             %{key: "barkifact/d1/bb", size: 7, modified_at: ~U[2026-02-01 00:00:00.000Z]}
           ]

    assert_received {:listed, "GET", "/bp-test-bucket/", first}
    assert first["list-type"] == "2" and first["prefix"] == "tenant-a/barkifact/"
    assert_received {:listed, "GET", _path, %{"continuation-token" => "next&1"}}
  end

  test "S3 reports a failed listing instead of an empty one" do
    put_storage(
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

    Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 403, "<Error/>"))
    assert {:error, {:unexpected_status, 403}} = Blobstore.list_prefix("barkifact/")
  end

  test "local lists regular files under the prefix, and an absent prefix as empty" do
    dir = Path.join(System.tmp_dir!(), "bp-list-" <> Ecto.UUID.generate())
    prior = Application.get_env(:barkpark, :media_upload_dir)
    Application.put_env(:barkpark, :media_upload_dir, dir)
    put_storage(backend: :local)

    on_exit(fn ->
      Application.put_env(:barkpark, :media_upload_dir, prior)
      File.rm_rf(dir)
    end)

    assert {:ok, []} = Blobstore.list_prefix("barkifact/")

    File.mkdir_p!(Path.join(dir, "barkifact/d1"))
    File.write!(Path.join(dir, "barkifact/d1/aa"), "abc")
    File.write!(Path.join(dir, "barkifact/d1/.aa.part"), "tmp")
    File.mkdir_p!(Path.join(dir, "2026/01"))
    File.write!(Path.join(dir, "2026/01/media.png"), "x")
    File.touch!(Path.join(dir, "barkifact/d1/aa"), 1_767_225_600)

    assert {:ok, [%{key: "barkifact/d1/aa", size: 3, modified_at: at}]} =
             Blobstore.list_prefix("barkifact/")

    assert DateTime.to_unix(at) == 1_767_225_600
    assert {:error, :invalid_path} = Blobstore.list_prefix("../")
    assert {:error, :invalid_path} = Blobstore.list_prefix("barkifact")
  end

  defp page(objects, truncated, token) do
    contents =
      for {key, size, at} <- objects,
          do:
            "<Contents><Key>#{key}</Key><LastModified>#{at}</LastModified><Size>#{size}</Size></Contents>"

    next = if token, do: "<NextContinuationToken>#{token}</NextContinuationToken>", else: ""

    ~s(<?xml version="1.0" encoding="UTF-8"?><ListBucketResult><IsTruncated>#{truncated}</IsTruncated>) <>
      Enum.join(contents) <> next <> "</ListBucketResult>"
  end
end
