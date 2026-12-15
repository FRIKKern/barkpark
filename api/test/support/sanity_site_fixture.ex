defmodule BarkparkWeb.SanitySiteFixture do
  @moduledoc """
  A next-sanity blog (settings, author, page, two published posts whose Portable
  Text links the page and the other post, a draft-only post, and an unpublished
  draft revision of `post-hello`), its schemas declared and its documents
  written as an imported site writes them: `@sanity/client` mutations to
  `POST /w/<ws>/p/<proj>/v2025-02-19/data/mutate/<dataset>`.
  """

  import Phoenix.ConnTest
  import Plug.Conn

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @endpoint BarkparkWeb.Endpoint
  @dataset "production"
  @project "site"

  @doc """
  Seed the blog and return the site's client config, read and write tokens,
  and the project's id (the key its `s1:` sync tags hash over).
  """
  def seed! do
    suffix = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "next-blog-#{suffix}", name: "Next blog"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: @project, name: "Site"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    Enum.each(schemas(), fn schema ->
      {:ok, _} = Content.upsert_schema(schema, @dataset, scope)
    end)

    writer = "next-blog-w-#{suffix}"
    {:ok, token} = Auth.create_token(writer, "import", @dataset, ["read", "write", "publish"])
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id)

    # One request per step: every reference points at a document already there.
    for step <- documents() do
      mutate!(ws.slug, writer, Enum.map(step, &%{"createOrReplace" => &1}))
    end

    reader = "next-blog-r-#{suffix}"
    {:ok, _} = Auth.create_token(reader, "site", @dataset, ["read"], ws.id)

    %{
      workspace: ws.slug,
      project: @project,
      project_id: proj.id,
      dataset: @dataset,
      token: reader,
      write_token: writer
    }
  end

  defp mutate!(ws_slug, raw, mutations) do
    conn =
      BarkparkWeb.ConnCase.scoped_conn()
      |> put_req_header("authorization", "Bearer " <> raw)
      |> put_req_header("content-type", "application/json")
      |> post(
        "/w/#{ws_slug}/p/#{@project}/v2025-02-19/data/mutate/#{@dataset}?returnIds=true&visibility=sync",
        Jason.encode!(%{"mutations" => mutations})
      )

    if conn.status != 200, do: raise("mutate answered #{conn.status}: #{conn.resp_body}")
  end

  # "<type> <field>:<field type> ..."; a post's `author` references an author.
  @schemas [
    "settings title:string description:string",
    "author name:string picture:image",
    "page name:string slug:slug heading:string",
    "post title:string slug:slug excerpt:string coverImage:image date:datetime " <>
      "author:reference content:richText"
  ]

  defp schemas do
    for line <- @schemas do
      [name | fields] = String.split(line)
      %{"name" => name, "title" => name, "visibility" => "public", "fields" => fields(fields)}
    end
  end

  defp fields(specs) do
    for spec <- specs do
      [name, type] = String.split(spec, ":")
      field = %{"name" => name, "type" => type}
      if type == "reference", do: Map.put(field, "refType", "author"), else: field
    end
  end

  defp documents do
    [
      [
        doc("siteSettings", "settings",
          title: "Barkpark Blog",
          description: "A blog on Barkpark"
        ),
        doc("author-ada", "author", name: "Ada Writer"),
        doc("page-about", "page", name: "About", slug: slug("about"), heading: "About us")
      ],
      [
        post("post-second", "Second post", "second-post", "2026-11-01T10:00:00Z", [
          block("b1", "Plain words.", [])
        ])
      ],
      [
        post("post-hello", "Hello world", "hello-world", "2026-11-02T10:00:00Z", [
          block("b1", "Read about us.", [link("l1", "page", "page-about")]),
          block("b2", "Read the second post.", [link("l2", "post", "post-second")])
        ])
      ],
      [
        post(
          "drafts.post-unpublished",
          "Unpublished draft",
          "unpublished-draft",
          "2026-11-03T10:00:00Z",
          [block("b1", "Never published.", [])]
        ),
        post(
          "drafts.post-hello",
          "Hello world (draft edit)",
          "hello-world",
          "2026-11-04T10:00:00Z",
          [block("b1", "Unpublished draft body.", [])]
        )
      ]
    ]
  end

  defp doc(id, type, fields),
    do: for({k, v} <- fields, into: %{"_id" => id, "_type" => type}, do: {"#{k}", v})

  defp post(id, title, slug, date, content) do
    doc(id, "post",
      title: title,
      slug: slug(slug),
      excerpt: title <> " in short",
      date: date,
      author: ref("author-ada"),
      content: content
    )
  end

  defp block(key, text, mark_defs) do
    marks = Enum.map(mark_defs, & &1["_key"])

    %{
      "_type" => "block",
      "_key" => key,
      "style" => "normal",
      "markDefs" => mark_defs,
      "children" => [
        %{"_type" => "span", "_key" => key <> "s", "text" => text, "marks" => marks}
      ]
    }
  end

  defp link(key, kind, id),
    do: %{"_type" => "link", "_key" => key, "linkType" => kind, kind => ref(id)}

  defp slug(current), do: %{"_type" => "slug", "current" => current}
  defp ref(id), do: %{"_type" => "reference", "_ref" => id}
end
