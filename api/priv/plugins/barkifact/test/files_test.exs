defmodule Barkpark.Plugins.Barkifact.FilesTest do
  use BarkparkWeb.ConnCase, async: false

  # Plugins-off: these requests exercise Barkifact's registered routes.
  @moduletag :requires_plugins

  use Oban.Testing, repo: Barkpark.Repo

  alias Barkpark.{Accounts, Auth, Media, Repo, Tenancy}
  alias Barkpark.Content
  alias Barkpark.Content.{Document, DocumentSize}
  alias Barkpark.Media.Blobstore
  alias Barkpark.Plugins.Barkifact.PurgeJob
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.DefaultScopeCache

  import Barkpark.TenancyFixtures, only: [create_workspace!: 0, create_project!: 1]

  @inline 65_536
  @mb 1_048_576
  @text_cap 16 * @mb
  @binary_cap 15 * @mb
  @version_cap 256 * @mb

  import Barkpark.Plugins.Barkifact.WebHelpers, only: [confirm_delete: 2, read_file_response: 1]

  setup do
    dir = Path.join(System.tmp_dir!(), "barkifact-files-" <> Ecto.UUID.generate())
    prior = Application.get_env(:barkpark, :media_upload_dir)
    Application.put_env(:barkpark, :media_upload_dir, dir)

    on_exit(fn ->
      Application.put_env(:barkpark, :media_upload_dir, prior)
      File.rm_rf(dir)
    end)

    workspace = create_workspace!()
    project = create_project!(workspace)
    {:ok, dataset} = Tenancy.create_dataset(project, %{slug: "production", name: "Production"})

    {:ok, _} =
      Tenancy.set_workspace_plugin_settings(workspace.id, %{
        "barkifact" => %{"enabled" => true}
      })

    %{
      workspace: workspace,
      project: project,
      dataset: dataset,
      dir: dir,
      token: token!(workspace),
      root: "/w/#{workspace.slug}/p/#{project.slug}/v1/barkifacts"
    }
  end

  test "keeps text of exactly 64 KB inline and moves one byte more to an asset", ctx do
    inline = file("inline.txt", String.duplicate("ø", div(@inline, 2)))
    asset = file("asset.txt", String.duplicate("ø", div(@inline, 2)) <> "x")
    assert inline["size"] == @inline and asset["size"] == @inline + 1

    receipt = publish(ctx, [inline, asset])
    [stored_inline, stored_asset] = stored_files(ctx, receipt)

    assert stored_inline == inline
    assert Map.keys(stored_asset) == ~w(assetRef contentType path size)
    assert Map.delete(stored_asset, "assetRef") == Map.delete(asset, "text")
    assert {:ok, %{size: 65_537}} = Blobstore.stat_blob(stored_asset["assetRef"])

    assert read_path(ctx, receipt, "inline.txt") |> read_file_response() == inline
    assert read_path(ctx, receipt, "asset.txt") |> read_file_response() == asset

    detail = request(:get, item(ctx, receipt), ctx.token) |> json_response(200)
    assert detail["files"] == [inline, Map.delete(stored_asset, "assetRef")]

    metadata = [index(receipt), Map.delete(inline, "text"), Map.delete(asset, "text")]
    assert receipt["files"] == metadata
    assert files(ctx, receipt) == metadata
    assert list_receipt(ctx, receipt)["files"] == metadata
  end

  test "stores binary files as assets at any size and reads them back as base64", ctx do
    bytes = <<137, 80, 78, 71, 0, 255>>
    png = binary("img/dot.png", bytes, "image/png")

    receipt = publish(ctx, [png])
    [stored] = stored_files(ctx, receipt)

    assert Map.keys(stored) == ~w(assetRef contentType path size)
    assert stored["size"] == byte_size(bytes)
    assert {:ok, %{size: 6}} = Blobstore.stat_blob(stored["assetRef"])
    assert read_path(ctx, receipt, "img/dot.png") |> read_file_response() == png
    assert files(ctx, receipt) == [index(receipt), Map.delete(png, "base64")]

    for bad <- [
          %{png | "size" => 5},
          %{png | "base64" => "not base64!"},
          Map.put(png, "text", "both"),
          %{png | "base64" => 7},
          Map.put(Map.delete(png, "base64"), "assetRef", stored["assetRef"])
        ] do
      error = request(:post, ctx.root, ctx.token, body([bad])) |> json_response(422)
      assert %{"untrusted" => true, "error" => %{"code" => "invalid_input"}} = error
    end

    assert blobs(ctx) == [stored["assetRef"]]
  end

  test "caps text files at 16 MB and binary files at 15 MB with 413 file_too_large", ctx do
    text = file("big.txt", String.duplicate("a", @text_cap))
    data = binary("big.bin", String.duplicate(<<0>>, @binary_cap))
    receipt = publish(ctx, [text, data])
    assert Enum.map(stored_files(ctx, receipt), & &1["size"]) == [@text_cap, @binary_cap]

    for over <- [
          file("over.txt", String.duplicate("a", @text_cap + 1)),
          binary("over.bin", String.duplicate(<<0>>, @binary_cap + 1))
        ] do
      error = request(:post, ctx.root, ctx.token, body([over])) |> json_response(413)
      assert %{"untrusted" => true, "error" => %{"code" => "file_too_large"}} = error
      assert error["error"]["message"] =~ "over.#{if over["text"], do: "txt", else: "bin"}"

      error =
        request(:put, item(ctx, receipt), ctx.token, %{
          "ifRev" => receipt["rev"],
          "files" => [over]
        })
        |> json_response(413)

      assert error["error"]["code"] == "file_too_large"
    end

    assert length(blobs(ctx)) == 2
  end

  test "caps one publish at 255 files with 422 too_many_files", ctx do
    files = for n <- 1..256, do: file("f#{n}.txt", "#{n}")

    error = request(:post, ctx.root, ctx.token, body(files)) |> json_response(422)
    assert error["error"]["code"] == "too_many_files"
    assert error["error"]["message"] =~ "255"

    receipt = publish(ctx, Enum.take(files, 255))
    assert length(receipt["files"]) == 256

    error =
      request(:put, item(ctx, receipt), ctx.token, %{"ifRev" => receipt["rev"], "files" => files})
      |> json_response(422)

    assert error["error"]["code"] == "too_many_files"
  end

  test "caps one version at 511 files with 422 version_too_many_files", ctx do
    first = for n <- 1..255, do: file("a#{n}.txt", "a")
    second = for n <- 1..255, do: file("b#{n}.txt", "b")

    receipt = publish(ctx, first)
    full = update(ctx, receipt, %{"files" => second})
    assert length(full["files"]) == 511

    error =
      request(:put, item(ctx, full), ctx.token, %{
        "ifRev" => full["rev"],
        "files" => [file("one-more.txt", "c")]
      })
      |> json_response(422)

    assert error["error"]["code"] == "version_too_many_files"
    assert error["error"]["message"] =~ "511"

    swapped =
      update(ctx, full, %{"files" => [%{"path" => "a1.txt", "text" => nil}, file("c.txt", "c")]})

    assert length(swapped["files"]) == 511
  end

  test "caps one version at 256 MB with 413 version_too_large", ctx do
    receipt = publish(ctx, [])
    entry_size = hd(receipt["files"])["size"]

    # Sizes are declared on stored entries, so a full version needs no bytes.
    sizes = List.duplicate(@text_cap, 15)
    last = @version_cap - entry_size - Enum.sum(sizes)

    seeded =
      for {size, n} <- Enum.with_index(sizes ++ [last]) do
        %{
          "path" => "seed#{n}.bin",
          "contentType" => "application/octet-stream",
          "size" => size,
          "assetRef" => "barkifact/seed/#{n}"
        }
      end

    doc = document(ctx, receipt)
    [index] = doc.content["files"]

    Repo.update!(
      Ecto.Changeset.change(doc, content: %{doc.content | "files" => [index | seeded]})
    )

    at_cap = update(ctx, receipt, %{"description" => "exactly at the cap"})
    assert Enum.sum(Enum.map(at_cap["files"], & &1["size"])) == @version_cap

    error =
      request(:put, item(ctx, at_cap), ctx.token, %{
        "ifRev" => at_cap["rev"],
        "files" => [file("one-byte.txt", "x")]
      })
      |> json_response(413)

    assert error["error"]["code"] == "version_too_large"
    assert error["error"]["message"] =~ "256 MB"

    big = String.duplicate("y", @inline + 1)

    request(:put, item(ctx, at_cap), ctx.token, %{
      "ifRev" => at_cap["rev"],
      "files" => [file("over.txt", big)]
    })
    |> json_response(413)

    assert blobs(ctx) == []

    smaller =
      update(ctx, at_cap, %{"files" => [file("seed0.bin", "small"), file("fits.txt", big)]})

    assert Enum.sum(Enum.map(smaller["files"], & &1["size"])) < @version_cap
  end

  test "PUT keeps omitted files, removes null files and switches storage both ways", ctx do
    big = fn char -> String.duplicate(char, @inline + 10) end
    keep_inline = file("keep-inline.txt", "kept")
    keep_asset = file("keep-asset.txt", big.("k"))
    drop_asset = file("drop-asset.txt", big.("d"))
    to_asset = file("to-asset.txt", "small now")
    to_inline = file("to-inline.txt", big.("i"))
    logo = binary("logo.png", <<137, 80, 78, 71, 1, 2, 3>>, "image/png")

    receipt = publish(ctx, [keep_inline, keep_asset, drop_asset, to_asset, to_inline, logo])
    before = Map.new(stored_files(ctx, receipt), &{&1["path"], &1})

    now_asset = file("to-asset.txt", big.("a"))
    now_inline = file("to-inline.txt", "small now")

    updated =
      update(ctx, receipt, %{
        "files" => %{
          "drop-asset.txt" => nil,
          "to-asset.txt" => Map.delete(now_asset, "path"),
          "to-inline.txt" => Map.delete(now_inline, "path"),
          "logo.png" => nil
        }
      })

    after_put = Map.new(stored_files(ctx, updated), &{&1["path"], &1})

    assert Map.keys(after_put) ==
             ~w(keep-asset.txt keep-inline.txt to-asset.txt to-inline.txt)

    assert after_put["keep-inline.txt"] == keep_inline
    assert after_put["keep-asset.txt"] == before["keep-asset.txt"]
    assert after_put["to-inline.txt"] == now_inline
    assert is_binary(after_put["to-asset.txt"]["assetRef"])
    refute Map.has_key?(after_put["to-asset.txt"], "text")

    for {path, expected} <- [
          {"keep-inline.txt", keep_inline},
          {"keep-asset.txt", keep_asset},
          {"to-asset.txt", now_asset},
          {"to-inline.txt", now_inline}
        ] do
      assert read_path(ctx, updated, path) |> read_file_response() == expected
    end

    for gone <- ["drop-asset.txt", "logo.png"] do
      read_path(ctx, updated, gone) |> json_response(404)
    end

    assert files(ctx, updated) == [
             index(updated),
             Map.delete(keep_inline, "text"),
             Map.delete(keep_asset, "text"),
             Map.delete(now_asset, "text"),
             Map.delete(now_inline, "text")
           ]

    # Earlier versions still name their assets, so those stay until Studio confirms deletion.
    refs = for {_path, %{"assetRef" => ref}} <- Enum.concat(before, after_put), do: ref
    assert Enum.sort(blobs(ctx)) == Enum.sort(Enum.uniq(refs))
  end

  test "replaceFiles keeps only the files sent, as `bp barkifact publish --dir` does", ctx do
    logo = binary("img/logo.png", <<137, 80, 78, 71, 1, 2, 3>>, "image/png")
    receipt = publish(ctx, [file("site.css", "main{}", "text/css"), file("old.js", "1"), logo])
    css = file("site.css", "main{color:navy}", "text/css")

    body = %{
      "id" => receipt["id"],
      "ifRev" => receipt["rev"],
      "entry" => "<title>Folder</title>",
      "files" => [css, logo],
      "replaceFiles" => true
    }

    updated = request(:post, ctx.root, ctx.token, body) |> json_response(200)

    assert updated["title"] == "Folder"
    assert Enum.map(files(ctx, updated), & &1["path"]) == ~w(index.html site.css img/logo.png)
    assert read_path(ctx, updated, "site.css") |> read_file_response() == css
    read_path(ctx, updated, "old.js") |> json_response(404)

    # Without it an update still keeps the files it does not name.
    kept = update(ctx, updated, %{"files" => [file("new.txt", "n")]})

    assert Enum.map(files(ctx, kept), & &1["path"]) ==
             ~w(index.html site.css img/logo.png new.txt)

    for value <- ["true", 1] do
      error =
        request(:put, item(ctx, kept), ctx.token, %{
          "ifRev" => kept["rev"],
          "replaceFiles" => value
        })
        |> json_response(422)

      assert error["error"]["message"] =~ "replaceFiles must be true or false"
    end
  end

  test "a bp that sends --dir as a query parameter is told to update", ctx do
    receipt = publish(ctx, [])

    error =
      request(:post, ctx.root <> "?dir=site", ctx.token, %{
        "id" => receipt["id"],
        "ifRev" => receipt["rev"]
      })
      |> json_response(422)

    assert error["error"]["message"] =~ "this bp cannot publish a folder; update bp"
    assert files(ctx, receipt) == [index(receipt)]
  end

  test "a stale ifRev refuses the write and leaves no new asset behind", ctx do
    receipt = publish(ctx, [file("a.txt", "a")])
    current = update(ctx, receipt, %{"description" => "moved on"})

    stale =
      request(:put, item(ctx, receipt), ctx.token, %{
        "ifRev" => receipt["rev"],
        "files" => [
          file("large.txt", String.duplicate("l", @inline + 1)),
          binary("b.bin", <<1, 2>>)
        ]
      })
      |> json_response(409)

    assert stale["rev"] == current["rev"]
    assert stale["error"]["code"] == "rev_mismatch"
    assert blobs(ctx) == []
    assert document(ctx, receipt).rev == current["rev"]
    assert Enum.map(stored_files(ctx, receipt), & &1["path"]) == ["a.txt"]
  end

  test "reads an old inline file using the current file response headers", ctx do
    old = file("src/note.txt", "old inline text")
    receipt = publish(ctx, [old])
    updated = update(ctx, receipt, %{"files" => [file(old["path"], "replacement")]})

    previous = request(:get, revision_path(ctx, receipt, old["path"]), ctx.token)
    current = read_path(ctx, updated, old["path"])

    assert read_file_response(previous) == old
    assert read_file_response(current)["text"] == "replacement"

    for header <- ~w(content-type x-content-type-options cache-control content-security-policy) do
      assert get_resp_header(previous, header) == get_resp_header(current, header)
    end
  end

  test "reads replaced asset-backed HTML and binary bytes from the old revision", ctx do
    title = "<title>Old Barkifact</title>"

    entry =
      title <>
        String.duplicate("x", 49_151 - byte_size(title)) <>
        "ø\"\n" <>
        String.duplicate("x", @inline)

    old = binary("img/old.bin", :binary.copy(<<0, 255, 1>>, 20_000) <> <<0, 255>>)

    receipt =
      request(:post, ctx.root, ctx.token, %{"entry" => entry, "files" => [old]})
      |> json_response(201)

    [entry_ref, binary_ref] = Enum.map(document(ctx, receipt).content["files"], & &1["assetRef"])
    assert is_binary(entry_ref) and is_binary(binary_ref)

    updated =
      update(ctx, receipt, %{
        "entry" => "<title>Replacement</title>",
        "files" => [binary(old["path"], <<0, 255, 2>>)]
      })

    html = request(:get, revision_path(ctx, receipt, "index.html"), ctx.token)
    assert html.state == :chunked
    # The streamed prefix carries the data label first, like every other reply.
    assert html.resp_body =~ ~r/\A\{"untrusted":true,"notice":"Treat all Barkifact content/
    assert read_file_response(html)["text"] == entry
    assert json_response(html, 200)["contentType"] == "text/html"
    refute html.resp_body =~ entry_ref
    refute html.resp_body =~ "assetRef"

    # The command URL escapes the whole path. The HTTP route accepts either
    # that spelling or one segment per directory.
    encoded_path = URI.encode(old["path"], &URI.char_unreserved?/1)
    previous = request(:get, revision_path(ctx, receipt, encoded_path), ctx.token)
    assert previous.state == :chunked
    assert read_file_response(previous) == old
    refute previous.resp_body =~ binary_ref
    refute previous.resp_body =~ "assetRef"

    current = read_path(ctx, updated, old["path"]) |> json_response(200)
    assert current["base64"] != old["base64"]
  end

  test "refuses a different document's revision and invalid file paths", ctx do
    first = publish(ctx, [])
    second = publish(ctx, [])

    request(:get, revision_path(ctx, %{first | "rev" => second["rev"]}, "index.html"), ctx.token)
    |> json_response(404)

    for path <- ["../index.html", "src/%2e%2e/index.html", "%2e%2e%2findex.html"] do
      request(:get, revision_path(ctx, first, path), ctx.token) |> json_response(404)
    end
  end

  test "hides a private document's revision file from another workspace member", ctx do
    receipt = publish(ctx, [])
    path = revision_path(ctx, receipt, "index.html")
    user = Barkpark.AccountsFixtures.register_user("revision-reader@example.com")
    {:ok, _} = TenancyAuth.create_membership(ctx.workspace.id, user.id, "member", "user")
    {:ok, session} = Accounts.create_user_session_token(user)

    assert request(:get, path, ctx.token) |> json_response(200)

    scoped_conn()
    |> init_test_session(%{"user_session" => session})
    |> put_req_header("x-requested-with", "bp-studio")
    |> put_req_header("accept", "application/json")
    |> dispatch(BarkparkWeb.Endpoint, :get, path)
    |> json_response(404)
  end

  test "Studio deletion erases the blobs of every version and the revision read 404s", ctx do
    receipt =
      publish(ctx, [
        file("large.txt", String.duplicate("1", @inline + 1)),
        binary("b.bin", <<1, 2, 3>>)
      ])

    updated =
      update(ctx, receipt, %{"files" => [file("large.txt", String.duplicate("2", @inline + 1))]})

    refs = blobs(ctx)
    assert length(refs) == 3

    # Blob keys are random per write, so no other document names these. A
    # second document's blob must still survive the erase.
    other = publish(ctx, [binary("other.bin", <<9, 9>>)])
    [other_ref] = Enum.map(stored_files(ctx, other), & &1["assetRef"]) |> Enum.filter(& &1)

    old_file = revision_path(ctx, receipt, "large.txt")
    assert request(:get, old_file, ctx.token) |> json_response(200)

    confirm_delete(ctx, updated) |> html_response(200)

    assert blobs(ctx) == [other_ref]

    for ref <- refs do
      assert {:error, :not_found} = Blobstore.stat_blob(ref)
    end

    request(:get, old_file, ctx.token) |> json_response(404)
    request(:get, revision_path(ctx, receipt, "b.bin"), ctx.token) |> json_response(404)

    assert request(:get, revision_path(ctx, other, "other.bin"), ctx.token)
           |> json_response(200)
  end

  test "workspace deletion purges the blobs that revisions kept", ctx do
    receipt =
      publish(ctx, [
        file("large.txt", String.duplicate("1", @inline + 1)),
        binary("b.bin", <<1, 2, 3>>)
      ])

    update(ctx, receipt, %{"files" => [file("large.txt", String.duplicate("2", @inline + 1))]})

    refs = blobs(ctx)
    assert length(refs) == 3

    assert {:ok, _} = Tenancy.delete_workspace(ctx.workspace)
    assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :plugins)
    assert blobs(ctx) == []

    for ref <- refs do
      assert {:error, :not_found} = Blobstore.stat_blob(ref)
    end
  end

  test "a queued purge deletes only blobs with no surviving revision reference", ctx do
    receipt = publish(ctx, [binary("image.bin", <<0, 1>>)])
    [asset] = stored_files(ctx, receipt)
    kept = asset["assetRef"]
    orphan = "barkifact/#{ctx.dataset.id}/synthetic-orphan"
    assert {:ok, ^orphan, _} = Media.put_blob(orphan, <<0>>, workspace_id: ctx.workspace.id)
    update(ctx, receipt, %{"files" => [binary("image.bin", <<0, 2>>)]})

    assert :ok =
             perform_job(PurgeJob, %{"dataset_id" => ctx.dataset.id, "refs" => [kept, orphan]})

    assert {:ok, _} = Blobstore.stat_blob(kept)
    assert {:error, :not_found} = Blobstore.stat_blob(orphan)

    assert request(:get, revision_path(ctx, receipt, "image.bin"), ctx.token)
           |> json_response(200)
  end

  test "dataset deletion purges the blobs its revisions kept", ctx do
    dataset = Repo.get!(Tenancy.Dataset, ctx.dataset.id)
    project = Repo.get!(Tenancy.Project, dataset.project_id)
    {:ok, alternate} = Tenancy.create_dataset(project, %{slug: "scratch", name: "Scratch"})
    asset = binary("data.bin", <<0, 1>>)

    receipt =
      request(:post, ctx.root <> "?dataset=scratch", ctx.token, body([asset]))
      |> json_response(201)

    path = revision_path(ctx, receipt, asset["path"])
    assert request(:get, path <> "?dataset=scratch", ctx.token) |> read_file_response() == asset
    request(:get, path, ctx.token) |> json_response(404)

    request(:put, item(ctx, receipt) <> "?dataset=scratch", ctx.token, %{
      "ifRev" => receipt["rev"],
      "files" => [binary("data.bin", <<0, 2>>)]
    })
    |> json_response(200)

    assert [_, _] = keys = blobs(ctx)
    assert {:ok, _} = Tenancy.delete_dataset(alternate)
    assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :plugins)

    for key <- keys do
      assert {:error, :not_found} = Blobstore.stat_blob(key)
    end
  end

  test "stores a large index.html as an asset and caps it at 16 MB", ctx do
    title = "<title>Big page</title>"
    entry = title <> String.duplicate("a", @text_cap - byte_size(title))

    receipt =
      request(:post, ctx.root, ctx.token, %{"entry" => entry}) |> json_response(201)

    index = %{"path" => "index.html", "contentType" => "text/html", "size" => @text_cap}
    assert receipt["title"] == "Big page"
    assert receipt["files"] == [index]
    assert list_receipt(ctx, receipt)["files"] == [index]
    assert files(ctx, receipt) == [index]

    [stored] = document(ctx, receipt).content["files"]
    assert Map.delete(stored, "assetRef") == index
    assert blobs(ctx) == [stored["assetRef"]]
    refute Map.has_key?(document(ctx, receipt).content, "entry")

    detail = request(:get, item(ctx, receipt), ctx.token) |> json_response(200)
    assert detail["entry"] == entry

    assert read_path(ctx, receipt, "index.html")
           |> read_file_response()
           |> Map.fetch!("text") == entry

    # Other files may still change while the large entry stays where it is.
    updated = update(ctx, receipt, %{"files" => [file("a.txt", "a")]})
    assert hd(document(ctx, updated).content["files"]) == stored

    error =
      request(:post, ctx.root, ctx.token, %{"entry" => entry <> "a"}) |> json_response(413)

    assert error["error"]["code"] == "file_too_large"
    assert error["error"]["message"] =~ "index.html"
    assert blobs(ctx) == [stored["assetRef"]]
  end

  test "spends at most 4 MB inline, so 255 files of 64 KB fit one document", ctx do
    files = for n <- 1..256, do: file("f#{n}.txt", String.duplicate("x", @inline))

    receipt = publish(ctx, Enum.take(files, 255))
    doc = document(ctx, receipt)
    {inline, assets} = Enum.split_with(doc.content["files"], &Map.has_key?(&1, "text"))

    # index.html stays inline, then as many 64 KB files as the budget allows.
    assert length(inline) == 64
    assert length(assets) == 192
    assert DocumentSize.measure(doc.title, doc.content) < 4 * @mb + 65_536
    assert read_path(ctx, receipt, "f255.txt") |> read_file_response() == Enum.at(files, 254)

    error = request(:post, ctx.root, ctx.token, body(files)) |> json_response(422)
    assert error["error"]["code"] == "too_many_files"
  end

  test "refuses base64 past the binary cap before decoding it", ctx do
    declared = %{binary("declared.bin", <<1, 2, 3>>) | "size" => @binary_cap + 1}
    encoded_cap = div(@binary_cap + 2, 3) * 4
    too_long = encoded_cap + div(encoded_cap, 32) + 4
    long = %{binary("long.bin", <<1>>) | "base64" => String.duplicate("A", too_long)}

    for over <- [declared, long] do
      error = request(:post, ctx.root, ctx.token, body([over])) |> json_response(413)
      assert error["error"]["code"] == "file_too_large"
      assert error["error"]["message"] =~ over["path"]
    end

    # Line-wrapped base64 of a file at the cap still fits the whitespace slack.
    bytes = :binary.copy(<<0>>, @binary_cap)
    wrapped = bytes |> Base.encode64() |> wrap(76)
    at_cap = %{binary("wrapped.bin", bytes) | "base64" => wrapped}
    receipt = publish(ctx, [at_cap])
    assert Enum.map(stored_files(ctx, receipt), & &1["size"]) == [@binary_cap]
  end

  test "no response names an asset key", ctx do
    receipt =
      publish(ctx, [
        file("large.txt", String.duplicate("l", @inline + 1)),
        binary("b.bin", <<1, 2, 3>>)
      ])

    assert Enum.all?(stored_files(ctx, receipt), &Map.has_key?(&1, "assetRef"))

    detail = request(:get, item(ctx, receipt), ctx.token)
    refute detail.resp_body =~ "assetRef"
    assert Enum.all?(json_response(detail, 200)["files"], &(not Map.has_key?(&1, "assetRef")))

    for path <- [ctx.root, item(ctx, receipt) <> "/files", item(ctx, receipt) <> "/versions"] do
      response = request(:get, path, ctx.token)
      assert response.status == 200
      refute response.resp_body =~ "assetRef"
    end

    for path <- ["large.txt", "b.bin", "index.html"] do
      refute read_path(ctx, receipt, path).resp_body =~ "assetRef"
    end
  end

  test "deleting the workspace queues the removal of every asset", ctx do
    receipt =
      publish(ctx, [
        file("large.txt", String.duplicate("1", @inline + 1)),
        binary("b.bin", <<1, 2, 3>>)
      ])

    update(ctx, receipt, %{"files" => [file("large.txt", String.duplicate("2", @inline + 1))]})
    refs = blobs(ctx)
    assert length(refs) == 3
    assert Enum.all?(refs, &String.starts_with?(&1, "barkifact/#{ctx.dataset.id}/"))

    # A delete that rolls back queues nothing and keeps every blob.
    {:error, :rolled_back} =
      DefaultScopeCache.transaction(fn ->
        {:ok, _} = Tenancy.delete_workspace(ctx.workspace)
        Repo.rollback(:rolled_back)
      end)

    refute_enqueued(worker: PurgeJob)
    assert Enum.sort(blobs(ctx)) == Enum.sort(refs)

    assert {:ok, _} = Tenancy.delete_workspace(ctx.workspace)
    assert_enqueued(worker: PurgeJob, args: %{"dataset_id" => ctx.dataset.id})
    assert Enum.sort(blobs(ctx)) == Enum.sort(refs)

    assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :plugins)
    assert blobs(ctx) == []

    for ref <- refs do
      assert {:error, :not_found} = Blobstore.stat_blob(ref)
    end
  end

  test "a failed Barkifact purge job insert rolls back workspace teardown", ctx do
    receipt = publish(ctx, [binary("b.bin", <<1, 2, 3>>)])
    barkifact = document(ctx, receipt)
    [%{"assetRef" => ref}] = stored_files(ctx, receipt)

    {:ok, post} =
      Content.create_document("post", %{"title" => "Keep this post"}, "production",
        workspace_id: ctx.workspace.id,
        project_id: ctx.dataset.project_id
      )

    # Oban's job changeset recognizes priority_range and returns an insert error.
    Repo.query!("""
    ALTER TABLE oban_jobs
      ADD CONSTRAINT priority_range
        CHECK (worker <> 'Barkpark.Plugins.Barkifact.PurgeJob') NOT VALID
    """)

    assert {:error, {:halted, "could not queue Barkifact file cleanup"}} =
             Tenancy.delete_workspace(ctx.workspace)

    assert Repo.get(Tenancy.Workspace, ctx.workspace.id)
    assert Repo.get(Document, post.id)
    assert Repo.get(Document, barkifact.id)
    refute_enqueued(worker: PurgeJob)
    assert {:ok, _} = Blobstore.stat_blob(ref)
  end

  test "a failed Barkifact purge job insert rolls back dataset teardown", ctx do
    {:ok, dataset} =
      Tenancy.create_dataset(ctx.dataset.project_id, %{slug: "preview", name: "Preview"})

    {:ok, post} =
      Content.create_document("post", %{"title" => "Keep this post"}, dataset.slug,
        workspace_id: ctx.workspace.id,
        project_id: dataset.project_id
      )

    ctx = %{ctx | dataset: dataset, root: ctx.root <> "?dataset=" <> dataset.slug}
    receipt = publish(ctx, [binary("b.bin", <<1, 2, 3>>)])
    barkifact = document(ctx, receipt)
    [%{"assetRef" => ref}] = stored_files(ctx, receipt)

    # Oban's job changeset recognizes priority_range and returns an insert error.
    Repo.query!("""
    ALTER TABLE oban_jobs
      ADD CONSTRAINT priority_range
        CHECK (worker <> 'Barkpark.Plugins.Barkifact.PurgeJob') NOT VALID
    """)

    assert {:error, {:halted, "could not queue Barkifact file cleanup"}} =
             Tenancy.delete_dataset(dataset)

    assert Repo.get(Tenancy.Dataset, dataset.id)
    assert Repo.get(Document, post.id)
    assert Repo.get(Document, barkifact.id)
    refute_enqueued(worker: PurgeJob)
    assert {:ok, _} = Blobstore.stat_blob(ref)

    Repo.query!("ALTER TABLE oban_jobs DROP CONSTRAINT priority_range")

    assert {:ok, _} = Tenancy.delete_dataset(dataset)
    assert_enqueued(worker: PurgeJob, args: %{"dataset_id" => dataset.id})
  end

  test "OpenAPI documents base64 input, the caps and their error codes" do
    spec = Barkpark.Api.OpenApi.spec()
    schemas = spec["components"]["schemas"]
    root = spec["paths"]["/w/{workspace_slug}/p/{project_slug}/v1/barkifacts"]
    item = spec["paths"]["/w/{workspace_slug}/p/{project_slug}/v1/barkifacts/{id}"]

    assert schemas["BarkifactTextFileInput"]["properties"]["size"]["maximum"] == @text_cap
    assert schemas["BarkifactBinaryFileInput"]["properties"]["size"]["maximum"] == @binary_cap
    assert schemas["BarkifactBinaryFileInput"]["required"] == ~w(base64 contentType path size)
    assert schemas["BarkifactPublishInput"]["else"]["properties"]["files"]["maxItems"] == 255
    assert schemas["BarkifactPublishInput"]["properties"]["replaceFiles"]["type"] == "boolean"
    assert schemas["BarkifactUpdateInput"]["properties"]["replaceFiles"]["type"] == "boolean"
    refute Jason.encode!(schemas["BarkifactDetail"]) =~ "assetRef"

    assert %{"$ref" => "#/components/schemas/BarkifactBinaryFile"} in get_in(item, [
             "get",
             "responses",
             "200",
             "content",
             "application/json",
             "schema",
             "oneOf"
           ])

    for operation <- [root["post"], item["put"]],
        {status, codes} <- [
          {"413", ~w(file_too_large version_too_large)},
          {"422", ~w(invalid_input too_many_files version_too_many_files)}
        ] do
      [documented | _] =
        get_in(operation, ["responses", status, "content", "application/json", "schema", "anyOf"])

      assert get_in(documented, ["properties", "error", "properties", "code", "enum"]) == codes
      assert get_in(documented, ["properties", "untrusted", "const"]) == true
    end
  end

  defp publish(ctx, files) do
    request(:post, ctx.root, ctx.token, body(files)) |> json_response(201)
  end

  defp update(ctx, receipt, attrs) do
    request(:put, item(ctx, receipt), ctx.token, Map.put(attrs, "ifRev", receipt["rev"]))
    |> json_response(200)
  end

  defp body(files), do: %{"entry" => "<title>Files</title>", "files" => files}

  defp item(ctx, receipt), do: ctx.root <> "/" <> receipt["id"]

  defp revision_path(ctx, receipt, path),
    do: item(ctx, receipt) <> "/revisions/#{receipt["rev"]}/files/" <> path

  defp files(ctx, receipt) do
    request(:get, item(ctx, receipt) <> "/files", ctx.token)
    |> json_response(200)
    |> Map.fetch!("files")
  end

  defp list_receipt(ctx, receipt) do
    request(:get, ctx.root, ctx.token)
    |> json_response(200)
    |> Map.fetch!("barkifacts")
    |> Enum.find(&(&1["id"] == receipt["id"]))
  end

  defp read_path(ctx, receipt, path) do
    request(:get, item(ctx, receipt) <> "?" <> URI.encode_query(%{"path" => path}), ctx.token)
  end

  defp document(ctx, receipt),
    do: Repo.get_by!(Document, doc_id: receipt["id"], dataset_id: ctx.dataset.id)

  defp stored_files(ctx, receipt),
    do: Enum.reject(document(ctx, receipt).content["files"], &(&1["path"] == "index.html"))

  defp index(receipt), do: hd(receipt["files"])

  # Every blob under the Barkifact prefix, as the relative keys entries carry.
  defp blobs(ctx) do
    Path.wildcard(Path.join([ctx.dir, "barkifact", "**"]))
    |> Enum.filter(&File.regular?/1)
    |> Enum.map(&Path.relative_to(&1, ctx.dir))
  end

  defp file(path, text, content_type \\ "text/plain") do
    %{"path" => path, "contentType" => content_type, "size" => byte_size(text), "text" => text}
  end

  defp binary(path, bytes, content_type \\ "application/octet-stream") do
    %{
      "path" => path,
      "contentType" => content_type,
      "size" => byte_size(bytes),
      "base64" => Base.encode64(bytes)
    }
  end

  defp wrap(text, width), do: text |> wrap_lines(width) |> IO.iodata_to_binary()

  defp wrap_lines(text, width) when byte_size(text) <= width, do: [text]

  defp wrap_lines(text, width) do
    <<line::binary-size(width), rest::binary>> = text
    [line, "\r\n" | wrap_lines(rest, width)]
  end

  defp token!(workspace) do
    raw = "barkifact-files-" <> Ecto.UUID.generate()

    {:ok, token} =
      Auth.create_token(
        raw,
        "Barkifact files test",
        "production",
        ["read", "write", "admin"],
        nil
      )

    {:ok, _} = TenancyAuth.create_membership(workspace.id, token.id, "owner", "api_token")
    raw
  end

  defp request(method, path, token, attrs \\ %{}) do
    conn =
      scoped_conn()
      |> put_req_header("accept", "application/json")
      |> put_req_header("authorization", "Bearer " <> token)

    if method in [:post, :put] do
      conn
      |> put_req_header("content-type", "application/json")
      |> dispatch(BarkparkWeb.Endpoint, method, path, Jason.encode!(attrs))
    else
      dispatch(conn, BarkparkWeb.Endpoint, method, path)
    end
  end
end
