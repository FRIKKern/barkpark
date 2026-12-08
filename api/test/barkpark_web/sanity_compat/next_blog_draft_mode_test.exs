defmodule BarkparkWeb.SanityCompat.NextBlogDraftModeTest do
  use BarkparkWeb.ConnCase, async: false

  alias BarkparkWeb.SanitySiteFixture

  @post_fields """
    _id,
    _originalId,
    "status": select(_originalId in path("drafts.**") => "draft", "published"),
    "title": coalesce(title, "Untitled"),
    "slug": slug.current,
    excerpt,
    coverImage,
    "date": coalesce(date, _updatedAt),
    "author": author->{name, picture},
  """

  @list_query """
  *[_type == "post" && defined(slug.current)] | order(date desc, _updatedAt desc) {
  #{@post_fields}
  }
  """

  @post_query """
  *[_type == "post" && slug.current == $slug][0] {
    content[]{
      ...,
      markDefs[]{
        ...,
        _type == "link" => {
          "page": page->slug.current,
          "post": post->slug.current
        }
      }
    },
  #{@post_fields}
  }
  """

  setup do
    {:ok, site: SanitySiteFixture.seed!()}
  end

  test "the draft list overlays the published post and maps its title to the draft", %{site: site} do
    draft = fetch(site, @list_query, "drafts")

    assert [
             %{
               "_id" => "post-hello",
               "_originalId" => "drafts.post-hello",
               "status" => "draft",
               "title" => "Hello world (draft edit)"
             },
             %{"_id" => "post-unpublished"},
             %{"_id" => "post-second"}
           ] = draft["result"]

    assert source(draft, "$[0]['title']") ==
             {%{"_id" => "drafts.post-hello", "_type" => "post"}, "$['title']"}
  end

  test "the draft post maps text back to its keyed Portable Text block", %{site: site} do
    draft = fetch(site, @post_query, "drafts", %{"$slug" => Jason.encode!("hello-world")})

    assert %{
             "_id" => "post-hello",
             "_originalId" => "drafts.post-hello",
             "status" => "draft",
             "title" => "Hello world (draft edit)",
             "content" => [
               %{"_key" => "b1", "children" => [%{"text" => "Unpublished draft body."}]}
             ]
           } = draft["result"]

    assert source(draft, "$['title']") ==
             {%{"_id" => "drafts.post-hello", "_type" => "post"}, "$['title']"}

    # The client resolves the text through the mapping for its stored array.
    assert source(draft, "$['content'][0]['children']") ==
             {%{"_id" => "drafts.post-hello", "_type" => "post"},
              "$['content'][?(@._key=='b1')]['children']"}
  end

  test "the same queries in published see the original post", %{site: site} do
    list = fetch(site, @list_query, "published")
    post = fetch(site, @post_query, "published", %{"$slug" => Jason.encode!("hello-world")})

    assert [
             %{"_id" => "post-hello", "status" => "published", "title" => "Hello world"},
             %{"_id" => "post-second"}
           ] = list["result"]

    assert %{"_id" => "post-hello", "status" => "published", "title" => "Hello world"} =
             post["result"]

    assert source(list, "$[0]['title']") ==
             {%{"_id" => "post-hello", "_type" => "post"}, "$['title']"}

    assert source(post, "$['title']") ==
             {%{"_id" => "post-hello", "_type" => "post"}, "$['title']"}
  end

  defp fetch(site, query, perspective, params \\ %{}) do
    query_string =
      %{
        "query" => query,
        "perspective" => perspective,
        "resultSourceMap" => "withKeyArraySelector",
        "returnQuery" => "false",
        "tag" => "next-loader.fetch",
        "lastLiveEventId" => "1764972000000"
      }
      |> Map.merge(params)
      |> URI.encode_query(:rfc3986)

    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> site.token)
    |> get(
      "/w/#{site.workspace}/p/#{site.project}/v2025-02-19/data/query/#{site.dataset}?" <>
        query_string
    )
    |> json_response(200)
  end

  defp source(body, result_path) do
    assert %{"documents" => documents, "paths" => paths, "mappings" => mappings} =
             body["resultSourceMap"]

    assert %{
             "type" => "value",
             "source" => %{"type" => "documentValue", "document" => doc, "path" => path}
           } = mappings[result_path]

    {Enum.fetch!(documents, doc), Enum.fetch!(paths, path)}
  end
end
