defmodule BarkparkWeb.DocumentContractTest do
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Auth, Content, TenancyFixtures}

  @write "/v1/data/mutate/production"
  @read "/v1/data/doc/production/stampPost/"
  @list "/v1/data/query/production/stampPost"
  @legacy "/api/documents/stampPost"
  @attrs %{
    "_type" => "stampPost",
    "_id" => "sample",
    "title" => "Test",
    "note" => "A",
    "secret" => "Private"
  }
  @body %{
    "mutations" => [
      %{
        "create" =>
          Map.merge(@attrs, %{
            "_fieldRevs" => %{"note" => "forged"},
            "field_revs" => %{"note" => "forged"}
          })
      }
    ]
  }

  setup do
    {workspace, project} = TenancyFixtures.ensure_default_scope!()

    for {name, permissions} <- [
          {"editor", ~w(read write admin)},
          {"reader", ~w(read write)},
          {"site", ~w(public-read read)}
        ] do
      {:ok, _} =
        Auth.create_token("contract-" <> name, name, "production", permissions, workspace.id)
    end

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "stampPost",
          "title" => "Post",
          "visibility" => "public",
          "fields" => [
            %{"name" => "note", "type" => "string"},
            %{"name" => "description", "type" => "richText", "editor" => "blocks"},
            %{"name" => "secret", "type" => "string", "private" => true}
          ]
        },
        "production"
      )

    %{prefix: "/w/#{workspace.slug}/p/#{project.slug}"}
  end

  defp request(version, actor \\ "editor") do
    conn = scoped_conn() |> put_req_header("content-type", "application/json")

    conn =
      if actor, do: put_req_header(conn, "authorization", "Bearer contract-" <> actor), else: conn

    if version, do: put_req_header(conn, "x-bp-contract", version), else: conn
  end

  defp mutate(conn, body \\ @body), do: post(conn, @write, Jason.encode!(body))

  for {header, selected} <- [{nil, "0.1"}, {"", "0.1"}, {"0.1", "0.1"}, {"0.2", "0.2"}] do
    test "negotiates #{inspect(header)} for mutation, lookup and list", %{prefix: prefix} do
      header = unquote(header)
      created = mutate(request(header))
      shown = get(request(header), @read <> "sample?perspective=drafts")
      listed = get(request(header), prefix <> @list <> "?perspective=drafts")

      for conn <- [created, shown, listed] do
        assert get_resp_header(conn, "x-bp-contract") == [unquote(selected)]
      end

      assert %{"results" => [%{"document" => doc}]} = json_response(created, 200)
      assert json_response(shown, 200)["result"] == doc
      assert json_response(listed, 200)["result"]["documents"] == [doc]
      assert get_resp_header(shown, "vary") |> hd() =~ "x-bp-contract"
      refute Map.has_key?(doc, "field_revs")
      assert_stamps(doc, header)
    end
  end

  defp assert_stamps(doc, "0.2") do
    assert doc["_fieldRevs"] == Map.new(~w(title note secret), &{&1, doc["_rev"]})
  end

  defp assert_stamps(doc, _header), do: refute(Map.has_key?(doc, "_fieldRevs"))

  test "invalid and repeated headers refuse reads and writes before any mutation", %{
    prefix: prefix
  } do
    for value <- ["0.3", "1.0", "bogus", "0.2, 0.1", " 0.2"] do
      for conn <- [
            get(request(value), @read <> "sample"),
            get(request(value), @list),
            mutate(request(value)),
            post(request(value), prefix <> @write, Jason.encode!(@body)),
            get(request(value), @legacy),
            post(request(value), @read <> "sample/ops", "{}")
          ] do
        assert %{"error" => %{"code" => "invalid_contract", "request_id" => id}} =
                 json_response(conn, 400)

        assert get_resp_header(conn, "x-request-id") == [id]
      end
    end

    req = request("0.2")
    duplicate = %{req | req_headers: [{"x-bp-contract", "0.1"} | req.req_headers]}
    assert json_response(mutate(duplicate), 400)["error"]["code"] == "invalid_contract"
    assert {:error, :not_found} = Content.get_document("drafts.sample", "stampPost", "production")
  end

  test "stamps follow each batch result, projection and field visibility, never public reads" do
    patch = %{"patch" => %{"type" => "stampPost", "id" => "sample", "set" => %{"note" => "B"}}}

    body = %{"mutations" => [%{"create" => @attrs}, patch]}
    conn = mutate(request("0.2"), body)
    [a, b] = Enum.map(json_response(conn, 200)["results"], & &1["document"])
    op = %{"type" => "stampPost", "id" => "sample"}
    reviewed = BarkparkWeb.PublishReviewTestHelpers.approve(request("0.2"), @write, op)
    published = mutate(request("0.2"), %{"mutations" => [%{"publish" => reviewed}]})
    [%{"document" => pub}] = json_response(published, 200)["results"]
    assert b["_fieldRevs"]["title"] == a["_rev"]
    assert b["_fieldRevs"]["note"] == b["_rev"]

    read = get(request("0.2", "reader"), @read <> "sample") |> json_response(200)
    assert read["result"]["_fieldRevs"] == Map.take(pub["_fieldRevs"], ~w(note title))
    refute Map.has_key?(read["result"], "secret")

    list = get(request("0.2"), @list <> "?fields=note") |> json_response(200)
    assert [selected] = list["result"]["documents"]
    assert selected["_fieldRevs"] == %{"note" => pub["_rev"]}

    for actor <- [nil, "site"], path <- [@read <> "sample", @list] do
      public = get(request("0.2", actor), path)
      assert get_resp_header(public, "x-bp-contract") == ["0.2"]
      assert json_response(public, 200)["result"]
      refute public.resp_body =~ "_fieldRevs"
      refute public.resp_body =~ "field_revs"
    end

    edited = mutate(request("0.2", "reader"), %{"mutations" => [patch]})
    assert [%{"document" => echo}] = json_response(edited, 200)["results"]
    assert echo["_fieldRevs"]["note"]
    refute Map.has_key?(echo["_fieldRevs"], "secret")
  end

  test "legacy rows fall back to the document revision only for visible 0.2 fields" do
    body = %{"mutations" => [%{"createOrReplace" => @attrs, "publish" => true}]}
    assert json_response(mutate(request(nil), body), 200)
    {:ok, doc} = Content.get_document("sample", "stampPost", "production")
    Barkpark.Repo.update!(Ecto.Changeset.change(doc, field_revs: %{}))

    shown = get(request("0.2", "reader"), @read <> "sample") |> json_response(200)
    assert shown["result"]["_fieldRevs"] == %{"title" => doc.rev, "note" => doc.rev}
    refute Map.has_key?(shown["result"], "secret")

    listed = get(request("0.2", "reader"), @list <> "?fields=note") |> json_response(200)
    assert [selected] = listed["result"]["documents"]
    assert selected["_fieldRevs"] == %{"note" => doc.rev}

    assert Barkpark.Repo.reload!(doc).field_revs == %{}

    for conn <- [request("0.1"), request("0.2", nil), request("0.2", "site")] do
      result = get(conn, @read <> "sample") |> json_response(200)
      assert result["result"]["note"] == "A"
      refute Map.has_key?(result["result"], "_fieldRevs")
    end

    Barkpark.Repo.update!(
      Ecto.Changeset.change(doc, field_revs: %{"note" => "prior", "secret" => "hidden"})
    )

    partial = get(request("0.2", "reader"), @read <> "sample") |> json_response(200)
    assert partial["result"]["_fieldRevs"] == %{"title" => doc.rev, "note" => "prior"}
  end

  test "receipts cannot cross contract versions and invalid headers cannot replay a write" do
    send_write = fn version ->
      request(version) |> put_req_header("idempotency-key", "stamped") |> mutate()
    end

    first = send_write.("0.2")
    assert json_response(first, 200)
    assert json_response(send_write.("bogus"), 400)["error"]["code"] == "invalid_contract"
    mismatch = send_write.(nil)
    assert json_response(mismatch, 422)["error"]["code"] == "idempotency_key_reused"
    refute mismatch.resp_body =~ "_fieldRevs"
    replay = send_write.("0.2")
    assert get_resp_header(replay, "idempotency-replay") == ["true"]
    assert replay.resp_body == first.resp_body
  end

  test "block and field operation receipts report the saved version with private names removed" do
    block = %{"type" => "paragraph", "content" => [%{"type" => "text", "value" => "Text"}]}
    attrs = Map.put(@attrs, "blocks", [Map.put(block, "id", "p1")])
    created = mutate(request("0.2"), %{"mutations" => [%{"create" => attrs}]})
    [%{"document" => original}] = json_response(created, 200)["results"]
    op = %{"op" => "append-block", "block" => block}

    for {path, body, root} <- [
          {"ops", %{"op" => op}, "blocks"},
          {"ops", %{"ops" => [op]}, "blocks"},
          {"fields/description/ops", %{"ops" => [op]}, "description"}
        ],
        reduce: original["_rev"] do
      rev ->
        payload = Map.put(body, "ifRev", rev)
        conn = post(request("0.2", "reader"), @read <> "sample/" <> path, Jason.encode!(payload))
        assert get_resp_header(conn, "x-bp-contract") == ["0.2"]
        result = json_response(conn, 200)["result"]
        assert result["_fieldRevs"][root] == result["rev"]
        assert result["_fieldRevs"]["note"] == original["_rev"]
        refute Map.has_key?(result["_fieldRevs"], "secret")
        result["rev"]
    end
  end

  test "legacy responses keep metadata outside values and default to the original shape" do
    body = %{"id" => "legacy", "title" => "Legacy", "note" => "A"}
    created = post(request("0.2"), @legacy, Jason.encode!(body))
    doc = json_response(created, 201)
    assert doc["_fieldRevs"]["note"]
    refute Map.has_key?(doc["values"], "_fieldRevs")
    assert json_response(get(request("0.2"), @legacy <> "/" <> doc["id"]), 200) == doc

    assert json_response(get(request(nil), @legacy <> "/" <> doc["id"]), 200) ==
             Map.delete(doc, "_fieldRevs")
  end
end
