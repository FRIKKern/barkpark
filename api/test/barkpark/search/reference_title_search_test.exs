defmodule Barkpark.Search.ReferenceTitleSearchTest do
  @moduledoc """
  A typed search also finds a document through the title of a document it
  refers to (FRIKKern/barkpark#26374, ref-order.spec.ts): `lovelace` lists the
  posts whose `author` is "Ada Lovelace", though no post holds the word.

  Only what the caller may read counts: the referenced document must be in the
  caller's scope (workspace, perspective, visibility) and the reference field
  must be readable, so the match never tells a caller a title it cannot read.
  """
  use Barkpark.DataCase, async: true

  import Barkpark.TenancyFixtures

  alias Barkpark.Content
  alias Barkpark.Content.CallerContext

  @ds "reference-title-search-test"

  defp scope! do
    ws = create_workspace!()
    [workspace_id: ws.id, project_id: create_project!(ws).id]
  end

  defp schemas!(scope, author_visibility \\ "public", author_field \\ %{}) do
    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "author", "title" => "Author", "visibility" => author_visibility},
        @ds,
        scope
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "post",
          "title" => "Post",
          "visibility" => "public",
          "fields" => [
            Map.merge(
              %{"name" => "author", "type" => "reference", "refType" => "author"},
              author_field
            ),
            %{
              "name" => "editors",
              "type" => "arrayOf",
              "of" => %{"type" => "reference", "refType" => "author"}
            }
          ]
        },
        @ds,
        scope
      )
  end

  defp publish!(type, id, attrs, scope) do
    {:ok, _} = Content.create_document(type, Map.merge(%{"_id" => id}, attrs), @ds, scope)
    {:ok, _} = Content.publish_document(id, type, @ds, scope)
    id
  end

  defp ref(id), do: %{"_type" => "reference", "_ref" => id}

  defp user, do: CallerContext.from_user(Ecto.UUID.generate(), load_grants: false)

  defp hit_ids(q, scope, opts) do
    {hits, _count, _meta} = Content.search_documents(q, @ds, opts ++ scope)
    hits |> Enum.map(& &1.doc_id) |> Enum.sort()
  end

  test "a word only in the referenced title finds the referring document" do
    scope = scope!()
    schemas!(scope)
    publish!("author", "author-ada", %{"title" => "Ada Zephyrquill"}, scope)

    publish!(
      "post",
      "post-obj",
      %{"title" => "Fixture post 03", "author" => ref("author-ada")},
      scope
    )

    publish!(
      "post",
      "post-bare",
      %{"title" => "Fixture post 07", "author" => "author-ada"},
      scope
    )

    publish!(
      "post",
      "post-array",
      %{"title" => "Fixture post 09", "editors" => [ref("author-ada")]},
      scope
    )

    publish!("post", "post-other", %{"title" => "Fixture post 04"}, scope)

    ctx = user()

    assert hit_ids("zephyrquill", scope, type: "post", caller_context: ctx) ==
             ["post-array", "post-bare", "post-obj"]

    # The picker of a field that takes posts and authors: the author itself
    # and the posts that refer to it.
    assert hit_ids("zephyrquill", scope, types: ["post", "author"], caller_context: ctx) ==
             ["author-ada", "post-array", "post-bare", "post-obj"]

    # A word that is in no title still finds nothing.
    assert hit_ids("nowherequill", scope, type: "post", caller_context: ctx) == []
  end

  test "a referenced title in another workspace is not matched" do
    mine = scope!()
    theirs = scope!()
    schemas!(mine)
    schemas!(theirs)
    publish!("author", "author-ada", %{"title" => "Ada Lovelace"}, mine)
    publish!("author", "author-ada", %{"title" => "Ada Zephyrquill"}, theirs)
    publish!("post", "post-mine", %{"title" => "Mine", "author" => ref("author-ada")}, mine)

    assert hit_ids("zephyrquill", mine, type: "post", caller_context: user()) == []
    assert hit_ids("lovelace", mine, type: "post", caller_context: user()) == ["post-mine"]
  end

  test "an anonymous caller does not match through a private type's title" do
    scope = scope!()
    schemas!(scope, "private")
    publish!("author", "author-ada", %{"title" => "Ada Zephyrquill"}, scope)

    publish!(
      "post",
      "post-obj",
      %{"title" => "Fixture post 03", "author" => ref("author-ada")},
      scope
    )

    assert hit_ids("zephyrquill", scope, type: "post") == []
    assert hit_ids("zephyrquill", scope, type: "post", caller_context: user()) == ["post-obj"]
  end

  test "a reference field the caller may not read does not match" do
    scope = scope!()
    schemas!(scope, "public", %{"private" => true})
    publish!("author", "author-ada", %{"title" => "Ada Zephyrquill"}, scope)

    publish!(
      "post",
      "post-obj",
      %{"title" => "Fixture post 03", "author" => ref("author-ada")},
      scope
    )

    read_ctx = CallerContext.from_token(%{id: Ecto.UUID.generate(), permissions: ["read"]})
    assert hit_ids("zephyrquill", scope, type: "post", caller_context: read_ctx) == []
  end

  test "a restricted target title does not match for a non-admin caller" do
    scope = scope!()
    schemas!(scope)

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "author",
          "title" => "Author",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "type" => "string", "private" => true}]
        },
        @ds,
        scope
      )

    publish!("author", "author-ada", %{"title" => "Ada Zephyrquill"}, scope)

    publish!(
      "post",
      "post-obj",
      %{"title" => "Fixture post 03", "author" => ref("author-ada")},
      scope
    )

    read_ctx = CallerContext.from_token(%{id: Ecto.UUID.generate(), permissions: ["read"]})
    assert hit_ids("zephyrquill", scope, type: "post", caller_context: read_ctx) == []

    admin = CallerContext.from_token(%{id: Ecto.UUID.generate(), permissions: ["admin"]})
    assert hit_ids("zephyrquill", scope, type: "post", caller_context: admin) == ["post-obj"]
  end

  test "an id that collides across types matches only the declared refType" do
    scope = scope!()
    schemas!(scope)

    {:ok, _} =
      Content.upsert_schema(%{"name" => "venue", "title" => "Venue"}, @ds, scope)

    publish!("author", "person-1", %{"title" => "Plain Author"}, scope)
    publish!("venue", "person-1", %{"title" => "Zephyrquill Hall"}, scope)

    publish!(
      "post",
      "post-obj",
      %{"title" => "Fixture post 03", "author" => ref("person-1")},
      scope
    )

    ctx = user()
    assert hit_ids("zephyrquill", scope, type: "post", caller_context: ctx) == []
    assert hit_ids("plain", scope, type: "post", caller_context: ctx) == ["post-obj"]
  end

  test "more than 200 matching targets all count and page" do
    scope = scope!()
    schemas!(scope)

    for n <- 1..205 do
      publish!("author", "author-#{n}", %{"title" => "Ada Zephyrquill #{n}"}, scope)

      publish!(
        "post",
        "post-#{n}",
        %{"title" => "Fixture post #{n}", "author" => ref("author-#{n}")},
        scope
      )
    end

    {hits, total, _meta} =
      Content.search_documents(
        "zephyrquill",
        @ds,
        [type: "post", caller_context: user(), limit: 5] ++ scope
      )

    assert total == 205
    assert length(hits) == 5
  end
end
