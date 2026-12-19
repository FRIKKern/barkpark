defmodule BarkparkWeb.PortableDocRendererFieldsDoorsTest do
  @moduledoc """
  Every save door judges a tightened renderer field (#27350) through
  `Validate.NewErrors`: with `:portable_doc_refuse_new_errors` on, writing a
  `code` block whose `emphasis` range starts at line 0 is refused at each door,
  and the refusal names the field and what it allows. An old error at the same
  place never blocks the next write (`spec_renderer_fields_test.exs` covers that
  per field; `portable_doc_ratchet_doors_test.exs` and
  `bulldocs_portable_doc_ratchet_test.exs` cover it per door).

  The census at the end lists every function in `lib/` that calls the judge, so
  a new door fails here until it is listed and tested. Synthetic docs only.
  """

  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, LabelFixtures, TenancyFixtures}
  alias Barkpark.StudioChat.PlanPapers

  @ingest_token "barkpark-test-ingest-token"
  @papers "/v1/plugins/bulldocs/papers"
  @sessions "/v1/plugins/bulldocs/sessions"
  @dataset "production"
  @allowed "(code.emphasis[0].from allows an integer of at least 1)"

  setup do
    previous = Application.get_env(:barkpark, :portable_doc_refuse_new_errors)
    on_exit(fn -> Application.put_env(:barkpark, :portable_doc_refuse_new_errors, previous) end)
    Application.delete_env(:barkpark, :portable_doc_refuse_new_errors)
    :ok
  end

  defp refusing!, do: Application.put_env(:barkpark, :portable_doc_refuse_new_errors, true)

  defp para(id),
    do: %{
      "id" => id,
      "type" => "paragraph",
      "content" => [%{"type" => "text", "value" => "Prose #{id}."}]
    }

  defp bad_code(id),
    do: %{
      "id" => id,
      "type" => "code",
      "value" => "x = 1",
      "emphasis" => [%{"from" => 0, "tone" => "comment"}]
    }

  defp append(block), do: %{"op" => "append-block", "block" => block}
  defp unique(prefix), do: "#{prefix}-#{System.unique_integer([:positive])}"

  defp send_json(path, token, body) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("content-type", "application/json")
    |> post(path, Jason.encode!(body))
  end

  defp assert_refused(conn, path) do
    body = json_response(conn, 409)
    error = body["error"] || body
    assert error["code"] == "halted"

    assert error["message"] =~
             "adds 1 PortableDoc error(s): value_not_allowed at #{path} #{@allowed}"
  end

  defp seed_paper!(blocks) do
    slug = unique("fields-door")

    {:ok, _} =
      Content.upsert_paper(
        LabelFixtures.paper_attrs(%{"slug" => slug, "dataset" => @dataset, "blocks" => blocks})
      )

    slug
  end

  defp paper_ids(slug),
    do: Enum.map(Content.get_paper(slug, @dataset).content["blocks"], & &1["id"])

  describe "paper doors (bulldocs)" do
    test "ingest (BlockOps.upsert_blocks_doc)" do
      slug = seed_paper!([para("a")])
      refusing!()

      body = LabelFixtures.paper_attrs(%{"slug" => slug, "dataset" => @dataset})

      conn =
        send_json(@papers, @ingest_token, Map.put(body, "blocks", [para("a"), bad_code("c")]))

      assert_refused(conn, "/blocks/1/emphasis/0/from")
      assert paper_ids(slug) == ["a"]
    end

    test "one op (BlockOps.apply_paper_block_op)" do
      slug = seed_paper!([para("a")])
      refusing!()

      assert_refused(
        send_json("#{@papers}/#{slug}/ops", @ingest_token, append(bad_code("c"))),
        "/blocks/1/emphasis/0/from"
      )

      assert paper_ids(slug) == ["a"]
    end

    test "an op batch (BlockOps.persist_paper_block_result)" do
      slug = seed_paper!([para("a")])
      refusing!()

      assert_refused(
        send_json("#{@papers}/#{slug}/ops", @ingest_token, %{
          "ops" => [append(para("b")), append(bad_code("c"))]
        }),
        "/blocks/2/emphasis/0/from"
      )

      assert paper_ids(slug) == ["a"]
    end

    test "a proposal (Proposals.write_proposed_blocks)" do
      slug = seed_paper!([para("a")])
      source = seed_paper!([para("src")])
      refusing!()

      assert_refused(
        send_json("#{@papers}/#{slug}/proposals", @ingest_token, %{
          "ops" => [append(bad_code("c"))],
          "source" => %{"doc_id" => source, "agent" => "fields-door-test"}
        }),
        "/blocks/1/emphasis/0/from"
      )

      draft = Content.get_paper("drafts." <> slug, @dataset)
      assert draft == nil or not Enum.any?(draft.content["blocks"], &(&1["id"] == "c"))
    end

    test "the validate dry run (BulldocsIngestController.with_portable_doc_check)" do
      refusing!()

      body =
        send_json(
          "#{@papers}/validate",
          @ingest_token,
          LabelFixtures.paper_attrs(%{
            "slug" => unique("fields-dry"),
            "blocks" => [bad_code("c")]
          })
        )
        |> json_response(200)

      assert body["valid"] == false

      assert %{"message" => "value_not_allowed at /blocks/0/emphasis/0/from " <> @allowed} =
               Enum.find(body["violations"], &(&1["code"] == "portable_doc-value_not_allowed"))
    end
  end

  describe "session doors (bulldocs)" do
    defp upsert_session(slug, blocks),
      do:
        send_json(@sessions, @ingest_token, %{
          "slug" => slug,
          "title" => "S",
          "status" => "open",
          "blocks" => blocks
        })

    test "session upsert (BlockOps.upsert_blocks_doc)" do
      slug = unique("fields-session")
      assert json_response(upsert_session(slug, [para("a")]), 200)
      refusing!()

      assert_refused(
        upsert_session(slug, [para("a"), bad_code("c")]),
        "/blocks/1/emphasis/0/from"
      )
    end

    test "session ops (BlockOps.persist_document_blocks)" do
      slug = unique("fields-session-op")
      assert json_response(upsert_session(slug, [para("a")]), 200)
      refusing!()

      assert_refused(
        send_json("#{@sessions}/#{slug}/ops", @ingest_token, append(bad_code("c"))),
        "/blocks/1/emphasis/0/from"
      )
    end
  end

  describe "document doors (/v1/data)" do
    setup do
      ws = TenancyFixtures.default_workspace_id!()
      Auth.create_token("fields-door-token", "w", "test", ["read", "write"], ws)
      Auth.create_token("fields-door-mutate-token", "w", @dataset, ["read", "write"], ws)

      Content.upsert_schema(
        %{"name" => "post", "title" => "Post", "visibility" => "public", "fields" => []},
        "test"
      )

      :ok
    end

    defp create_post!(blocks) do
      id = unique("fields-post")

      resp =
        send_json("/v1/data/mutate/test", "fields-door-token", %{
          "mutations" => [
            %{
              "createOrReplace" => %{
                "_id" => id,
                "_type" => "post",
                "title" => "T",
                "blocks" => blocks
              }
            }
          ]
        })

      assert resp.status == 200, resp.resp_body
      id
    end

    defp post_doc(id), do: Content.get_document("drafts." <> id, "post", "test") |> elem(1)

    defp post_ops(id, body),
      do:
        send_json(
          "/v1/data/doc/test/post/#{id}/ops",
          "fields-door-token",
          Map.put(body, "ifRev", post_doc(id).rev)
        )

    test "document ops, one and a batch (BlockOps.persist_document_blocks)" do
      id = create_post!([para("p1")])
      refusing!()
      assert_refused(post_ops(id, %{"op" => append(bad_code("c"))}), "/blocks/1/emphasis/0/from")

      assert_refused(
        post_ops(id, %{"ops" => [append(para("p2")), append(bad_code("c"))]}),
        "/blocks/2/emphasis/0/from"
      )

      assert Enum.map(post_doc(id).content["blocks"], & &1["id"]) == ["p1"]
    end

    # Plugins-off: the bulldocs plugin registers the paper schema a Paper write resolves its reader against
    @tag :requires_plugins
    test "a paper through /v1/data/mutate (the Bulldocs :before_save hook)" do
      id = unique("fields-mutate")
      refusing!()

      conn =
        send_json("/v1/data/mutate/#{@dataset}", "fields-door-mutate-token", %{
          "mutations" => [
            %{
              "createOrReplace" => %{
                "_id" => id,
                "_type" => "paper",
                "title" => "Mutated paper",
                "blocks" => [para("a"), bad_code("c")]
              }
            }
          ]
        })

      assert_refused(conn, "/blocks/1/emphasis/0/from")
      assert {:error, _} = Content.get_document("drafts." <> id, "paper", @dataset)
    end
  end

  describe "field ops (BlockOps.apply_field_block_ops)" do
    setup do
      {ws, proj} = TenancyFixtures.ensure_default_scope!()
      scope = [workspace_id: ws.id, project_id: proj.id]
      Auth.create_token("fields-door-field-token", "w", "test", ["read", "write"], ws.id)

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => "fieldsdoorpub",
            "title" => "Fields door publication",
            "visibility" => "public",
            "fields" => [
              %{"name" => "title", "title" => "Title", "type" => "string"},
              %{
                "name" => "description",
                "title" => "Description",
                "type" => "richText",
                "editor" => "blocks",
                "blocks" => %{"styles" => ["normal"], "marks" => ["strong"]}
              }
            ]
          },
          "test",
          scope
        )

      {:ok, scope: scope}
    end

    # The field's vocabulary admits no code block, so the tightened field here
    # is a text leaf's `marks` (a mark's attrs must be an object).
    test "a field batch is refused at the marks it adds", %{scope: scope} do
      {:ok, doc} =
        Content.create_document(
          "fieldsdoorpub",
          %{"doc_id" => unique("fields-field"), "title" => "T"},
          "test",
          scope
        )

      bad = %{
        "id" => "m",
        "type" => "paragraph",
        "content" => [
          %{"type" => "text", "value" => "x", "marks" => [%{"type" => "strong", "attrs" => "x"}]}
        ]
      }

      refusing!()
      id = String.replace_prefix(doc.doc_id, "drafts.", "")

      body =
        send_json(
          "/v1/data/doc/test/fieldsdoorpub/#{id}/fields/description/ops",
          "fields-door-field-token",
          %{"ops" => [append(bad)], "ifRev" => doc.rev}
        )
        |> json_response(409)

      error = body["error"] || body
      assert error["code"] == "halted"

      assert error["message"] =~
               "wrong_field_type at /blocks/0/content/0/marks/0/attrs " <>
                 "(text.marks[0].attrs allows an object)"
    end
  end

  describe "a plan paper (PlanPapers.publish, through FromMarkdown.KeptBack)" do
    test "a portabledoc fence holding the refused value is refused" do
      refusing!()

      markdown = """
      # Plan

      ```portabledoc
      [{"id": "c", "type": "code", "value": "x", "emphasis": [{"from": 0, "tone": "comment"}]}]
      ```
      """

      session = unique("sess")
      request = unique("req")
      assert {:error, {:halted, message}} = PlanPapers.publish(session, request, markdown)
      assert message =~ ~r"value_not_allowed at /blocks/\d+/emphasis/0/from \Q#{@allowed}\E"
      assert Content.get_paper(PlanPapers.slug_for(session, request), @dataset) == nil
    end
  end

  # {file under lib/, function} for every call to the judge. A new door is
  # listed here with a test above.
  @doors [
    {"barkpark/content/papers/block_ops.ex", "upsert_blocks_doc_stamped"},
    {"barkpark/content/papers/block_ops.ex", "admitted_apply_paper_block_op"},
    {"barkpark/content/papers/block_ops.ex", "persist_paper_block_result"},
    {"barkpark/content/papers/block_ops.ex", "persist_document_blocks"},
    {"barkpark/content/papers/block_ops.ex", "admitted_apply_field_block_ops"},
    {"barkpark/content/papers/proposals.ex", "write_proposed_blocks"},
    {"barkpark/plugins/bulldocs.ex", "reject_new_portable_doc_errors"},
    {"barkpark/plugins/bulldocs/web/bulldocs_ingest_controller.ex", "with_portable_doc_check"},
    {"barkpark/studio_chat/plan_papers.ex", "publish"}
  ]

  @judge ~r/\b(?:NewErrors\.(?:check|check_touched|split|split_touched|judge)|KeptBack\.check)\(/

  test "the census: every function in lib/ that calls the judge is a listed door" do
    lib = Path.expand("../../../lib", __DIR__)

    found =
      for file <- Path.wildcard(Path.join(lib, "**/*.ex")),
          rel = Path.relative_to(file, lib),
          rel not in [
            "barkpark/portable_doc/validate/new_errors.ex",
            "barkpark/portable_doc/from_markdown/kept_back.ex"
          ],
          {line, _n} <- file |> File.read!() |> String.split("\n") |> Enum.with_index(),
          reduce: {%{}, MapSet.new()} do
        {current, acc} ->
          current =
            case Regex.run(~r/^\s*defp?\s+([a-z_0-9?!]+)/, line) do
              [_, name] -> Map.put(current, rel, name)
              nil -> current
            end

          if Regex.match?(@judge, line) and not String.starts_with?(String.trim(line), "#"),
            do: {current, MapSet.put(acc, {rel, current[rel]})},
            else: {current, acc}
      end
      |> elem(1)

    assert found == MapSet.new(@doors)
  end
end
