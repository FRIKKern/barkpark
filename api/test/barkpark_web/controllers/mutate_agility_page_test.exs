defmodule BarkparkWeb.MutateAgilityPageTest do
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tenancy}

  @dataset "field_flow"
  @draft "drafts.home"
  @query """
  *[_type == "page" && _id == $id][0]{
    "id": _id,
    "draft": coalesce(_originalId, _id) in path("drafts.**"),
    "rev": _rev,
    "updatedAt": _updatedAt,
    "sections": coalesce(sections, []),
    "fields": coalesce(fields, []),
    "values": coalesce(values, {}),
    "readingOrder": coalesce(sections[].blocks[].id, [])
  }
  """
  @field %{"name" => "ingress", "title" => "Ingress", "type" => "portableDoc"}
  @binding %{"field" => "ingress", "mode" => "rich", "fallback" => "Introduction"}

  setup do
    {:ok, ws} = Tenancy.create_workspace(%{slug: "field-flow", name: "Field flow"})
    {:ok, project} = Tenancy.create_project(ws, %{slug: "site", name: "Site"})
    scope = [workspace_id: ws.id, project_id: project.id]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "page", "title" => "Page", "fields" => []},
        @dataset,
        scope
      )

    writer = Ecto.UUID.generate()
    reader = Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(writer, "writer", @dataset, ["read", "write"], ws.id)
    {:ok, _} = Auth.create_token(reader, "reader", @dataset, ["read"], ws.id)

    ctx = %{
      writer: writer,
      reader: reader,
      scope: scope,
      path: "/w/#{ws.slug}/p/site/v2025-02-19/data/"
    }

    page = %{"_type" => "page", "_id" => @draft, "sections" => sections([]), "fields" => []}
    mutate(ctx, [%{"create" => page}]) |> json_response(200)
    Map.put(ctx, :before, row(ctx))
  end

  defp sections(bound, binding \\ @binding) do
    for {id, area} <- [{"intro", [1, 2, 5, 16]}, {"aside", [2, 14, 6, 25]}] do
      block = %{"type" => "paragraph", "id" => id, "tone" => "lead", "text" => "Local"}
      wide = %{"cols" => 24, "ref" => true, "places" => %{id => %{"area" => area}}}

      %{
        "type" => "section",
        "id" => "section-" <> id,
        "layout" => %{
          "mode" => "place",
          "grid" => %{"row" => "token:row.m", "gap" => "token:gap.m"},
          "frames" => %{"wide" => wide, "compact" => %{"cols" => 8}},
          "relations" => []
        },
        "blocks" => [if(id in bound, do: Map.put(block, "binding", binding), else: block)]
      }
    end
  end

  defp rich(text) do
    marks = [%{"type" => "italic"}, %{"type" => "link", "href" => "https://example.org/intro"}]

    [
      %{
        "type" => "paragraph",
        "id" => "p1",
        "content" => [%{"type" => "text", "value" => text, "marks" => marks}]
      }
    ]
  end

  defp bound do
    %{
      "sections" => sections(["intro"]),
      "fields" => [@field],
      "values" => %{"ingress" => rich("Welcome")}
    }
  end

  defp row(ctx) do
    {:ok, doc} = Content.get_document(@draft, "page", @dataset, ctx.scope)
    doc
  end

  defp authed(nil), do: scoped_conn()
  defp authed(token), do: put_req_header(scoped_conn(), "authorization", "Bearer " <> token)

  defp mutate(ctx, mutations, headers \\ []) do
    conn =
      Enum.reduce(headers, authed(ctx.writer), fn {k, v}, conn -> put_req_header(conn, k, v) end)

    conn
    |> put_req_header("content-type", "application/json")
    |> post(ctx.path <> "mutate/" <> @dataset, Jason.encode!(%{"mutations" => mutations}))
  end

  defp page_patch(rev, fields),
    do: %{"patch" => %{"id" => @draft, "ifRevisionID" => rev, "set" => fields}}

  defp reopen(ctx) do
    params = %{"query" => @query, "$id" => Jason.encode!("home"), "perspective" => "drafts"}

    body =
      authed(ctx.writer) |> get(ctx.path <> "query/" <> @dataset, params) |> json_response(200)

    body["result"]
  end

  defp save(ctx, rev, changes, expected) do
    resp = mutate(ctx, [page_patch(rev, changes)])

    assert %{"results" => [%{"id" => @draft, "document" => %{"_rev" => new_rev}}]} =
             json_response(resp, 200)

    refute new_rev == rev
    page = reopen(ctx)

    assert %{
             "id" => "home",
             "draft" => true,
             "rev" => ^new_rev,
             "readingOrder" => ["intro", "aside"],
             "updatedAt" => stamp
           } = page

    assert is_binary(stamp)
    assert Map.take(page, ~w(sections fields values)) == expected
    assert Map.take(row(ctx).content, ~w(sections fields values)) == expected
    new_rev
  end

  test "create, share, edit one value and disconnect across two layouts, including undo and redo",
       ctx do
    assert reopen(ctx)["values"] == %{}
    empty = %{"sections" => sections([]), "fields" => [], "values" => %{}}
    created = save(ctx, ctx.before.rev, bound(), bound())
    undone = save(ctx, created, empty, empty)
    redone = save(ctx, undone, bound(), bound())
    shared = %{bound() | "sections" => sections(["intro", "aside"])}
    linked = save(ctx, redone, shared, shared)
    edited = %{shared | "values" => %{"ingress" => rich("Changed")}}
    updated = save(ctx, linked, %{"values.ingress" => rich("Changed")}, edited)
    detached = %{edited | "sections" => sections(["aside"])}
    cleared = save(ctx, updated, detached, detached)
    restored = save(ctx, cleared, edited, edited)
    save(ctx, restored, detached, detached)
  end

  test "missing, invalid and read-only credentials cannot write", ctx do
    for {token, status} <- [{nil, 401}, {Ecto.UUID.generate(), 401}, {ctx.reader, 403}] do
      resp = mutate(%{ctx | writer: token}, [page_patch(ctx.before.rev, bound())])
      assert resp.status == status
      assert row(ctx) == ctx.before
    end
  end

  test "both revision fences return the current revision without overwriting a newer edit", ctx do
    stale = ctx.before.rev
    mutate(ctx, [page_patch(stale, %{"title" => "Newer edit"})]) |> json_response(200)
    current = row(ctx)
    op = page_patch(stale, bound())
    header_op = update_in(op["patch"], &Map.delete(&1, "ifRevisionID"))

    for resp <- [mutate(ctx, [op]), mutate(ctx, [header_op], [{"if-match", ~s("#{stale}")}])] do
      error = json_response(resp, 412)["error"]
      assert is_binary(error["request_id"])
      assert is_binary(error["hint"])
      assert error["message"] == "document revision mismatch"
      assert error["code"] == "precondition_failed"

      assert error["details"] == %{
               "actual" => current.rev,
               "expected" => stale,
               "id" => @draft,
               "index" => 0
             }

      assert row(ctx) == current
    end
  end

  test "a stale second mutation rolls back the first create-and-bind", ctx do
    resp =
      mutate(ctx, [
        page_patch(ctx.before.rev, bound()),
        page_patch(ctx.before.rev, %{"title" => "Rejected"})
      ])

    details = json_response(resp, 412)["error"]["details"]
    assert details["index"] == 1
    assert details["actual"] == ctx.before.rev
    assert row(ctx) == ctx.before
  end

  defp reject(ctx, changes) do
    resp = mutate(ctx, [page_patch(ctx.before.rev, changes)])
    assert resp.status == 422

    assert %{"code" => "validation_failed", "details" => details} =
             json_response(resp, 422)["error"]

    assert map_size(details) > 0
    assert row(ctx) == ctx.before
  end

  for {label, fields} <- [
        {"duplicate", [@field, @field]},
        {"invalid path", [%{@field | "name" => "hero..intro"}]},
        {"blank name", [%{@field | "name" => " "}]},
        {"blank title", [%{@field | "title" => " "}]},
        {"unknown type", [%{@field | "type" => "html"}]},
        {"non-list", %{}},
        {"malformed entry", [nil]}
      ] do
    test "rejects #{label} fields atomically", ctx do
      reject(ctx, %{bound() | "fields" => unquote(Macro.escape(fields))})
    end
  end

  test "accepts 500 fields and rejects 501", ctx do
    fields = [@field | for(i <- 1..499, do: %{@field | "name" => "item.f#{i}"})]
    reject(ctx, %{bound() | "fields" => fields ++ [%{@field | "name" => "last"}]})
    full = %{bound() | "fields" => fields}
    save(ctx, ctx.before.rev, full, full)
  end

  for {label, binding} <- [
        {"missing field", %{}},
        {"blank field", %{"field" => "  "}},
        {"unknown field", %{"field" => "other"}},
        {"mismatched mode", %{@binding | "mode" => "media"}},
        {"bad mode", %{@binding | "mode" => "bad"}},
        {"non-object", nil}
      ] do
    test "rejects a binding with #{label} atomically", ctx do
      reject(
        ctx,
        put_in(
          bound(),
          ["sections", Access.at(0), "blocks", Access.at(0), "binding"],
          unquote(Macro.escape(binding))
        )
      )
    end
  end

  test "a binding can omit its mode for a compatible declared field", ctx do
    changes = %{bound() | "sections" => sections(["intro"], %{"field" => "ingress"})}
    save(ctx, ctx.before.rev, changes, changes)
  end

  for type <- ~w(boolean number) do
    test "rejects a mode-less binding to a #{type} field without leaving an orphan field", ctx do
      field = %{@field | "type" => unquote(type)}
      sections = sections(["intro"], %{"field" => "ingress"})
      reject(ctx, %{"fields" => [field], "sections" => sections})
    end
  end

  test "validates the merged document when a patch removes a referenced field", ctx do
    mutate(ctx, [page_patch(ctx.before.rev, bound())]) |> json_response(200)
    reject(%{ctx | before: row(ctx)}, %{"fields" => [], "values" => %{}})
  end

  test "clearing the last section cannot bypass field validation", ctx do
    reject(ctx, %{"sections" => [], "fields" => [@field, @field], "values" => %{}})
  end

  for verb <- ~w(create createOrReplace),
      {path, changes} <- [
        {"fields[1]", %{"fields" => [@field, @field], "sections" => []}},
        {"sections[0].blocks[0].binding",
         %{"fields" => [], "sections" => [%{"blocks" => [%{"binding" => @binding}]}]}}
      ] do
    test "#{verb} rejects invalid #{path} over a published page with no draft", ctx do
      mutate(ctx, [page_patch(ctx.before.rev, bound())]) |> json_response(200)
      {:ok, _} = Content.publish_document("home", "page", @dataset, ctx.scope)
      {:ok, published} = Content.get_document("home", "page", @dataset, ctx.scope)
      assert {:error, :not_found} = Content.get_document(@draft, "page", @dataset, ctx.scope)

      page = Map.merge(unquote(Macro.escape(changes)), %{"_type" => "page", "_id" => @draft})
      resp = mutate(ctx, [%{unquote(verb) => page}])

      assert %{"code" => "validation_failed", "details" => %{unquote(path) => [_ | _]}} =
               json_response(resp, 422)["error"]

      assert {:ok, ^published} = Content.get_document("home", "page", @dataset, ctx.scope)
      assert {:error, :not_found} = Content.get_document(@draft, "page", @dataset, ctx.scope)
    end
  end

  test "rejects non-object values atomically", ctx do
    reject(ctx, %{bound() | "values" => []})
  end

  test "a binding can omit its mode and refer to an external field when fields is absent", ctx do
    sections = sections(["intro"], Map.delete(@binding, "mode"))
    page = %{"_type" => "page", "_id" => "drafts.external", "sections" => sections}

    mutate(ctx, [%{"create" => page}]) |> json_response(200)
    {:ok, doc} = Content.get_document("drafts.external", "page", @dataset, ctx.scope)
    assert doc.content["sections"] == sections
    refute Map.has_key?(doc.content, "fields")
  end

  test "ordinary pages can use fields and values for unrelated content", ctx do
    changes = %{"sections" => [%{"heading" => "About"}], "fields" => ["topic"], "values" => [1]}
    page = Map.merge(changes, %{"_type" => "page", "_id" => "drafts.ordinary"})
    mutate(ctx, [%{"create" => page}]) |> json_response(200)
    {:ok, doc} = Content.get_document("drafts.ordinary", "page", @dataset, ctx.scope)
    assert Map.take(doc.content, Map.keys(changes)) == changes
    ordinary = %{"patch" => %{"id" => doc.doc_id, "set" => changes}}
    assert mutate(%{ctx | writer: nil}, [ordinary]).status == 403
  end
end
