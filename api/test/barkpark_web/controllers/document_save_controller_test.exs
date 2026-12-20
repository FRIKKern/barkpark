defmodule BarkparkWeb.DocumentSaveControllerTest do
  use BarkparkWeb.ConnCase, async: true

  import Barkpark.DocumentSaveFixtures
  import Ecto.Query
  alias Barkpark.{Content, Repo}
  alias Barkpark.Content.{DocumentSaveRequest, MutationEvent, Revision}

  setup :setup_save

  defp history(%{doc: doc}) do
    ids = [doc.doc_id, "drafts." <> doc.doc_id]

    for table <- [Revision, MutationEvent] do
      Repo.aggregate(from(r in table, where: r.doc_id in ^ids), :count)
    end
  end

  for {route, keys} <- [{"/ops", ["blocks"]}, {"/fields/body/ops", ["body", "blocks"]}] do
    test "#{route} lost commit, replay, undo and a superseded ID", ctx do
      path = ctx.base <> unquote(route)
      id = open_id(ctx, path)
      body = batch(id, ctx.rev)
      before = history(ctx)
      first = result(submit(ctx, path, body))
      assert %{"requestId" => ^id, "outcome" => "committed", "no_op" => false} = first
      assert Enum.sort(Map.keys(first)) == ~w(next no_op outcome requestId rev)
      refute first["rev"] == ctx.rev
      assert result(settle(ctx, path, id)) == first
      assert result(submit(ctx, path, body)) == first
      assert history(ctx) == Enum.map(before, &(&1 + 1))
      assert get_in(read(ctx), unquote(keys)) == [para("Meet today")]
      assert read(ctx, "raw")["_rev"] == ctx.rev
      assert close_id(ctx, path, id).status == 204
      assert result(settle(ctx, path, id)) == first

      undo = batch(first["next"], first["rev"], "Meet")
      last = result(submit(ctx, path, undo))
      assert get_in(read(ctx), unquote(keys)) == [para("Meet")]
      assert read(ctx)["_rev"] == last["rev"]
      assert settle(ctx, path, id).status == 410
      assert submit(ctx, path, body).status == 410
      assert close_id(ctx, path, last["next"]).status == 204
      assert submit(ctx, path, undo).status == 410
      assert close_id(ctx, path, last["next"]).status == 204
      assert history(ctx) == Enum.map(before, &(&1 + 2))
    end

    test "#{route} settle first, lost settle reply, late delivery, independent tabs", ctx do
      path = ctx.base <> unquote(route)
      before = history(ctx)
      a = open_id(ctx, path)
      b = open_id(ctx, path)
      refute a == b
      retired = result(settle(ctx, path, a))
      assert retired["outcome"] == "retired"
      assert result(settle(ctx, path, a)) == retired

      for text <- ["Meet today", "Meet later"] do
        error = json_response(submit(ctx, path, batch(a, ctx.rev, text)), 409)["error"]
        assert error["code"] == "request_retired"
        assert error["details"] == retired
      end

      assert history(ctx) == before
      assert read(ctx)["_rev"] == ctx.rev
      assert get_in(read(ctx), unquote(keys)) == [para("Meet")]
      saved = result(submit(ctx, path, batch(b, ctx.rev)))
      assert result(settle(ctx, path, a)) == retired
      assert result(settle(ctx, path, b)) == saved
      assert get_in(read(ctx), unquote(keys)) == [para("Meet today")]
    end

    test "#{route} no-op and refusals make decisions without history", ctx do
      path = ctx.base <> unquote(route)
      before = history(ctx)
      id = open_id(ctx, path)
      first = result(submit(ctx, path, batch(id, ctx.rev, "Meet")))
      assert first["no_op"] and first["rev"] == ctx.rev
      assert result(settle(ctx, path, id)) == first

      stale = batch(first["next"], "stale")
      error = json_response(submit(ctx, path, stale), 412)["error"]
      assert error["code"] == "precondition_failed"
      assert error["details"]["actual"] == ctx.rev
      assert error["details"]["outcome"] == "retired"
      assert json_response(submit(ctx, path, stale), 409)["error"]["code"] == "request_retired"

      id = error["details"]["next"]
      invalid = update_in(batch(id, ctx.rev), ["save", "ops"], &(&1 ++ [%{"op" => "bad"}]))
      refused = json_response(submit(ctx, path, invalid), 422)["error"]
      assert refused["details"] == result(settle(ctx, path, id))
      assert refused["details"]["outcome"] == "retired"
      assert history(ctx) == before
      assert read(ctx)["_rev"] == ctx.rev
      corrected = batch(refused["details"]["next"], ctx.rev)
      assert result(submit(ctx, path, corrected))["rev"] != ctx.rev
    end

    test "#{route} strict nesting, digest, op order and cache isolation", ctx do
      path = ctx.base <> unquote(route)
      id = open_id(ctx, path)
      body = batch(id, ctx.rev)
      keyed = [{"idempotency-key", Ecto.UUID.generate()}]
      legacy = batch(id, ctx.rev, "Meet")["save"]
      assert result(submit(ctx, path, legacy, keyed))["no_op"]
      assert submit(ctx, path, body, keyed).status == 422

      for malformed <- [
            Map.put(body, "digest", "client"),
            put_in(body, ["save", "fence"], "blocks"),
            Map.merge(legacy, body),
            Map.merge(legacy, %{"requestId" => id}),
            Map.merge(legacy, %{"save" => legacy}),
            Map.put(body, "requestId", "ABCDEF00-1234-4567-89AB-0123456789AB"),
            Map.put(body, "requestId", "http-1")
          ] do
        error = json_response(submit(ctx, path, malformed), 422)["error"]
        assert error["code"] == "malformed_op"
        refute get_in(error, ["details", "next"])
      end

      assert submit(ctx, path <> "/open", %{}, keyed).status == 422

      for action <- ["/close", "/settle"] do
        assert submit(ctx, path <> action, %{"requestId" => id}, keyed).status == 422
        assert submit(ctx, path <> action, Map.put(body, "digest", "bad")).status == 422
      end

      body = put_in(body, ["save", "ops"], [patch("Later"), patch("Meet today")])
      receipt = result(submit(ctx, path, body))
      assert result(submit(ctx, path, body)) == receipt

      for changed <- [
            batch(id, ctx.rev),
            put_in(body, ["save", "ifRev"], receipt["rev"]),
            update_in(body, ["save", "ops"], &Enum.reverse/1)
          ] do
        error = json_response(submit(ctx, path, changed), 409)["error"]
        assert error["code"] == "request_mismatch"
        refute get_in(error, ["details", "next"])
      end

      assert result(settle(ctx, path, id)) == receipt
      assert get_in(read(ctx), unquote(keys)) == [para("Meet today")]
    end

    test "#{route} authorization, aliases and scope are checked again on replay", ctx do
      path = ctx.base <> unquote(route)
      id = open_id(ctx, ctx.flat <> unquote(route))
      alias_path = String.replace(path, "/#{ctx.doc.doc_id}/", "/drafts.#{ctx.doc.doc_id}/")
      receipt = result(submit(ctx, alias_path, batch(id, ctx.rev)))
      {other, _} = service(ctx.ws, ctx.dataset)
      sibling = Barkpark.TenancyFixtures.create_project!(ctx.ws)

      for {client, wrong} <- [
            {%{ctx | raw: other}, path},
            {ctx, ctx.base <> "/fields/intro/ops"},
            {ctx, ctx.base <> if(unquote(route) == "/ops", do: "/fields/body/ops", else: "/ops")},
            {ctx, String.replace(path, "/#{ctx.project.slug}/v1/", "/#{sibling.slug}/v1/")},
            {ctx, String.replace(path, "/#{ctx.dataset}/", "/elsewhere/")},
            {ctx, String.replace(path, "/#{ctx.doc.doc_id}/", "/another/")}
          ] do
        assert settle(client, wrong, id).status == 404
        assert submit(client, wrong, batch(id, ctx.rev)).status == 404
        assert close_id(client, wrong, receipt["next"]).status == 404
      end

      assert result(settle(ctx, path, id)) == receipt
      assert {:ok, _} = Barkpark.Auth.revoke_token(ctx.token)
      assert settle(ctx, path, id).status in [401, 403]
    end

    test "#{route} a discarded draft cannot be restored by an old request", ctx do
      path = ctx.base <> unquote(route)
      peer = ctx.base <> "/fields/body/ops"

      for verb <- ~w(discardDraft deleteExactDraft delete untyped) do
        a = open_id(ctx, path)
        b = open_id(ctx, peer)
        old = open_id(ctx, path)
        retired = result(settle(ctx, path, old))
        committed = result(submit(ctx, peer, batch(b, ctx.rev)))

        attrs = %{
          "id" => "drafts." <> ctx.doc.doc_id,
          "type" => ctx.doc.type,
          "ifRevisionID" => committed["rev"]
        }

        op =
          if verb == "untyped",
            do: %{"delete" => Map.delete(attrs, "type")},
            else: %{verb => attrs}

        bad = %{"patch" => %{"id" => "missing", "type" => ctx.doc.type, "set" => %{"x" => 1}}}
        assert {:error, _} = Content.apply_mutations([op, bad], ctx.dataset, ctx.scope)
        refute Repo.get_by!(DocumentSaveRequest, next_id: a).blocked
        assert read(ctx)["_rev"] == committed["rev"]

        assert {:ok, _} = Content.apply_mutations([op], ctx.dataset, ctx.scope)
        assert result(settle(ctx, path, old)) == retired
        assert result(settle(ctx, peer, b)) == committed
        assert result(submit(ctx, peer, batch(b, ctx.rev))) == committed
        denied = json_response(submit(ctx, path, batch(a, ctx.rev)), 409)["error"]
        assert denied["code"] == "request_retired"
        assert denied["details"] == result(settle(ctx, path, a))
        assert read(ctx)["_rev"] == ctx.rev
        assert get_in(read(ctx), unquote(keys)) == [para("Meet")]
      end

      fresh = result(submit(ctx, path, batch(open_id(ctx, path), ctx.rev)))

      assert {:ok, _} =
               Content.publish_document(ctx.doc.doc_id, ctx.doc.type, ctx.dataset, ctx.scope)

      assert result(settle(ctx, path, fresh["requestId"])) == fresh
    end
  end

  test "a lost field rolls back its write and event but records retirement", ctx do
    path = ctx.base <> "/fields/field_revs/ops"
    before = history(ctx)
    id = open_id(ctx, path)
    op = %{"op" => "append-block", "block" => para("Meet today")}
    body = put_in(batch(id, ctx.rev), ["save", "ops"], [op])
    refused = json_response(submit(ctx, path, body), 422)["error"]["details"]
    assert refused["outcome"] == "retired"
    assert result(settle(ctx, path, id)) == refused
    assert history(ctx) == before
    assert read(ctx)["_rev"] == ctx.rev
  end

  test "a shared schema admits public saves and still protects private fields", ctx do
    type = "globalsavepost"
    rich = %{"type" => "richText", "editor" => "blocks"}

    Repo.insert!(%Content.SchemaDefinition{
      name: type,
      title: "Global article",
      dataset: ctx.dataset,
      visibility: "public",
      workspace_id: nil,
      project_id: nil,
      dataset_id: nil,
      fields: [
        %{"name" => "title", "type" => "string"},
        Map.put(rich, "name", "blocks"),
        Map.merge(rich, %{"name" => "notes", "private" => true})
      ]
    })

    attrs = %{"title" => "Global", "blocks" => [para("Meet")]}
    {:ok, draft} = Content.create_document(type, attrs, ctx.dataset, ctx.scope)
    doc_id = Content.DraftId.published_id(draft.doc_id)
    base = "/w/#{ctx.ws.slug}/p/#{ctx.project.slug}/v1/data/doc/#{ctx.dataset}/#{type}/#{doc_id}"
    assert submit(ctx, base <> "/fields/notes/ops/open", %{}).status == 403
    path = base <> "/ops"
    id = open_id(ctx, path)
    saved = result(submit(ctx, path, batch(id, draft.rev)))
    assert saved["outcome"] == "committed"
    assert result(settle(ctx, path, id)) == saved
    assert close_id(ctx, path, saved["next"]).status == 204
  end

  test "blocking unused IDs reports the number of matching slots", ctx do
    block = fn ->
      Repo.transaction(fn ->
        Content.DocumentOpsLock.lock!(ctx.doc.doc_id, ctx.doc.type, ctx.dataset)
        DocumentSaveRequest.block_unused!(ctx.doc)
      end)
    end

    assert block.() == {:ok, {:ok, 0}}
    first = open_id(ctx, ctx.base <> "/ops")
    second = open_id(ctx, ctx.base <> "/fields/body/ops")
    assert block.() == {:ok, {:ok, 2}}
    assert Repo.get_by!(DocumentSaveRequest, next_id: first).blocked
    assert Repo.get_by!(DocumentSaveRequest, next_id: second).blocked
  end

  test "read and write permissions are both required before a slot is issued", ctx do
    for permissions <- [["read"], ["write"]] do
      raw = Ecto.UUID.generate()

      {:ok, _} =
        Barkpark.Auth.create_token(raw, "Single role", ctx.dataset, permissions, ctx.ws.id)

      assert submit(%{ctx | raw: raw}, ctx.flat <> "/ops/open", %{}).status == 403
    end

    refute Repo.exists?(from r in DocumentSaveRequest, where: r.caller_id == ^ctx.token.id)
  end

  test "all four calls preserve the dedicated paper and session write wall", ctx do
    for type <- ["paper", "session"], route <- ["/ops", "/fields/body/ops"] do
      path = String.replace(ctx.base, ctx.doc.type, type) <> route
      id = Ecto.UUID.generate()
      assert submit(ctx, path <> "/open", %{}).status == 422
      assert submit(ctx, path, batch(id, ctx.rev)).status == 422
      assert settle(ctx, path, id).status == 422
      assert close_id(ctx, path, id).status == 422
    end
  end
end
