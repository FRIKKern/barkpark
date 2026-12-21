defmodule BarkparkWeb.SearchHitPreviewTest do
  @moduledoc """
  task-75cb2cac1e875214: `?preview=1` puts each hit's `list_preview` subtitle,
  description and media on it as `_preview`, so the reference picker tells
  three editions named "Eventyrnettene" apart. A referenced document's field
  the caller may not read stays out, and an anonymous caller gets no preview.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.Document
  alias Barkpark.Repo
  alias Barkpark.Tenancy

  @ds "search-hit-preview-test"

  setup do
    ws = Tenancy.get_default_workspace()
    raw = "hit-preview-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "hit-preview", @ds, ["read"], ws.id)

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "contributor",
          "title" => "Bidragsyter",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Navn", "type" => "string"},
            %{
              "name" => "secret",
              "title" => "Hemmelig",
              "type" => "string",
              "visibility" => "private"
            }
          ]
        },
        @ds
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "product",
          "title" => "Produkt",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Tittel", "type" => "string"},
            %{"name" => "isbn", "title" => "ISBN", "type" => "string"},
            %{"name" => "format", "title" => "Format", "type" => "string"},
            %{"name" => "cover", "title" => "Omslag", "type" => "url"},
            %{
              "name" => "contributors",
              "title" => "Bidragsytere",
              "type" => "arrayOf",
              "of" => %{"type" => "reference", "refType" => "contributor"}
            }
          ],
          "list_preview" => %{
            "subtitle" => %{"parts" => ["isbn", "format"]},
            "description" => %{"each" => "contributors", "show" => ["{title} {secret}", "title"]},
            "media" => "cover"
          }
        },
        @ds
      )

    {:ok, _} =
      Content.create_document(
        "contributor",
        %{"doc_id" => "c1", "title" => "Kari Nord", "content" => %{"secret" => "X"}},
        @ds
      )

    {:ok, _} = Content.publish_document("c1", "contributor", @ds)

    for {id, isbn, format} <- [{"p1", "9788205627765", "Bok"}, {"p2", "9788205627772", "E-bok"}] do
      {:ok, _} =
        Content.create_document(
          "product",
          %{
            "doc_id" => id,
            "title" => "Eventyrnettene",
            "content" => %{
              "isbn" => isbn,
              "format" => format,
              "cover" => "https://media.example/#{id}.jpg",
              "contributors" => [%{"_ref" => "c1", "_type" => "reference"}]
            }
          },
          @ds
        )

      {:ok, _} = Content.publish_document(id, "product", @ds)
    end

    {:ok, token: raw}
  end

  defp search(conn, params),
    do:
      get(
        conn,
        "/v1/data/search/#{@ds}",
        Keyword.merge([q: "Eventyrnettene", type: "product"], params)
      )

  test "full search redacts private fields inside readable custom rich-text blocks", c do
    assert {:ok, _} =
             Content.upsert_schema(
               %{
                 "name" => "rich_article",
                 "title" => "Rich article",
                 "visibility" => "public",
                 "fields" => [
                   %{
                     "name" => "body",
                     "type" => "richText",
                     "blocks" => %{
                       "of" => [
                         %{
                           "name" => "card",
                           "fields" => [
                             %{"name" => "label", "type" => "string"},
                             %{"name" => "internal_note", "type" => "string", "private" => true}
                           ]
                         }
                       ]
                     }
                   }
                 ]
               },
               @ds
             )

    block = %{
      "id" => "card-1",
      "type" => "card",
      "label" => "Public card",
      "internal_note" => "Private card note"
    }

    assert {:ok, _} =
             Content.create_document(
               "rich_article",
               %{
                 "doc_id" => "rich-article",
                 "title" => "Searchable article",
                 "content" => %{"body" => %{"blocks" => [block]}}
               },
               @ds
             )

    assert {:ok, published} = Content.publish_document("rich-article", "rich_article", @ds)
    assert published.content["body"]["blocks"] == [block]

    result =
      c.conn
      |> put_req_header("authorization", "Bearer " <> c.token)
      |> get("/v1/data/search/#{@ds}", q: "Searchable", type: "rich_article", view: "full")
      |> json_response(200)

    assert [%{"_id" => "rich-article", "body" => %{"blocks" => [card]}}] = result["documents"]
    assert card["label"] == "Public card"
    refute Map.has_key?(card, "internal_note")
  end

  for restriction <- [:nested, :body, :blocks] do
    test "search and document reads enforce #{restriction} visibility on legacy paper blocks",
         c do
      assert_legacy_paper_visibility(c, unquote(restriction))
    end
  end

  test "each hit carries its list preview", %{conn: conn, token: token} do
    body =
      conn
      |> put_req_header("authorization", "Bearer " <> token)
      |> search(preview: "1")
      |> json_response(200)

    previews = Map.new(body["documents"], &{&1["_id"], &1["_preview"]})

    assert previews["p1"]["subtitle"] == "9788205627765 · Bok"
    assert previews["p2"]["subtitle"] == "9788205627772 · E-bok"
    assert previews["p1"]["media"] == "https://media.example/p1.jpg"

    # `{title} {secret}` needs the target's private field, which a read token
    # may not see, so the template has an empty slot and the next part shows.
    assert previews["p1"]["description"] == "Kari Nord"
  end

  test "without preview=1 a hit has no _preview", %{conn: conn, token: token} do
    body =
      conn
      |> put_req_header("authorization", "Bearer " <> token)
      |> search([])
      |> json_response(200)

    assert body["documents"] != []
    refute Enum.any?(body["documents"], &Map.has_key?(&1, "_preview"))
  end

  test "an anonymous caller gets no preview", %{conn: conn} do
    body = conn |> search(preview: "1") |> json_response(200)
    assert body["documents"] != []
    refute Enum.any?(body["documents"], &Map.has_key?(&1, "_preview"))
  end

  defp assert_legacy_paper_visibility(c, restriction) do
    body_field = %{
      "name" => "body",
      "type" => "richText",
      "private" => restriction == :body,
      "blocks" => %{
        "of" => [
          %{
            "name" => "card",
            "fields" => [
              %{"name" => "label", "type" => "string"},
              %{"name" => "internal_note", "type" => "string", "private" => true}
            ]
          }
        ]
      }
    }

    fields =
      if restriction == :blocks,
        do: [body_field, %{"name" => "blocks", "type" => "array", "private" => true}],
        else: [body_field]

    assert {:ok, schema} =
             Content.upsert_schema(
               %{
                 "name" => "paper",
                 "title" => "Papers",
                 "visibility" => "public",
                 "fields" => [%{"name" => "description", "type" => "string"} | fields]
               },
               @ds
             )

    public_card = %{"id" => "card-1", "type" => "card", "label" => "Public card"}
    card = Map.put(public_card, "internal_note", "Private card note")

    # Seed the stored shape from before Paper writes stamped canonical blocks.
    Repo.insert!(%Document{
      doc_id: "legacy-paper",
      type: "paper",
      dataset: @ds,
      workspace_id: schema.workspace_id,
      project_id: schema.project_id,
      dataset_id: schema.dataset_id,
      title: "Searchable legacy paper",
      status: "published",
      rev: "legacy-1",
      content: %{"description" => "Lighthouse", "body" => %{"blocks" => [card]}}
    })

    conn = put_req_header(c.conn, "authorization", "Bearer " <> c.token)

    # Only the hidden title contains "Searchable". Even a count would disclose it.
    assert %{"count" => 0, "documents" => []} =
             conn
             |> get("/v1/data/search/#{@ds}", q: "Searchable", type: "paper", view: "full")
             |> json_response(200)

    assert %{"documents" => [%{"_id" => "legacy-paper"} = hit]} =
             conn
             |> get("/v1/data/search/#{@ds}", q: "Lighthouse", type: "paper", view: "full")
             |> json_response(200)

    assert %{"result" => %{"_id" => "legacy-paper"} = doc} =
             conn
             |> get("/v1/data/doc/#{@ds}/paper/legacy-paper")
             |> json_response(200)

    expected =
      case restriction do
        :nested -> %{"body" => %{"blocks" => [public_card]}, "blocks" => [public_card]}
        :body -> %{}
        :blocks -> %{}
      end

    # A title-only projection still needs the source blocks. The column can
    # be a copy of content hidden by the source or destination policy.
    projected =
      conn
      |> get("/v1/data/search/#{@ds}",
        q: "Lighthouse",
        type: "paper",
        view: "full",
        fields: "title"
      )
      |> json_response(200)

    assert [card] = projected["documents"]
    assert card["title"] == doc["title"]
    # Check the whole response, including highlights.
    refute Jason.encode!(projected) =~ "Searchable"
    refute Jason.encode!(projected) =~ "legacy paper"

    assert {Map.take(hit, ~w(body blocks)), Map.take(doc, ~w(body blocks))} ==
             {expected, expected}
  end
end
