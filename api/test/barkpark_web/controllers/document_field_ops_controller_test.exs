defmodule BarkparkWeb.DocumentFieldOpsControllerTest do
  # POST /v1/data/doc/:dataset/:type/:doc_id/fields/:field/ops — the HTTP twin
  # of the field-canvas write Studio makes in-process
  # (handlers/field_blocks.ex → Content.apply_field_block_ops/6).
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Auth, Content, Repo, TenancyFixtures}

  @dataset "test"

  setup do
    {ws, proj} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: proj.id]
    Auth.create_token("field-ops-write-token", "w", @dataset, ["read", "write"], ws.id)
    Auth.create_token("field-ops-read-token", "r", @dataset, ["read"], ws.id)
    register_schema!(scope)
    {:ok, scope: scope}
  end

  defp register_schema!(scope) do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "fieldopspub",
          "title" => "Field ops publication",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "description",
              "title" => "Description",
              "type" => "richText",
              "editor" => "blocks",
              "blocks" => %{"styles" => ["normal", "h2"], "marks" => ["strong"]}
            },
            blocks_field("body"),
            blocks_field("intro"),
            blocks_field("preview"),
            blocks_field("blocks"),
            blocks_field("field_revs"),
            %{"name" => "notes", "title" => "Notes", "type" => "richText"}
          ]
        },
        @dataset,
        scope
      )
  end

  defp blocks_field(name),
    do: %{"name" => name, "title" => name, "type" => "richText", "editor" => "blocks"}

  defp create!(scope) do
    {:ok, doc} =
      Content.create_document(
        "fieldopspub",
        %{"doc_id" => "fo-#{System.unique_integer([:positive])}", "title" => "T"},
        @dataset,
        scope
      )

    doc
  end

  defp para(id, text),
    do: %{"id" => id, "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}

  defp append(id, text), do: %{"op" => "append-block", "block" => para(id, text)}

  defp post_ops(token, doc_id, field, body) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{token}")
    |> put_req_header("content-type", "application/json")
    |> post(
      "/v1/data/doc/#{@dataset}/fieldopspub/#{doc_id}/fields/#{field}/ops",
      Jason.encode!(body)
    )
  end

  # create_document writes `drafts.<id>`; requests name the published id, and
  # the door edits the draft (draft first, as Studio's editor does).
  defp pub_id(doc), do: String.replace_prefix(doc.doc_id, "drafts.", "")

  defp draft(doc, scope), do: Content.get_document(doc.doc_id, "fieldopspub", @dataset, scope)

  defp assert_unwritten(doc, scope) do
    {:ok, current} = draft(doc, scope)
    assert current.rev == doc.rev
    refute Map.has_key?(current.content || %{}, "description")
  end

  defp retitle!(doc, scope) do
    patch = %{"id" => doc.doc_id, "type" => doc.type, "set" => %{"title" => "Retitled"}}
    {:ok, _} = Content.apply_mutations([%{"patch" => patch}], @dataset, scope)
    saved = Repo.reload!(doc)
    assert saved.title == "Retitled"
    refute saved.rev == doc.rev
    saved
  end

  defp patch_field!(doc, field, text \\ "After") do
    edited = para("p1", text)

    resp =
      post_ops("field-ops-write-token", pub_id(doc), field, %{
        "ops" => [
          %{"op" => "patch-block", "id" => "p1", "patch" => Map.take(edited, ["content"])}
        ],
        "ifRev" => doc.rev
      })

    result = json_response(resp, 200)["result"]
    assert result["blocks"] == [edited]
    refute result["rev"] == doc.rev
    saved = Repo.reload!(doc)
    assert saved.rev == result["rev"]
    assert saved.content[field]["blocks"] == [edited]
    assert saved.content[field]["html"] =~ text
    saved
  end

  test "a body edit survives a later title patch and refreshes the derived preview", %{
    scope: scope
  } do
    intro = %{"id" => "bound", "type" => "field-text", "fieldName" => "intro", "value" => "Intro"}
    before = para("p1", "Before")

    attrs = %{
      "title" => "Article",
      "blocks" => [intro, before],
      "body" => %{"blocks" => [before], "locale" => "nb"}
    }

    {:ok, doc} = Content.create_document("fieldopspub", attrs, @dataset, scope)
    assert doc.content["preview"]["description"] == "Before"

    edited = patch_field!(doc, "body")
    retitled = retitle!(edited, scope)
    assert retitled.content["body"]["blocks"] == [para("p1", "After")]

    for saved <- [edited, retitled] do
      assert saved.content["blocks"] == [intro, para("p1", "After")]
      assert saved.content["intro"] == "Intro"
      assert saved.content["body"]["html"] =~ "After"
      assert saved.content["body"]["locale"] == "nb"
      assert saved.content["preview"]["description"] == "After"
    end
  end

  test "body operations preserve interleaved bindings and cannot remove one", %{scope: scope} do
    intro = %{"id" => "bound", "type" => "field-text", "fieldName" => "intro", "value" => "Intro"}
    first = para("first", "First")
    last = para("last", "Last")
    attrs = %{"title" => "Article", "blocks" => [first, intro, last]}
    {:ok, doc} = Content.create_document("fieldopspub", attrs, @dataset, scope)

    remove = %{"op" => "remove-block", "id" => "bound"}

    resp =
      post_ops("field-ops-write-token", pub_id(doc), "body", %{
        "ops" => [append("new", "New"), remove],
        "ifRev" => doc.rev
      })

    assert json_response(resp, 422)["error"]["code"] == "invalid_op"
    assert Repo.reload!(doc).rev == doc.rev

    inserted = para("new", "New")

    resp =
      post_ops("field-ops-write-token", pub_id(doc), "body", %{
        "ops" => [%{"op" => "insert-after", "afterId" => "first", "block" => inserted}],
        "ifRev" => doc.rev
      })

    assert json_response(resp, 200)["result"]["blocks"] == [first, inserted, last]
    assert Repo.reload!(doc).content["blocks"] == [first, inserted, intro, last]
  end

  test "a bound intro edit survives a later title patch without changing free blocks", %{
    scope: scope
  } do
    body = para("free", "Body")

    intro = %{
      "id" => "bound",
      "type" => "field-richText",
      "fieldName" => "intro",
      "value" => %{"blocks" => [para("p1", "Before")]}
    }

    {:ok, doc} =
      Content.create_document(
        "fieldopspub",
        %{"title" => "Article", "blocks" => [body, intro]},
        @dataset,
        scope
      )

    edited = patch_field!(doc, "intro")
    retitled = retitle!(edited, scope)
    assert retitled.content["intro"] == edited.content["intro"]

    for saved <- [edited, retitled] do
      assert saved.content["blocks"] == [body, %{intro | "value" => edited.content["intro"]}]
      assert saved.content["body"] == doc.content["body"]
      assert saved.content["preview"]["description"] == "Body"
    end
  end

  test "editing duplicate intro bindings changes only the last, even after a title patch", %{
    scope: scope
  } do
    binding = fn id, text ->
      %{
        "id" => id,
        "type" => "field-richText",
        "fieldName" => "intro",
        "value" => %{"blocks" => [para("p1", text)]}
      }
    end

    first = binding.("first", "A")
    last = binding.("last", "B")
    body = para("free", "Body")
    tail = para("tail", "End")
    attrs = %{"title" => "Article", "blocks" => [first, body, last, tail]}
    {:ok, doc} = Content.create_document("fieldopspub", attrs, @dataset, scope)
    assert doc.content["intro"] == last["value"]

    edited = patch_field!(doc, "intro", "C")
    assert hd(edited.content["blocks"]) == first
    expected = [first, body, %{last | "value" => edited.content["intro"]}, tail]
    assert edited.content["blocks"] == expected

    retitled = retitle!(edited, scope)
    assert retitled.content["blocks"] == expected
    assert retitled.content["intro"] == edited.content["intro"]
  end

  for {field, top?} <- [{"body", false}, {"intro", true}, {"blocks", false}] do
    test "a standalone #{field} edit survives a later title patch", %{scope: scope} do
      field = unquote(field)
      attrs = %{"title" => "Article", field => %{"blocks" => [para("p1", "Before")]}}
      attrs = if unquote(top?), do: Map.put(attrs, "blocks", [para("free", "Body")]), else: attrs
      {:ok, doc} = Content.create_document("fieldopspub", attrs, @dataset, scope)
      edited = patch_field!(doc, field)
      assert Map.delete(edited.content, field) == Map.delete(doc.content, field)
      assert retitle!(edited, scope).content[field] == edited.content[field]
    end
  end

  test "a derived preview cannot accept an edit that the next title patch would discard", %{
    scope: scope
  } do
    attrs = %{"title" => "Article", "blocks" => [para("free", "Body")]}
    {:ok, doc} = Content.create_document("fieldopspub", attrs, @dataset, scope)

    for field <- ["preview", "blocks"] do
      resp =
        post_ops("field-ops-write-token", pub_id(doc), field, %{
          "ops" => [append("added", "New")],
          "ifRev" => doc.rev
        })

      assert json_response(resp, 422)["error"]["code"] == "invalid_op"
      assert Repo.reload!(doc).rev == doc.rev
    end

    assert retitle!(doc, scope).content["preview"]["description"] == "Body"
  end

  test "a batch with no net change keeps the current revision", %{scope: scope} do
    doc = create!(scope)

    resp =
      post_ops("field-ops-write-token", pub_id(doc), "body", %{
        "ops" => [append("p1", "Temporary"), %{"op" => "remove-block", "id" => "p1"}],
        "ifRev" => doc.rev
      })

    result = json_response(resp, 200)["result"]
    assert result["no_op"]
    assert result["rev"] == doc.rev
    assert Repo.reload!(doc).rev == doc.rev
  end

  for route <- ["/ops", "/fields/body/ops"] do
    test "a scoped recovery fence on #{route} advances an unchanged draft and rejects a late write",
         %{scope: scope} do
      {ws, project} = TenancyFixtures.ensure_default_scope!()
      attrs = %{"title" => "Article", "blocks" => [para("p1", "Meet")]}
      {:ok, doc} = Content.create_document("fieldopspub", attrs, @dataset, scope)

      # A revision-only write must not refresh an older document's projections.
      doc = Repo.update!(Ecto.Changeset.change(doc, content: Map.delete(doc.content, "preview")))

      path =
        "/w/#{ws.slug}/p/#{project.slug}/v1/data/doc/#{@dataset}/fieldopspub/#{pub_id(doc)}" <>
          unquote(route)

      submit = fn text, opts ->
        op = %{
          "op" => "patch-block",
          "id" => "p1",
          "patch" => Map.take(para("p1", text), ["content"])
        }

        body = Map.merge(%{"ops" => [op], "ifRev" => doc.rev}, opts)

        scoped_conn()
        |> put_req_header("authorization", "Bearer field-ops-write-token")
        |> put_req_header("content-type", "application/json")
        |> post(path, Jason.encode!(body))
      end

      ordinary = json_response(submit.("Meet", %{}), 200)["result"]
      assert ordinary["no_op"]
      assert ordinary["rev"] == doc.rev

      receipt = json_response(submit.("Meet", %{"fence" => true}), 200)["result"]
      refute receipt["rev"] == doc.rev
      assert receipt["fenced"]
      refute receipt["no_op"]
      assert {:ok, revision} = Content.get_revision_by_rev(receipt["rev"], @dataset, scope)
      assert revision.action == "fence"
      assert revision.content == doc.content

      late = json_response(submit.("Meet today", %{}), 412)
      assert late["error"]["code"] == "precondition_failed"
      assert late["error"]["details"]["actual"] == receipt["rev"]
      stored = Repo.reload!(doc)
      assert stored.rev == receipt["rev"]
      assert stored.content == doc.content
      stale = json_response(submit.("Meet", %{"fence" => true}), 412)
      assert stale["error"]["details"]["actual"] == receipt["rev"]

      changed =
        submit.("Meet at noon", %{"ifRev" => stored.rev, "fence" => true})
        |> json_response(200)
        |> Map.fetch!("result")

      refute changed["fenced"]
      assert {:ok, update} = Content.get_revision_by_rev(changed["rev"], @dataset, scope)
      assert update.action == "update"
      assert update.content["blocks"] == [para("p1", "Meet at noon")]
    end
  end

  test "a recovery fence forks the first draft and leaves the published version alone", %{
    scope: scope
  } do
    attrs = %{"title" => "Article", "blocks" => [para("p1", "Meet")]}
    {:ok, doc} = Content.create_document("fieldopspub", attrs, @dataset, scope)
    {:ok, published} = Content.publish_document(pub_id(doc), doc.type, @dataset, scope)

    published =
      Repo.update!(
        Ecto.Changeset.change(published, content: Map.delete(published.content, "preview"))
      )

    request = fn text, fence ->
      op = %{
        "op" => "patch-block",
        "id" => "p1",
        "patch" => Map.take(para("p1", text), ["content"])
      }

      post_ops("field-ops-write-token", pub_id(doc), "body", %{
        "ops" => [op],
        "ifRev" => published.rev,
        "fence" => fence
      })
    end

    receipt = json_response(request.("Meet", true), 200)["result"]
    assert receipt["written_doc_id"] == doc.doc_id
    refute receipt["rev"] == published.rev
    assert {:ok, revision} = Content.get_revision_by_rev(receipt["rev"], @dataset, scope)
    assert revision.action == "fence"
    assert revision.content == published.content

    assert json_response(request.("Meet today", false), 412)["error"]["code"] ==
             "precondition_failed"

    assert Repo.reload!(published).rev == published.rev
  end

  test "a field discarded by the writer rolls back the revision", %{scope: scope} do
    doc = create!(scope)
    # The envelope strips this reserved key even when a schema declares it.
    resp =
      post_ops("field-ops-write-token", pub_id(doc), "field_revs", %{
        "ops" => [append("p1", "Discarded")],
        "ifRev" => doc.rev
      })

    assert json_response(resp, 422)["error"]["code"] == "invalid_op"
    saved = Repo.reload!(doc)
    assert saved.rev == doc.rev
    assert saved.content == doc.content
  end

  test "a batch applies in order to the field and answers the new rev", %{scope: scope} do
    doc = create!(scope)

    resp =
      post_ops("field-ops-write-token", pub_id(doc), "description", %{
        "ops" => [append("p1", "one"), append("p2", "two")],
        "ifRev" => doc.rev
      })

    assert resp.status == 200, resp.resp_body
    result = Jason.decode!(resp.resp_body)["result"]
    assert result["field"] == "description"
    assert Enum.map(result["blocks"], & &1["id"]) == ["p1", "p2"]

    {:ok, saved} = draft(doc, scope)
    assert result["rev"] == saved.rev
    assert Enum.map(saved.content["description"]["blocks"], & &1["id"]) == ["p1", "p2"]

    # The answered rev is the fence for the next batch, which edits the draft.
    resp =
      post_ops("field-ops-write-token", pub_id(doc), "description", %{
        "ops" => [%{"op" => "remove-block", "id" => "p1"}],
        "ifRev" => result["rev"]
      })

    assert resp.status == 200, resp.resp_body
    {:ok, saved} = draft(doc, scope)
    assert Enum.map(saved.content["description"]["blocks"], & &1["id"]) == ["p2"]
  end

  test "a stale ifRev answers 412 and writes nothing", %{scope: scope} do
    doc = create!(scope)

    resp =
      post_ops("field-ops-write-token", pub_id(doc), "description", %{
        "ops" => [append("p1", "one")],
        "ifRev" => doc.rev <> "-stale"
      })

    assert resp.status == 412, resp.resp_body
    error = Jason.decode!(resp.resp_body)["error"]
    assert error["code"] == "precondition_failed"
    assert error["details"]["actual"] == doc.rev
    assert_unwritten(doc, scope)
  end

  # `"fence": "blocks"` (studio task-86f75846c256e3b4): a stale ifRev holds only when a
  # block the batch depends on changed since; another writer's paragraph or another field
  # does not stop it. Without the opt-in the same stale rev answers 412, as above.
  test "with fence: blocks, a batch on an older rev lands when its blocks are unchanged", %{
    scope: scope
  } do
    doc = create!(scope)

    ok = fn ops, rev ->
      post_ops("field-ops-write-token", pub_id(doc), "description", %{
        "ops" => ops,
        "ifRev" => rev,
        "fence" => "blocks"
      })
    end

    seeded =
      Jason.decode!(ok.([append("p1", "one"), append("p2", "two")], doc.rev).resp_body)["result"][
        "rev"
      ]

    patch = fn id, text ->
      %{
        "op" => "patch-block",
        "id" => id,
        "patch" => %{"content" => [%{"type" => "text", "value" => text}]}
      }
    end

    # A writes in p1; then B, still on the seeded rev, writes in p2 and appends p3.
    assert ok.([patch.("p1", "one by A")], seeded).status == 200

    resp =
      ok.(
        [
          patch.("p2", "two by B"),
          %{"op" => "insert-after", "afterId" => "p2", "block" => para("p3", "three")}
        ],
        seeded
      )

    assert resp.status == 200, resp.resp_body

    {:ok, saved} = draft(doc, scope)
    texts = Enum.map(saved.content["description"]["blocks"], &hd(&1["content"])["value"])
    assert texts == ["one by A", "two by B", "three"]
    assert Jason.decode!(resp.resp_body)["result"]["rev"] == saved.rev

    # B again on the seeded rev, now in p1, which A changed since: 412, nothing written.
    resp = ok.([patch.("p1", "one by B")], seeded)
    assert resp.status == 412, resp.resp_body
    assert {:ok, %{rev: rev}} = draft(doc, scope)
    assert rev == saved.rev

    # Without the opt-in, the stale rev is refused even for a block nobody touched.
    resp =
      post_ops("field-ops-write-token", pub_id(doc), "description", %{
        "ops" => [patch.("p3", "three by B")],
        "ifRev" => seeded
      })

    assert resp.status == 412, resp.resp_body
  end

  # `"fence": "fields"` (task-826d977bfd0a6ad8, decision record 0022): a stale ifRev holds
  # only when the field itself changed since, and then the refusal is a 422
  # `field_conflict` naming it, as for a fields-fenced mutate patch.
  test "with fence: fields, another field's write is no refusal and a change to this one is a 422 field_conflict",
       %{scope: scope} do
    doc = create!(scope)

    ops = fn ops, rev, extra ->
      post_ops(
        "field-ops-write-token",
        pub_id(doc),
        "description",
        Map.merge(%{"ops" => ops, "ifRev" => rev}, extra)
      )
    end

    # Another editor changes the title after this one read r0.
    {:ok, _} =
      Content.apply_mutations(
        [
          %{"patch" => %{"id" => doc.doc_id, "type" => "fieldopspub", "set" => %{"title" => "B"}}}
        ],
        @dataset,
        scope
      )

    {:ok, %{rev: r1}} = draft(doc, scope)
    resp = ops.([append("p1", "one")], doc.rev, %{"fence" => "fields"})
    assert resp.status == 200, resp.resp_body
    {:ok, saved} = draft(doc, scope)
    assert saved.title == "B"

    # Now the field itself changed since r1: a 422 that names it, nothing written.
    resp = ops.([append("p2", "two")], r1, %{"fence" => "fields"})
    assert resp.status == 422, resp.resp_body
    error = Jason.decode!(resp.resp_body)["error"]
    assert error["code"] == "field_conflict"
    assert error["details"]["fields"] == ["description"]
    assert error["details"]["expected"] == r1
    assert error["details"]["actual"] == saved.rev
    assert error["details"]["id"] == doc.doc_id
    assert {:ok, %{rev: rev}} = draft(doc, scope)
    assert rev == saved.rev

    # Without the opt-in the same stale rev keeps its 412.
    resp = ops.([append("p2", "two")], r1, %{})
    assert resp.status == 412, resp.resp_body
  end

  test "one invalid op fails the whole batch and nothing is written", %{scope: scope} do
    doc = create!(scope)

    resp =
      post_ops("field-ops-write-token", pub_id(doc), "description", %{
        "ops" => [append("p1", "one"), append("p1", "duplicate id")],
        "ifRev" => doc.rev
      })

    assert resp.status == 422, resp.resp_body
    assert Jason.decode!(resp.resp_body)["error"]["code"] == "invalid_op"
    assert_unwritten(doc, scope)
  end

  test "a block outside the field's vocabulary is refused by name", %{scope: scope} do
    doc = create!(scope)

    resp =
      post_ops("field-ops-write-token", pub_id(doc), "description", %{
        "ops" => [
          append("p1", "one"),
          %{
            "op" => "append-block",
            "block" => %{"id" => "h", "type" => "heading", "level" => 1, "text" => "x"}
          }
        ],
        "ifRev" => doc.rev
      })

    assert resp.status == 422, resp.resp_body
    error = Jason.decode!(resp.resp_body)["error"]
    assert error["code"] == "invalid_op"
    assert error["message"] =~ "heading level 1"
    assert_unwritten(doc, scope)
  end

  test "a field that is not a block-editor field is refused", %{scope: scope} do
    doc = create!(scope)

    for field <- ["notes", "no_such_field"] do
      resp =
        post_ops("field-ops-write-token", pub_id(doc), field, %{
          "ops" => [append("p1", "one")],
          "ifRev" => doc.rev
        })

      assert resp.status == 422, resp.resp_body
      error = Jason.decode!(resp.resp_body)["error"]
      assert error["code"] == "invalid_op"
      assert error["message"] =~ field
    end

    assert_unwritten(doc, scope)
  end

  test "an empty ops list or a missing ifRev is refused before anything is read", %{
    scope: scope
  } do
    doc = create!(scope)

    for body <- [%{"ops" => [], "ifRev" => doc.rev}, %{"ops" => [append("p1", "one")]}] do
      resp = post_ops("field-ops-write-token", pub_id(doc), "description", body)
      assert resp.status == 422, resp.resp_body
      assert Jason.decode!(resp.resp_body)["error"]["code"] == "malformed_op"
    end

    assert_unwritten(doc, scope)
  end

  test "a read-tier token is refused at the write gate", %{scope: scope} do
    doc = create!(scope)

    resp =
      post_ops("field-ops-read-token", pub_id(doc), "description", %{
        "ops" => [append("p1", "one")],
        "ifRev" => doc.rev
      })

    assert resp.status == 403, resp.resp_body
    assert_unwritten(doc, scope)
  end

  test "a token from another workspace cannot reach the document", %{scope: scope} do
    doc = create!(scope)
    other_ws = TenancyFixtures.create_workspace!()
    other_proj = TenancyFixtures.create_project!(other_ws)
    # The type exists over there too, so the refusal is the document lookup.
    register_schema!(workspace_id: other_ws.id, project_id: other_proj.id)
    Auth.create_token("field-ops-foreign-token", "f", @dataset, ["read", "write"], other_ws.id)

    resp =
      post_ops("field-ops-foreign-token", pub_id(doc), "description", %{
        "ops" => [append("p1", "one")],
        "ifRev" => doc.rev
      })

    assert resp.status == 404, resp.resp_body
    assert Jason.decode!(resp.resp_body)["error"]["message"] == "document not found"
    assert_unwritten(doc, scope)
  end

  # task-61b7cf04d2662f85: the door named the draft, a publish removed it before the op
  # ran, and the op answered 404. The document moved under the fence: a 412 with the
  # published row's rev, which the caller resends on.
  test "an op whose draft a publish removed answers rev_mismatch with the published rev",
       %{scope: scope} do
    doc = create!(scope)
    {:ok, _} = Content.publish_document(pub_id(doc), "fieldopspub", @dataset, scope)
    {:ok, published} = Content.get_document(pub_id(doc), "fieldopspub", @dataset, scope)
    opts = scope ++ [if_rev: doc.rev]

    # The op the door aimed at `drafts.<id>` found it gone.
    gone =
      Content.apply_field_block_ops(
        doc.doc_id,
        "fieldopspub",
        "description",
        [append("p1", "x")],
        @dataset,
        opts
      )

    assert {:error, :not_found} = gone

    result =
      BarkparkWeb.DocumentOpsController.draft_gone_under(
        gone,
        doc.doc_id,
        "fieldopspub",
        @dataset,
        opts
      )

    actual = published.rev
    assert {:error, {:rev_mismatch, %{actual: ^actual}}} = result

    assert %{status: 412, code: "precondition_failed"} =
             Barkpark.Content.Errors.to_envelope(result)

    # A doc gone for good stays a 404; any other answer passes through.
    assert {:error, :not_found} =
             BarkparkWeb.DocumentOpsController.draft_gone_under(
               {:error, :not_found},
               "drafts.nope",
               "fieldopspub",
               @dataset,
               opts
             )

    assert {:error, :not_found} =
             BarkparkWeb.DocumentOpsController.draft_gone_under(
               {:error, :not_found},
               pub_id(doc),
               "fieldopspub",
               @dataset,
               opts
             )
  end
end
