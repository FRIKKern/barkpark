defmodule BarkparkWeb.MutateReservedEnvelopeKeysTest do
  use BarkparkWeb.ConnCase, async: true

  import Ecto.Query

  alias Barkpark.{Content, Repo}
  alias Barkpark.Content.Document

  @reserved ~w(_id _type _rev _draft _publishedId _createdAt _updatedAt)
  @id "reserved-keys"
  @draft_id "drafts." <> @id

  setup %{conn: conn} do
    # This test's own token: a shared one queues the async files (gh-36553).
    token = "reserved-envelope-keys-#{System.unique_integer([:positive])}"

    assert {:ok, _} =
             Barkpark.Auth.create_token(
               token,
               "dev",
               "test",
               ["read", "write", "admin"],
               Barkpark.TenancyFixtures.default_workspace_id!()
             )

    assert {:ok, _} =
             Content.upsert_schema(
               %{"name" => "post", "title" => "Post", "visibility" => "public", "fields" => []},
               "test"
             )

    {:ok, conn: put_req_header(conn, "authorization", "Bearer " <> token)}
  end

  test "set of _createdAt leaves only the ordinary edit in stored content", %{conn: conn} do
    create!(conn)

    patch!(conn, %{"set" => %{"_createdAt" => "user-created", "subtitle" => "edited"}})

    content = stored_content(@draft_id)
    refute Map.has_key?(content, "_createdAt")
    assert content["subtitle"] == "edited"
  end

  for verb <- ~w(create createOrReplace createIfNotExists replace) do
    test "#{verb} drops every reserved key inside content and preserves nested fields", %{
      conn: conn
    } do
      verb = unquote(verb)
      if verb in ["createOrReplace", "replace"], do: create!(conn)

      fields = reserved_values("user-created")
      content = Map.merge(fields, %{"subtitle" => "created", "details" => fields})
      mutate!(conn, %{verb => Map.put(attrs(), "content", content)})

      stored = stored_content(@draft_id)
      assert Map.take(stored, @reserved) == %{}
      assert stored["subtitle"] == "created"
      assert stored["details"] == fields
    end
  end

  test "flat create keeps the envelope address and stores no reserved fields", %{conn: conn} do
    fields = Map.merge(reserved_values("user-created"), attrs())
    mutate!(conn, %{"create" => Map.put(fields, "subtitle", "flat")})

    stored = stored_content(@draft_id)
    assert Map.take(stored, @reserved) == %{}
    assert stored["subtitle"] == "flat"
  end

  test "createOrReplace with publish true stores no reserved fields", %{conn: conn} do
    content = Map.put(reserved_values("user-created"), "subtitle", "published")
    mutate!(conn, %{"createOrReplace" => Map.put(attrs(), "content", content), "publish" => true})

    stored = stored_content(@id)
    assert Map.take(stored, @reserved) == %{}
    assert stored["subtitle"] == "published"
  end

  for {verb, value, expected} <- [
        {"set", "user-created", "user-created"},
        {"setIfMissing", "default", "default"},
        {"inc", 2, 2},
        {"dec", 2, -2},
        {"append", ["entry"], ["entry"]},
        {"prepend", ["entry"], ["entry"]}
      ] do
    test "#{verb} protects reserved keys while applying ordinary changes", %{conn: conn} do
      create!(conn)

      verb = unquote(verb)
      fields = reserved_values(unquote(value))

      # These two verbs already refuse a bare _id. Exercise that and a path
      # with the same reserved root, which is accepted and dropped.
      fields =
        if verb in ["set", "setIfMissing"] do
          resp = mutate(conn, %{"patch" => Map.put(target(), verb, fields)})
          assert resp.status == 422
          assert Map.take(stored_content(@draft_id), @reserved) == %{}
          paths = Map.new(@reserved, &{&1 <> ".value", unquote(value)})
          Map.merge(Map.delete(fields, "_id"), paths)
        else
          fields
        end

      patch!(conn, %{verb => Map.put(fields, "ordinary", unquote(value))})

      stored = stored_content(@draft_id)
      assert Map.take(stored, @reserved) == %{}
      assert stored["ordinary"] == unquote(expected)
    end
  end

  test "patch path operations cannot carry forward reserved content from an older draft", %{
    conn: conn
  } do
    create!(conn)
    seed_legacy_content!(Map.put(reserved_values("original"), "_id", ["original"]))

    diff = "@@ -1,8 +1,6 @@\n-original\n+edited\n"

    patch!(conn, %{
      "insert" => %{"after" => "_id[0]", "items" => ["extra"]},
      "diffMatchPatch" => Map.put(reserved_values(diff), "subtitle", diff),
      "unset" => @reserved
    })

    stored = stored_content(@draft_id)
    assert Map.take(stored, @reserved) == %{}
    assert stored["subtitle"] == "edited"
  end

  test "patching bound blocks cannot project reserved keys into stored content", %{conn: conn} do
    create!(conn)

    blocks =
      for field <- ["subtitle" | @reserved] do
        %{"id" => field, "type" => "field-string", "fieldName" => field, "value" => "projected"}
      end

    patch!(conn, %{"set" => %{"blocks" => blocks}})

    stored = stored_content(@draft_id)
    assert stored["subtitle"] == "projected"
    assert Map.take(stored, @reserved) == %{}
  end

  test "publish does not carry reserved keys from an older draft to the published row", %{
    conn: conn
  } do
    create!(conn)
    seed_legacy_content!(reserved_values("user-created"))

    publish!(conn)

    stored = stored_content(@id)
    assert Map.take(stored, @reserved) == %{}
    assert stored["subtitle"] == "original"
  end

  test "publish preserves an ordinary patch without carrying any reserved keys", %{conn: conn} do
    create!(conn)
    set = Map.put(Map.delete(reserved_values("user-created"), "_id"), "subtitle", "edited")

    patch!(conn, %{"set" => set, "inc" => %{"_id" => 1}})
    publish!(conn)

    stored = stored_content(@id)
    assert Map.take(stored, @reserved) == %{}
    assert stored["subtitle"] == "edited"
  end

  defp attrs, do: %{"_id" => @id, "_type" => "post", "title" => "Reserved keys"}
  defp target, do: %{"id" => @id, "type" => "post"}
  defp reserved_values(value), do: Map.new(@reserved, &{&1, value})

  defp create!(conn) do
    mutate!(conn, %{"create" => Map.put(attrs(), "subtitle", "original")})
  end

  defp patch!(conn, ops), do: mutate!(conn, %{"patch" => Map.merge(target(), ops)})

  defp publish!(conn) do
    review_resp =
      conn
      |> put_req_header("content-type", "application/json")
      |> post("/v1/data/publish-review/test", Jason.encode!(target()))

    assert review_resp.status == 200, review_resp.resp_body
    %{"review" => token} = Jason.decode!(review_resp.resp_body)

    mutate!(conn, %{
      "publish" => Map.put(target(), "publishApproval", %{"confirm" => true, "review" => token})
    })
  end

  defp mutate!(conn, mutation) do
    resp = mutate(conn, mutation)
    assert resp.status == 200, resp.resp_body
  end

  defp mutate(conn, mutation) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post("/v1/data/mutate/test", Jason.encode!(%{"mutations" => [mutation]}))
  end

  defp seed_legacy_content!(fields) do
    draft = row(@draft_id)
    content = Map.merge(draft.content, fields)

    assert {1, _} =
             Repo.update_all(from(d in Document, where: d.id == ^draft.id),
               set: [content: content]
             )
  end

  defp stored_content(doc_id), do: row(doc_id).content

  defp row(doc_id) do
    Repo.get_by!(Document, doc_id: doc_id, type: "post", dataset: "test")
  end
end
