defmodule BarkparkWeb.PrefixSuggestControllerTest do
  @moduledoc """
  `GET /v1/data/suggest/:dataset?q=<prefix>` (task-80c016030f4a4657, #23007):
  search-as-you-type over titles, contributor names and series names.

  Every arm is an HTTP request against the real router. The corpus lives in
  two workspaces that share one dataset string, so isolation has to come from
  the tenant, and every leak arm has a control that proves the same request
  can see what its caller is entitled to.
  """
  use BarkparkWeb.ConnCase, async: true

  import Barkpark.TenancyFixtures

  alias Barkpark.{Auth, Content}

  @ds "prefix-suggest-test"

  @book_fields [
    %{"name" => "displayName", "type" => "string", "search" => "title"},
    %{
      "name" => "Contributors",
      "type" => "array",
      "of" => [%{"type" => "string"}],
      "search" => "author"
    },
    %{"name" => "Series", "type" => "string", "search" => "series"},
    %{
      "name" => "InternalSeries",
      "type" => "string",
      "search" => "series",
      "private" => true
    }
  ]

  setup do
    ws_a = create_workspace!()
    proj_a = create_project!(ws_a)
    ws_b = create_workspace!()
    proj_b = create_project!(ws_b)
    scope_a = [workspace_id: ws_a.id, project_id: proj_a.id]
    scope_b = [workspace_id: ws_b.id, project_id: proj_b.id]

    for scope <- [scope_a, scope_b] do
      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => "book",
            "title" => "Book",
            "visibility" => "public",
            "fields" => @book_fields
          },
          @ds,
          scope
        )

      {:ok, _} =
        Content.upsert_schema(
          %{"name" => "memo", "title" => "Memo", "visibility" => "private"},
          @ds,
          scope
        )
    end

    publish!(scope_a, "book", "a1", %{
      "displayName" => "Flaggermusmannen",
      "Contributors" => ["Jo Nesbø"],
      "Series" => "Harry Hole"
    })

    publish!(scope_a, "book", "a2", %{
      "displayName" => "Harry Hole og snømannen",
      "Contributors" => ["Jo Nesbø", "Harriet Oversetter"],
      "Series" => "Harry Hole"
    })

    publish!(scope_a, "book", "a3", %{
      "displayName" => "Blind gudinne",
      "Contributors" => ["Anne Holt"],
      "Series" => "Hanne Wilhelmsen",
      "InternalSeries" => "Hemmelig kampanje"
    })

    # A draft that was never published.
    {:ok, _} =
      Content.create_document(
        "book",
        %{"doc_id" => "a4", "content" => %{"displayName" => "Harpeklang upublisert"}},
        @ds,
        scope_a
      )

    # A published book whose newer draft says something else.
    publish!(scope_a, "book", "a5", %{"displayName" => "Sommerbok"})

    {:ok, _} =
      Content.create_document(
        "book",
        %{"doc_id" => "a5", "content" => %{"displayName" => "Harmonika utkast"}},
        @ds,
        scope_a
      )

    publish!(scope_a, "memo", "m1", %{"title" => "Harbour memo"})

    publish!(scope_b, "book", "b1", %{
      "displayName" => "Harald Hårfagre",
      "Contributors" => ["Snorre"],
      "Series" => "Kongesagaer"
    })

    # The credential a site ships in its pages: a public-read token of its
    # own workspace. The scoped URL names the workspace; the token admits.
    %{
      path_a: {"/w/#{ws_a.slug}/p/#{proj_a.slug}/v1/data/suggest/#{@ds}", site_token!(ws_a)},
      path_b: {"/w/#{ws_b.slug}/p/#{proj_b.slug}/v1/data/suggest/#{@ds}", site_token!(ws_b)},
      ws_a: ws_a,
      scope_a: scope_a
    }
  end

  defp site_token!(ws) do
    token = "prefix-suggest-site-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(token, "site", @ds, ["public-read"], ws.id)
    token
  end

  defp publish!(scope, type, id, content) do
    {:ok, _} = Content.create_document(type, %{"doc_id" => id, "content" => content}, @ds, scope)
    {:ok, _} = Content.publish_document(id, type, @ds, scope)
  end

  defp suggest({path, token}, params) do
    scoped_conn() |> put_req_header("authorization", "Bearer " <> token) |> get(path, params)
  end

  defp result(path, params) do
    suggest(path, params) |> json_response(200) |> Map.fetch!("result")
  end

  defp texts(result), do: Enum.map(result, &{&1["field"], &1["text"]})

  describe "matches" do
    test "a prefix returns top matches across the fields, each with type and id", ctx do
      result = result(ctx.path_a, q: "har")

      assert {"title", "Harry Hole og snømannen"} in texts(result)
      assert {"series", "Harry Hole"} in texts(result)
      assert {"contributor", "Harriet Oversetter"} in texts(result)

      for s <- result do
        assert s["type"] == "book"
        assert s["id"] in ["a1", "a2", "a3", "a5"]
        assert is_number(s["score"])
        assert s["field"] in ["title", "contributor", "series"]
      end

      title = Enum.find(result, &(&1["field"] == "title"))
      assert title["id"] == "a2"
      # The title ranks above the series it shares its words with.
      assert hd(result)["field"] == "title"
    end

    test "every word must start a word of the value", ctx do
      assert texts(result(ctx.path_a, q: "jo nes")) == [{"contributor", "Jo Nesbø"}]
      assert texts(result(ctx.path_a, q: "nesbø jo")) == [{"contributor", "Jo Nesbø"}]
      assert result(ctx.path_a, q: "jo hole") == []
    end

    test "one contributor or series on many documents is one suggestion", ctx do
      result = result(ctx.path_a, q: "harry", fields: "series")
      assert [%{"text" => "Harry Hole", "field" => "series", "type" => "book"} = s] = result
      assert s["id"] in ["a1", "a2"]
    end

    test "fields= keeps to the fields named", ctx do
      assert texts(result(ctx.path_a, q: "har", fields: "contributor")) ==
               [{"contributor", "Harriet Oversetter"}]

      assert texts(result(ctx.path_a, q: "hanne", fields: "series,title")) ==
               [{"series", "Hanne Wilhelmsen"}]

      assert result(ctx.path_a, q: "hanne", fields: "title") == []
    end

    test "accents and case fold on both sides", ctx do
      assert [%{"text" => "Jo Nesbø"}] = result(ctx.path_a, q: "NESBØ")
      assert [%{"text" => "Harald Hårfagre"}] = result(ctx.path_b, q: "harfag")
    end
  end

  describe "series" do
    test "the start of a word inside a series name finds it", ctx do
      assert [%{"field" => "series", "text" => "Hanne Wilhelmsen", "id" => "a3"}] =
               result(ctx.path_a, q: "wilh", fields: "series")
    end

    test "a run of matching titles does not hide the series", ctx do
      for i <- 1..12,
          do: publish!(ctx.scope_a, "book", "h#{i}", %{"displayName" => "Harry nr #{i}"})

      result = result(ctx.path_a, q: "harry", limit: "8")
      assert length(result) == 8
      assert {"series", "Harry Hole"} in texts(result)
      assert Enum.count(result, &(&1["field"] == "title")) >= 5
    end

    test "fields=series alone reads no title", ctx do
      assert texts(result(ctx.path_a, q: "harry", fields: "series")) == [{"series", "Harry Hole"}]
    end

    test "a word after punctuation starts a word: Nord-Krim for krim", ctx do
      publish!(ctx.scope_a, "book", "k1", %{
        "displayName" => "Mørkets bok",
        "Series" => "Nord-Krim"
      })

      assert [%{"field" => "series", "text" => "Nord-Krim", "id" => "k1"}] =
               result(ctx.path_a, q: "krim", fields: "series")
    end
  end

  describe "a private series key" do
    # `seriesTitle` is a key the series index reads; here it is private.
    @edition_fields [
      %{"name" => "Series", "type" => "string"},
      %{"name" => "seriesTitle", "type" => "string", "private" => true}
    ]

    defp edition_scope!(docs) do
      ws = create_workspace!()
      project = create_project!(ws)
      scope = [workspace_id: ws.id, project_id: project.id]

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => "edition",
            "title" => "Edition",
            "visibility" => "public",
            "fields" => @edition_fields
          },
          @ds,
          scope
        )

      for {id, content} <- docs, do: publish!(scope, "edition", id, content)
      {"/w/#{ws.slug}/p/#{project.slug}/v1/data/suggest/#{@ds}", site_token!(ws)}
    end

    test "never selects, merges, orders or scores the public answer" do
      alone = edition_scope!([{"e1", %{"Series" => "Harbour"}}])

      with_private =
        edition_scope!([
          {"e1", %{"Series" => "Harbour"}},
          # Shorter than `Harbour`: were they read, they would take the series
          # read's places (twice the limit, shortest first) at limit=1.
          {"e2", %{"seriesTitle" => "Harry"}},
          {"e3", %{"seriesTitle" => "Harps"}}
        ])

      for params <- [[q: "har", fields: "series"], [q: "har"], [q: "har", limit: "1"]] do
        a = suggest(alone, params)
        b = suggest(with_private, params)
        assert a.status == 200 and b.status == 200
        assert a.resp_body == b.resp_body, inspect(params)
      end

      assert [%{"text" => "Harbour", "id" => "e1", "score" => 3.5}] =
               result(alone, q: "har", fields: "series")

      # Control: the private value is in the corpus and matches the index.
      assert result(with_private, q: "harry", fields: "series") == []
    end
  end

  describe "what never suggests" do
    test "drafts: a never-published draft and a newer draft's text", ctx do
      assert result(ctx.path_a, q: "harpeklang") == []
      assert result(ctx.path_a, q: "harmonika") == []
      # Control: the published text of the same document does suggest.
      assert [%{"id" => "a5", "text" => "Sommerbok"}] = result(ctx.path_a, q: "sommer")
    end

    test "another tenant's documents under the same dataset string", ctx do
      assert result(ctx.path_a, q: "harald") == []
      assert result(ctx.path_a, q: "snorre") == []
      # Control: the owning tenant sees it.
      assert [%{"id" => "b1"}] = result(ctx.path_b, q: "harald")
      refute Enum.any?(result(ctx.path_b, q: "har"), &(&1["id"] in ~w(a1 a2 a3 a5)))
    end

    test "a private schema type, for an anonymous caller", ctx do
      assert result(ctx.path_a, q: "harbour") == []
    end

    test "a private field, even one marked as a series", ctx do
      assert result(ctx.path_a, q: "hemmelig") == []
      # Control: the public series on that same document does suggest.
      assert [%{"id" => "a3"}] = result(ctx.path_a, q: "wilhelmsen")
    end
  end

  describe "cache headers" do
    test "a site's public-read answer on the scoped URL is public, has an etag, and a match is a 304",
         ctx do
      conn = suggest(ctx.path_a, q: "har")
      assert conn.status == 200
      [cc] = get_resp_header(conn, "cache-control")
      assert cc =~ "public"
      assert cc =~ "s-maxage="
      assert cc =~ "max-age="
      refute cc =~ "private"
      assert [vary] = get_resp_header(conn, "vary")
      assert vary =~ ~r/authorization/i
      assert [etag] = get_resp_header(conn, "etag")
      assert etag =~ ~r/^"[^"]+"$/
      assert [timing] = get_resp_header(conn, "server-timing")
      assert timing =~ "suggest;dur="

      {path, token} = ctx.path_a

      again =
        scoped_conn()
        |> put_req_header("authorization", "Bearer " <> token)
        |> put_req_header("if-none-match", etag)
        |> get(path, q: "har")

      assert again.status == 304
      assert get_resp_header(again, "etag") == [etag]
      assert get_resp_header(again, "cache-control") == [cc]

      # Another answer has another etag.
      other = suggest(ctx.path_a, q: "jo")
      refute get_resp_header(other, "etag") == [etag]
    end

    test "the same public answer for every public-read token of the workspace", ctx do
      {path, _} = ctx.path_a
      first = suggest(ctx.path_a, q: "har")
      second = suggest({path, site_token!(ctx.ws_a)}, q: "har")
      assert first.resp_body == second.resp_body
      assert get_resp_header(first, "etag") == get_resp_header(second, "etag")
    end

    test "a member's token gets a private answer that is never stored", ctx do
      token = "prefix-suggest-reader-#{System.unique_integer([:positive])}"
      {:ok, _} = Auth.create_token(token, "reader", @ds, ["read"], ctx.ws_a.id)
      {path, _} = ctx.path_a

      conn =
        scoped_conn()
        |> put_req_header("authorization", "Bearer " <> token)
        |> get(path, q: "har")

      assert conn.status == 200
      assert get_resp_header(conn, "cache-control") == ["private, no-store"]
      assert get_resp_header(conn, "etag") == []
      assert [vary] = get_resp_header(conn, "vary")
      assert vary =~ ~r/authorization/i
      # Still published only.
      refute Enum.any?(json_response(conn, 200)["result"], &(&1["text"] =~ "Harpeklang"))
    end

    test "a caller with no credential is refused before any answer", ctx do
      {path, _} = ctx.path_a
      conn = scoped_conn() |> get(path, q: "har")
      assert conn.status == 403
      assert get_resp_header(conn, "etag") == []
      refute Enum.any?(get_resp_header(conn, "cache-control"), &(&1 =~ "public"))
    end
  end

  describe "contract" do
    test "the OpenAPI answer is the suggestion envelope, and q is optional", ctx do
      op =
        Barkpark.Api.OpenApi.spec()
        |> get_in(["paths", "/w/{workspace_slug}/p/{project_slug}/v1/data/suggest/{dataset}"])
        |> Map.fetch!("get")

      schema = get_in(op, ["responses", "200", "content", "application/json", "schema"])
      item = get_in(schema, ["properties", "result", "items"])
      body = suggest(ctx.path_a, q: "har") |> json_response(200)

      assert Enum.sort(Map.keys(body)) == Enum.sort(schema["required"])
      assert Enum.sort(Map.keys(schema["properties"])) == Enum.sort(schema["required"])
      assert body["result"] != []

      for s <- body["result"] do
        assert Enum.sort(Map.keys(s)) == Enum.sort(item["required"])
        assert s["field"] in item["properties"]["field"]["enum"]
      end

      assert %{"required" => false} = Enum.find(op["parameters"], &(&1["name"] == "q"))
      assert suggest(ctx.path_a, []) |> json_response(200) |> Map.fetch!("result") == []
    end
  end

  describe "routes" do
    # The flat `/v1` tree is deprecated in favour of the scoped one
    # (`Plugs.FlatTreeDeprecation`), and a site reads the scoped URL with its
    # public-read token, so suggest has no flat alias.
    test "there is no flat alias" do
      conn = scoped_conn() |> get("/v1/data/suggest/#{@ds}", q: "har")
      assert conn.status == 404
    end
  end

  describe "edge cases" do
    test "a blank, missing or punctuation-only q is an empty list", ctx do
      for params <- [[], [q: ""], [q: "   "], [q: "%"], [q: "_"], [q: "%_%"], [q: "\"*-:"]] do
        body = suggest(ctx.path_a, params) |> json_response(200)
        assert body["result"] == [], "#{inspect(params)} should suggest nothing"
        assert body["query"] == ""
      end
    end

    test "one letter is too short to suggest", ctx do
      assert suggest(ctx.path_a, q: "h") |> json_response(200) |> Map.fetch!("result") == []
      assert result(ctx.path_a, q: "h%") == []
    end

    test "one-letter words alone suggest nothing: q=a b", ctx do
      for q <- ["a b", "h h", "j n"] do
        body = suggest(ctx.path_a, q: q) |> json_response(200)
        assert body["result"] == [], q
        assert body["query"] == ""
      end

      # Control: one longer word lets the short ones narrow.
      assert texts(result(ctx.path_a, q: "jo n")) == [{"contributor", "Jo Nesbø"}]
    end

    test "SQL wildcards are not wildcards", ctx do
      assert result(ctx.path_a, q: "ha%") == result(ctx.path_a, q: "ha")
      assert result(ctx.path_a, q: "har_y") == result(ctx.path_a, q: "har y")
      assert result(ctx.path_a, q: "%arry") == result(ctx.path_a, q: "arry")
      assert result(ctx.path_a, q: "arry") == []
    end

    test "search syntax is plain text", ctx do
      assert result(ctx.path_a, q: "\"harry hole\"") == result(ctx.path_a, q: "harry hole")
      assert result(ctx.path_a, q: "-harry") == result(ctx.path_a, q: "harry")
      assert result(ctx.path_a, q: "harr*") == result(ctx.path_a, q: "harr")
    end

    test "limit is clamped to 1..20 and a bad one is the default", ctx do
      assert length(result(ctx.path_a, q: "ha", limit: "1")) == 1
      assert length(result(ctx.path_a, q: "ha", limit: "0")) == 1
      assert length(result(ctx.path_a, q: "ha", limit: "-5")) == 1
      many = length(result(ctx.path_a, q: "ha", limit: "999"))
      assert many > 1 and many <= 20
      assert length(result(ctx.path_a, q: "ha", limit: "abc")) <= 8
    end

    test "an unknown field is a 400 naming the parameter", ctx do
      body = suggest(ctx.path_a, q: "har", fields: "title,isbn") |> json_response(400)
      assert %{"error" => %{"code" => "malformed", "details" => details}} = body
      assert details["parameter"] == "fields"
    end

    test "a very long q is cut, not refused", ctx do
      assert is_list(result(ctx.path_a, q: String.duplicate("harry ", 200)))
    end

    test "type= keeps to one type", ctx do
      assert result(ctx.path_a, q: "har", type: "memo") == []
      refute result(ctx.path_a, q: "har", type: "book") == []
    end

    test "SQL deduplication preserves individual series value boundaries (Nord-Krim vs [Nord, Krim])",
         ctx do
      publish!(ctx.scope_a, "book", "nk-older", %{
        "displayName" => "Older Nord-Krim",
        "Series" => "Nord-Krim"
      })

      publish!(ctx.scope_a, "book", "nk-newer", %{
        "displayName" => "Newer split series",
        "Series" => ["Nord", "Krim"]
      })

      hits = result(ctx.path_a, q: "nord krim", fields: "series")
      assert Enum.any?(hits, &(&1["field"] == "series" and &1["text"] == "Nord-Krim"))
    end
  end
end
