defmodule BarkparkWeb.SanityCompat.NextBlogReadsTest do
  @moduledoc """
  A next-sanity blog's published pages, read unchanged. The dataset is written
  through Sanity's mutate route (`Barkpark.SanitySiteFixture`); each read below
  is the next-sanity blog template's own query, sent as `@sanity/client` sends
  it from a server component: `GET …/v2025-02-19/data/query/<dataset>` with
  `query`, each `$param` as JSON, `returnQuery=false`, `perspective=published`,
  `tag` and `lastLiveEventId`, or a `POST` of `{query, params}` with the same
  options in the query string. Every answer must carry `syncTags`: the
  readable tags and, for each, its `s1:` twin, which next-sanity's live
  events match on.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.Groq.SyncTag
  alias Barkpark.SanitySiteFixture, as: Site

  @settings_query ~S|*[_type == "settings"][0]|

  @link_reference ~S"""
    _type == "link" => {
      "page": page->slug.current,
      "post": post->slug.current
    }
  """

  @post_fields ~S"""
    _id,
    "status": select(_originalId in path("drafts.**") => "draft", "published"),
    "title": coalesce(title, "Untitled"),
    "slug": slug.current,
    excerpt,
    coverImage,
    "date": coalesce(date, _updatedAt),
    "author": author->{name, picture},
  """

  @all_posts_query """
    *[_type == "post" && defined(slug.current)] | order(date desc, _updatedAt desc) {
      #{@post_fields}
    }
  """

  @post_query """
    *[_type == "post" && slug.current == $slug] [0] {
      content[]{
      ...,
      markDefs[]{
        ...,
        #{@link_reference}
      }
    },
      #{@post_fields}
    }
  """

  @post_slugs_query ~S"""
    *[_type == "post" && defined(slug.current)]
    {"slug": slug.current}
  """

  @sitemap_query ~S"""
    *[_type == "page" || _type == "post" && defined(slug.current)] | order(_type asc) {
      "slug": slug.current,
      _type,
      _updatedAt,
    }
  """

  setup do
    Site.seed!()
  end

  defp base(site) do
    "/w/#{site.workspace}/p/#{site.project}" <>
      "/v#{Site.api_version()}/data/query/#{Site.dataset()}"
  end

  # The options @sanity/client puts in the URL for a published server read.
  defp options(tag) do
    [
      {"returnQuery", "false"},
      {"perspective", "published"},
      {"tag", "sanity.nextjs." <> tag},
      {"lastLiveEventId", "MTc2NTAwMDAwMDAwMA"}
    ]
  end

  defp fetch(site, query, params, tag) do
    pairs = for {name, value} <- params, do: {"$" <> name, Jason.encode!(value)}
    qs = URI.encode_query([{"query", query}] ++ pairs ++ options(tag), :rfc3986)

    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> site.token)
    |> get(base(site) <> "?" <> qs)
    |> answer()
  end

  # The client's POST form, for a query too long for a URL.
  defp fetch_post(site, query, params, tag) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> site.token)
    |> put_req_header("content-type", "application/json")
    |> post(
      base(site) <> "?" <> URI.encode_query(options(tag), :rfc3986),
      Jason.encode!(%{"query" => query, "params" => params})
    )
    |> answer()
  end

  defp answer(conn) do
    body = json_response(conn, 200)
    refute Map.has_key?(body, "query"), "returnQuery=false still returned the query"
    assert is_integer(body["ms"])

    {readable, opaque} = Enum.split_with(body["syncTags"], &String.starts_with?(&1, "bp:"))
    assert readable != [], "no readable sync tags: #{inspect(body["syncTags"])}"

    twins = Enum.map(readable, &SyncTag.opaque(Site.project(), &1))

    assert Enum.sort(opaque) == Enum.sort(twins),
           "each readable tag needs its s1: twin: #{inspect(body["syncTags"])}"

    body["result"]
  end

  test "the settings singleton reads as [0]", site do
    settings = fetch(site, @settings_query, %{}, "settings")

    assert settings["_id"] == "settings"
    assert settings["_type"] == "settings"
    assert settings["title"] == "Barkpark Blog"
    assert [%{"_type" => "block", "children" => [%{"text" => text}]}] = settings["description"]
    assert text == "Notes from a site that moved."
  end

  test "the post list: published posts only, newest first, author dereferenced", site do
    posts = fetch(site, @all_posts_query, %{}, "posts")

    picture = %{"_type" => "image", "alt" => "Ada at her desk"}

    expected =
      for {id, title, slug, date} <- [
            {"post-second", "Second post", "second-post", "2026-11-20T09:00:00Z"},
            {"post-first", "First post", "first-post", "2026-11-02T09:00:00Z"}
          ] do
        %{
          "_id" => id,
          "status" => "published",
          "title" => title,
          "slug" => slug,
          "excerpt" => "An excerpt of #{title}.",
          "date" => date,
          "author" => %{"name" => "Ada Lovelace", "picture" => picture}
        }
      end

    # coverImage is not set; Sanity leaves a null key out, so it is not compared.
    assert Enum.map(posts, &Map.delete(&1, "coverImage")) == expected
  end

  test "one post by $slug, sent as POST, resolves its rich text links", site do
    post = fetch_post(site, @post_query, %{"slug" => "first-post"}, "post")

    assert post["_id"] == "post-first"
    assert post["status"] == "published"
    assert post["title"] == "First post"
    assert post["author"]["name"] == "Ada Lovelace"

    assert [%{"_type" => "block", "children" => children, "markDefs" => defs}] = post["content"]
    assert Enum.map_join(children, & &1["text"]) == "Read about us, the next post and elsewhere"

    by_key = Map.new(defs, &{&1["_key"], &1})
    assert by_key["l1"]["linkType"] == "page"
    assert by_key["l1"]["page"] == "about"
    assert by_key["l1"]["post"] == nil
    assert by_key["l2"]["post"] == "second-post"
    assert by_key["l2"]["page"] == nil
    assert by_key["l3"]["href"] == "https://example.com/"

    # A draft-only post is not a published page.
    assert fetch_post(site, @post_query, %{"slug" => "draft-post"}, "post") == nil
  end

  test "generateStaticParams gets every published post slug", site do
    slugs = fetch(site, @post_slugs_query, %{}, "post-slugs")

    assert Enum.sort_by(slugs, & &1["slug"]) == [
             %{"slug" => "first-post"},
             %{"slug" => "second-post"}
           ]
  end

  test "the sitemap lists pages, then posts, with their slugs and _updatedAt", site do
    rows = fetch(site, @sitemap_query, %{}, "sitemap")

    assert Enum.all?(rows, &is_binary(&1["_updatedAt"]))
    assert [%{"_type" => "page", "slug" => "about"} | posts] = rows

    assert posts |> Enum.map(&{&1["_type"], &1["slug"]}) |> Enum.sort() == [
             {"post", "first-post"},
             {"post", "second-post"}
           ]
  end
end
