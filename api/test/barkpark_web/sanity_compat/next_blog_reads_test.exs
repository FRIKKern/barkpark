defmodule BarkparkWeb.SanityCompat.NextBlogReadsTest do
  @moduledoc """
  A Next.js site written for Sanity reads its published pages unchanged:
  `SanitySiteFixture`'s blog (including a draft-only post and an unpublished
  draft revision of `post-hello`), read with the template's five queries as
  `@sanity/client` 7.28.0 sends them under next-sanity (all five over GET,
  with `$slug` JSON-encoded in the query string).
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.Groq.SyncTag

  @post_fields """
    _id,
    "status": select(_originalId in path("drafts.**") => "draft", "published"),
    "title": coalesce(title, "Untitled"),
    "slug": slug.current,
    excerpt,
    coverImage,
    "date": coalesce(date, _updatedAt),
    "author": author->{name, picture},
  """

  @settings_query ~s|*[_type == "settings"][0]|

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
      _type == "link" => {
        "page": page->slug.current,
        "post": post->slug.current
      }
    }
  },
  #{@post_fields}
  }
  """

  @post_slugs_query ~s|*[_type == "post" && defined(slug.current)]{"slug": slug.current}|

  @sitemap_query """
  *[_type == "page" || _type == "post" && defined(slug.current)] | order(_type asc) {
    "slug": slug.current,
    _type,
    _updatedAt,
  }
  """

  # What next-sanity's sanityFetch puts on every read.
  @client_options %{
    "returnQuery" => "false",
    "perspective" => "published",
    "tag" => "next-loader.fetch",
    "lastLiveEventId" => "1764972000000"
  }

  setup do
    {:ok, site: BarkparkWeb.SanitySiteFixture.seed!()}
  end

  defp path(site),
    do: "/w/#{site.workspace}/p/#{site.project}/v2025-02-19/data/query/#{site.dataset}"

  defp get_read(site, query, params \\ %{}, options \\ @client_options) do
    encoded_params = Map.new(params, fn {k, v} -> {"$" <> k, Jason.encode!(v)} end)

    query_string =
      options
      |> Map.put("query", query)
      |> Map.merge(encoded_params)
      |> URI.encode_query(:rfc3986)

    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> site.token)
    |> get(path(site) <> "?" <> query_string)
    |> checked(site)
  end

  # Sanity's shape without `query`; each readable sync tag has its `s1:` twin,
  # which next-sanity matches live events against. The twin hashes the
  # project's id, as the live events stream does, never the URL's slug.
  defp checked(conn, site) do
    body = json_response(conn, 200)
    refute Map.has_key?(body, "query")
    assert is_integer(body["ms"])
    {readable, opaque} = Enum.split_with(body["syncTags"], &String.starts_with?(&1, "bp:"))
    assert readable != []
    assert opaque == Enum.map(readable, &SyncTag.opaque(site.project_id, &1))
    assert Enum.all?(opaque, &String.starts_with?(&1, "s1:"))
    body["result"]
  end

  @author %{"name" => "Ada Writer", "picture" => nil}
  @slugs ["hello-world", "second-post"]

  defp listed(id, title, slug, date) do
    %{"_id" => id, "status" => "published", "title" => title, "slug" => slug}
    |> Map.merge(%{"excerpt" => title <> " in short", "date" => date, "coverImage" => nil})
  end

  test "settings: the first settings document", %{site: site} do
    settings = get_read(site, @settings_query)
    assert %{"_id" => "siteSettings", "_type" => "settings"} = settings
    assert {settings["title"], settings["description"]} == {"Barkpark Blog", "A blog on Barkpark"}
  end

  test "the post list: newest first, published only, draft revision excluded", %{site: site} do
    posts = get_read(site, @all_posts_query)
    keys = ~w(_id status title slug excerpt date coverImage)

    assert Enum.map(posts, &Map.take(&1, keys)) == [
             listed("post-hello", "Hello world", "hello-world", "2026-11-02T10:00:00Z"),
             listed("post-second", "Second post", "second-post", "2026-11-01T10:00:00Z")
           ]

    assert Enum.map(posts, & &1["author"]) == List.duplicate(@author, 2)
  end

  test "one post by $slug, sent as GET: published version wins and drafts are excluded",
       %{site: site} do
    post = get_read(site, @post_query, %{"slug" => "hello-world"})

    assert Map.take(post, ~w(_id status title slug excerpt date)) ==
             %{
               "_id" => "post-hello",
               "status" => "published",
               "title" => "Hello world",
               "slug" => "hello-world",
               "excerpt" => "Hello world in short",
               "date" => "2026-11-02T10:00:00Z"
             }

    assert post["author"] == @author
    assert [%{"_type" => "block"} = first, %{"_type" => "block"} = second] = post["content"]
    assert [%{"text" => "Read about us.", "marks" => ["l1"]}] = first["children"]
    assert [%{"text" => "Read the second post.", "marks" => ["l2"]}] = second["children"]
    # The projection replaces each link's reference with the target's slug.
    assert [%{"_key" => "l1", "_type" => "link", "page" => "about"} = page_link] =
             first["markDefs"]

    assert [%{"_key" => "l2", "_type" => "link", "post" => "second-post"} = post_link] =
             second["markDefs"]

    assert {page_link["post"], post_link["page"]} == {nil, nil}
    assert get_read(site, @post_query, %{"slug" => "unpublished-draft"}) == nil
    assert get_read(site, @post_query, %{"slug" => "no-such-post"}) == nil

    # Non-vacuity: both seeded drafts exist when reading with perspective=drafts.
    draft_opts = Map.put(@client_options, "perspective", "drafts")

    assert %{
             "status" => "draft",
             "title" => "Hello world (draft edit)",
             "content" => [%{"children" => [%{"text" => "Unpublished draft body."}]}]
           } = get_read(site, @post_query, %{"slug" => "hello-world"}, draft_opts)

    assert %{
             "status" => "draft",
             "title" => "Unpublished draft",
             "slug" => "unpublished-draft"
           } = get_read(site, @post_query, %{"slug" => "unpublished-draft"}, draft_opts)
  end

  test "generateStaticParams: every post slug", %{site: site} do
    slugs = get_read(site, @post_slugs_query)
    assert Enum.sort_by(slugs, & &1["slug"]) == Enum.map(@slugs, &%{"slug" => &1})
  end

  test "the sitemap: pages then posts, each with its slug and _updatedAt", %{site: site} do
    assert [%{"_type" => "page", "slug" => "about"} | posts] =
             entries = get_read(site, @sitemap_query)

    assert posts |> Enum.map(& &1["slug"]) |> Enum.sort() == @slugs
    assert Enum.all?(posts, &(&1["_type"] == "post"))
    assert Enum.all?(entries, &is_binary(&1["_updatedAt"]))
  end
end
