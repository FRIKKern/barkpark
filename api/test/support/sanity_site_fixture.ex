defmodule Barkpark.SanitySiteFixture do
  @moduledoc """
  A next-sanity blog's dataset, written the way a site moving from Sanity
  writes it: the types declared as Sanity declares them (rich text is an
  `array` of blocks, references and slugs are Sanity's objects), then every
  document through `@sanity/client`'s own write route,
  `POST /w/<ws>/p/<proj>/v2025-02-19/data/mutate/<dataset>`.

  The blog has a `settings` singleton, an author, a page, two published posts
  (the first one's rich text links the page and the second post) and one
  draft-only post a published read must not see.

  `seed!/0` returns the workspace slug, the project slug and a read-only
  token, so a test reads the site back as the site itself would.
  """

  import Phoenix.ConnTest
  import Plug.Conn

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @endpoint BarkparkWeb.Endpoint
  @dataset "production"
  @project "site"
  @api_version "2025-02-19"

  def dataset, do: @dataset
  def project, do: @project
  def api_version, do: @api_version

  def seed! do
    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "sanity-blog-#{n}", name: "Sanity blog"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: @project, name: "Site"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    for schema <- schemas(), do: {:ok, _} = Content.upsert_schema(schema, @dataset, scope)

    writer = "sanity-blog-w-#{n}"
    {:ok, token} = Auth.create_token(writer, "sanity-blog writer", @dataset, ["read", "write"])
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id)

    reader = "sanity-blog-r-#{n}"
    {:ok, _} = Auth.create_token(reader, "sanity-blog reader", @dataset, ["read"], ws.id)

    # Referenced documents first, then the posts, then the draft, as an import
    # that writes in dependency order would.
    mutate!(ws.slug, writer, [settings(), author(), page()])
    mutate!(ws.slug, writer, [second_post(), first_post()])
    mutate!(ws.slug, writer, [draft_post()])

    %{workspace: ws.slug, project: @project, token: reader}
  end

  defp mutate!(ws_slug, token, docs) do
    mutations = Enum.map(docs, &%{"createOrReplace" => &1})

    conn =
      BarkparkWeb.ConnCase.scoped_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("content-type", "application/json")
      |> post(
        "/w/#{ws_slug}/p/#{@project}/v#{@api_version}/data/mutate/#{@dataset}" <>
          "?returnIds=true&visibility=sync",
        Jason.encode!(%{"mutations" => mutations})
      )

    if conn.status != 200,
      do: raise("seeding the Sanity blog failed: HTTP #{conn.status}: #{conn.resp_body}")

    conn
  end

  defp schemas do
    string = &%{"name" => &1, "type" => "string"}
    slug = %{"name" => "slug", "type" => "slug", "options" => %{"source" => "title"}}
    # Sanity's blockContent is an array of blocks; declared as a plain array,
    # Barkpark stores the blocks as written.
    blocks = &%{"name" => &1, "type" => "array"}

    [
      {"settings", [string.("title"), blocks.("description")]},
      {"author", [string.("name"), %{"name" => "picture", "type" => "image"}]},
      {"page", [string.("name"), slug, string.("heading")]},
      {"post",
       [
         string.("title"),
         slug,
         blocks.("content"),
         string.("excerpt"),
         %{"name" => "date", "type" => "datetime"},
         %{"name" => "author", "type" => "reference", "refType" => "author"}
       ]}
    ]
    |> Enum.map(fn {name, fields} ->
      %{
        "name" => name,
        "title" => String.capitalize(name),
        "visibility" => "public",
        "fields" => fields
      }
    end)
  end

  defp block(key, children, mark_defs \\ []) do
    %{
      "_type" => "block",
      "_key" => key,
      "style" => "normal",
      "markDefs" => mark_defs,
      "children" =>
        Enum.with_index(children, fn {text, marks}, i ->
          %{"_type" => "span", "_key" => "#{key}s#{i}", "text" => text, "marks" => marks}
        end)
    }
  end

  defp settings do
    %{
      "_id" => "settings",
      "_type" => "settings",
      "title" => "Barkpark Blog",
      "description" => [block("d1", [{"Notes from a site that moved.", []}])]
    }
  end

  defp author do
    %{
      "_id" => "author-ada",
      "_type" => "author",
      "name" => "Ada Lovelace",
      "picture" => %{"_type" => "image", "alt" => "Ada at her desk"}
    }
  end

  defp page do
    %{
      "_id" => "page-about",
      "_type" => "page",
      "name" => "About",
      "slug" => %{"_type" => "slug", "current" => "about"},
      "heading" => "About this blog"
    }
  end

  defp post_doc(id, title, slug, date, content) do
    %{
      "_id" => id,
      "_type" => "post",
      "title" => title,
      "slug" => %{"_type" => "slug", "current" => slug},
      "excerpt" => "An excerpt of #{title}.",
      "date" => date,
      "author" => %{"_type" => "reference", "_ref" => "author-ada"},
      "content" => content
    }
  end

  defp first_post do
    links = [
      %{
        "_key" => "l1",
        "_type" => "link",
        "linkType" => "page",
        "page" => %{"_type" => "reference", "_ref" => "page-about"}
      },
      %{
        "_key" => "l2",
        "_type" => "link",
        "linkType" => "post",
        "post" => %{"_type" => "reference", "_ref" => "post-second"}
      },
      %{"_key" => "l3", "_type" => "link", "linkType" => "href", "href" => "https://example.com/"}
    ]

    children = [
      {"Read ", []},
      {"about us", ["l1"]},
      {", the ", []},
      {"next post", ["l2"]},
      {" and ", []},
      {"elsewhere", ["l3"]}
    ]

    post_doc("post-first", "First post", "first-post", "2026-11-02T09:00:00Z", [
      block("c1", children, links)
    ])
  end

  defp second_post do
    post_doc("post-second", "Second post", "second-post", "2026-11-20T09:00:00Z", [
      block("c1", [{"The second one.", []}])
    ])
  end

  defp draft_post do
    post_doc("drafts.post-draft", "Draft post", "draft-post", "2026-12-01T09:00:00Z", [
      block("c1", [{"Not yet.", []}])
    ])
  end
end
