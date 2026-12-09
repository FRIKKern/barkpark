defmodule BarkparkWeb.Contract.BacklinksLiveTest do
  use BarkparkWeb.ConnCase, async: true
  import Ecto.Query
  alias Barkpark.{Auth, Content, Repo, TenancyFixtures}
  alias Barkpark.Content.{CallerContext, Graph}

  @ds "backlinks-live"

  setup do
    Auth.create_token("backlinks-live-token", "read", @ds, ["read"])

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "person", "title" => "Person", "visibility" => "public", "fields" => []},
        @ds
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "article",
          "title" => "Article",
          "visibility" => "public",
          "fields" => [
            %{"name" => "author", "type" => "reference", "refType" => "person"},
            %{"name" => "reviewer", "type" => "reference", "refType" => "person"},
            %{
              "name" => "people",
              "type" => "arrayOf",
              "of" => %{"type" => "reference", "refType" => "person"}
            },
            %{"name" => "mainImage", "type" => "image"},
            %{"name" => "gallery", "type" => "arrayOf", "of" => %{"type" => "image"}},
            %{"name" => "attachment", "type" => "file"},
            %{"name" => "attachments", "type" => "arrayOf", "of" => %{"type" => "file"}},
            %{"name" => "details", "type" => "object"},
            %{"name" => "secret", "type" => "reference", "private" => true},
            %{"name" => "description", "type" => "string", "private" => true}
          ]
        },
        @ds
      )

    {:ok, target} =
      Content.create_document("person", %{"_id" => "target", "title" => "Target"}, @ds)

    %{target: target}
  end

  defp draft!(id, fields) do
    {:ok, doc} =
      Content.create_document("article", Map.merge(%{"_id" => id, "title" => id}, fields), @ds)

    doc
  end

  defp backlinks(id, token \\ "backlinks-live-token") do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> get("/v1/data/backlinks/#{@ds}/#{id}")
    |> json_response(200)
    |> Map.fetch!("result")
  end

  test "draft-only source and target work before projection, once per logical source" do
    draft!("source", %{
      "author" => "target",
      "reviewer" => "target",
      "description" => "secret text"
    })

    for id <- ["target", "drafts.target"] do
      assert %{"count" => 1, "backlinks" => [row]} = backlinks(id)
      assert row["from_doc_id"] == "source"
      assert row["via_field"] == "author"
      assert row["description"] == nil
    end

    # The public graph remains projection-based; this change belongs to used-in.
    assert Graph.reverse_referencers("target", dataset: @ds) == []
  end

  test "bare arrays and reference objects are found; arbitrary strings are not" do
    draft!("array", %{"people" => ["target", "target"]})
    draft!("object", %{"reviewer" => %{"_ref" => "target", "_weak" => true}})
    draft!("text", %{"description" => "target"})
    draft!("private", %{"secret" => "target"})
    assert %{"count" => 2, "backlinks" => rows} = backlinks("target")
    assert Enum.sort(Enum.map(rows, & &1["from_doc_id"])) == ["array", "object"]

    assert Map.new(rows, &{&1["from_doc_id"], &1["via_field"]}) ==
             %{"array" => "people", "object" => "reviewer"}

    # An older projection must not reintroduce a field the live read hides.
    {:ok, _} = Content.publish_document("private", "article", @ds)
    {:ok, _} = Content.add_edge("private", "target", "secret", dataset: @ds)
    assert %{"count" => 2, "backlinks" => rows} = backlinks("target")
    assert Enum.sort(Enum.map(rows, & &1["from_doc_id"])) == ["array", "object"]

    Auth.create_token("backlinks-admin", "admin", @ds, ["read", "admin"])
    assert %{"count" => 3, "backlinks" => admin_rows} = backlinks("target", "backlinks-admin")
    assert Enum.any?(admin_rows, &(&1["from_doc_id"] == "private"))
  end

  test "an image field's asset ref is found; a reference-shaped reads of its own asset are not" do
    # task-94891b81179a0855: an image field stores {asset: {_ref}, hotspot,
    # crop} — one level deeper than a reference field's bare {_ref} — and was
    # invisible to backlinks entirely before this fix.
    draft!("scalar-image", %{
      "mainImage" => %{
        "asset" => %{"_ref" => "target"},
        "hotspot" => %{"x" => 0.5, "y" => 0.5}
      }
    })

    draft!("gallery-image", %{
      "gallery" => [
        %{"asset" => %{"_ref" => "target"}},
        %{"asset" => %{"_ref" => "other-asset"}}
      ]
    })

    # Controls: a plain reference field naming the SAME id, and an image
    # field whose asset ref points elsewhere, must not be mistaken for a hit.
    draft!("unrelated-image", %{"mainImage" => %{"asset" => %{"_ref" => "other-asset"}}})

    assert %{"count" => 2, "backlinks" => rows} = backlinks("target")

    assert Enum.sort(Enum.map(rows, & &1["from_doc_id"])) == [
             "gallery-image",
             "scalar-image"
           ]

    assert Map.new(rows, &{&1["from_doc_id"], &1["via_field"]}) ==
             %{"scalar-image" => "mainImage", "gallery-image" => "gallery"}
  end

  test "a file field's asset ref is found, same shape as image (task-7150f77eb6fbc640)" do
    # A post whose `file` field "attachment" holds {asset: {_ref}} was
    # invisible to backlinks entirely (#22042 added the image/arrayOf-image
    # arms, not file) -- confirmed live: filter[_references]=<id> (the
    # generic cross-field filter, task-cecd2cb193365b71) matched it, but
    # backlinks did not.
    draft!("scalar-file", %{"attachment" => %{"asset" => %{"_ref" => "target"}}})

    draft!("gallery-file", %{
      "attachments" => [
        %{"asset" => %{"_ref" => "target"}},
        %{"asset" => %{"_ref" => "other-asset"}}
      ]
    })

    draft!("unrelated-file", %{"attachment" => %{"asset" => %{"_ref" => "other-asset"}}})

    assert %{"count" => 2, "backlinks" => rows} = backlinks("target")

    assert Enum.sort(Enum.map(rows, & &1["from_doc_id"])) == [
             "gallery-file",
             "scalar-file"
           ]

    assert Map.new(rows, &{&1["from_doc_id"], &1["via_field"]}) ==
             %{"scalar-file" => "attachment", "gallery-file" => "attachments"}
  end

  test "draft and published twins plus two projected edges produce one card" do
    draft!("source", %{"author" => "target", "reviewer" => "target"})
    {:ok, _} = Content.publish_document("source", "article", @ds)

    {:ok, _} =
      Content.create_document(
        "article",
        %{"_id" => "source", "title" => "Draft title", "author" => "target"},
        @ds
      )

    {:ok, _} = Content.add_edge("source", "target", "author", dataset: @ds)
    {:ok, _} = Content.add_edge("source", "target", "reviewer", dataset: @ds)
    assert %{"count" => 1, "backlinks" => [row]} = backlinks("target")
    assert row["title"] == "Draft title"
  end

  test "projected plugin links need a readable source reference for non-admins" do
    draft!("plugin-source", %{})

    {:ok, _} =
      Content.add_edge("plugin-source", "target", "plugin-link",
        dataset: @ds,
        plugin_source: "example"
      )

    assert %{"count" => 0, "backlinks" => []} = backlinks("target")

    Auth.create_token("backlinks-admin", "admin", @ds, ["read", "admin"])
    assert %{"count" => 1, "backlinks" => [row]} = backlinks("target", "backlinks-admin")
    assert row["from_doc_id"] == "plugin-source"
    assert row["plugin_source"] == "example"
  end

  test "live holders obey tenant, owner and grant scope", %{target: target} do
    source = draft!("source", %{"author" => "target"})
    other = TenancyFixtures.create_workspace!()
    project = TenancyFixtures.create_project!(other)

    {:ok, _} =
      Content.create_document(
        "article",
        %{"_id" => "foreign", "title" => "Foreign", "author" => "target"},
        @ds,
        workspace_id: other.id,
        project_id: project.id
      )

    opts = [dataset: @ds, workspace_id: target.workspace_id, project_id: target.project_id]
    assert [%{from_doc_id: "source"}] = Graph.backlinks("target", opts)
    assert Graph.backlinks("target", Keyword.put(opts, :grant_scoped, true)) == []
    # A source owned by another editor must never become a backlink stub.
    Repo.update_all(from(d in Content.Document, where: d.id == ^source.id),
      set: [owner_id: Ecto.UUID.generate()]
    )

    # Graph's keyed hydration is unconditional, including malformed ownership
    # on an otherwise plain schema. The live read must retain that protection.
    assert Graph.backlinks(
             "target",
             Keyword.put(opts, :caller_context, CallerContext.anonymous())
           ) == []

    Repo.update_all(from(d in Content.Document, where: d.id == ^source.id), set: [owner_id: nil])
    owner_id = Ecto.UUID.generate()

    Repo.update_all(from(d in Content.Document, where: d.id == ^target.id),
      set: [owner_id: owner_id]
    )

    # A readable source cannot reveal relationships to an unreadable target.
    assert Graph.backlinks(
             "target",
             Keyword.put(opts, :caller_context, CallerContext.anonymous())
           ) == []

    assert [%{from_doc_id: "source"}] =
             Graph.backlinks(
               "target",
               Keyword.put(opts, :caller_context, %CallerContext{
                 principal_type: :user,
                 user_id: owner_id
               })
             )
  end

  # task-09a413c1d4d582d3: several ids in one request, each answered as its own read.
  defp backlinks_many(query, token \\ "backlinks-live-token") do
    conn = scoped_conn()
    conn = if token, do: put_req_header(conn, "authorization", "Bearer " <> token), else: conn
    get(conn, "/v1/data/backlinks/#{@ds}?" <> query)
  end

  test "the batch read answers each id exactly as the single read does" do
    {:ok, _} = Content.create_document("person", %{"_id" => "other", "title" => "Other"}, @ds)
    draft!("by-target", %{"author" => "target"})
    draft!("by-both", %{"author" => "target", "reviewer" => "other"})

    by_id =
      backlinks_many("ids=target,other,nobody,target")
      |> json_response(200)
      |> get_in(["result", "byId"])

    assert Map.keys(by_id) |> Enum.sort() == ["nobody", "other", "target"]

    for id <- ["target", "other"] do
      assert by_id[id] == backlinks(id), "#{id} differs from its single read"
    end

    assert by_id["target"]["count"] == 2
    assert by_id["nobody"] == %{"backlinks" => [], "count" => 0}
  end

  test "the batch read wants 1 to 100 ids, and a token or preview" do
    assert %{"error" => %{"code" => "validation_failed"}} =
             backlinks_many("ids=") |> json_response(422)

    assert %{"error" => %{"code" => "validation_failed"}} =
             backlinks_many("") |> json_response(422)

    many = Enum.map_join(1..101, ",", &"d#{&1}")

    assert %{"error" => %{"code" => "validation_failed"}} =
             backlinks_many("ids=" <> many) |> json_response(422)

    hundred = Enum.map_join(1..100, ",", &"d#{&1}")

    assert map_size(
             backlinks_many("ids=" <> hundred)
             |> json_response(200)
             |> get_in(["result", "byId"])
           ) == 100

    assert backlinks_many("ids=target", nil).status == 404
  end
end
