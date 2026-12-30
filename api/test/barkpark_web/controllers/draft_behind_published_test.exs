defmodule BarkparkWeb.DraftBehindPublishedTest do
  @moduledoc """
  Publishing a draft whose published document was changed after the draft was made
  (`Content.StaleDraft`): 409 `draft_behind_published`, nothing written, both texts
  kept. For a Paper and for a type of the workspace's own, and for each way to
  publish: the API, a schedule, a proposal's draft and a call with no review.

  The publisher can go on in two ways: discard the draft, or publish it over the
  published version they were shown. What the server writes in a published row by
  itself stops nothing.
  """
  # @impacted-by lib/barkpark/content/stale_draft.ex
  # @impacted-by lib/barkpark/content/lifecycle.ex
  # @impacted-by lib/barkpark/content/publish_approval.ex
  # @impacted-by lib/barkpark/content/scheduled_publishes.ex
  # @impacted-by lib/barkpark/content/papers/proposals.ex
  use BarkparkWeb.ConnCase, async: false
  use Oban.Testing, repo: Barkpark.Repo

  import Ecto.Query

  alias Barkpark.{Auth, Content, LabelFixtures, Repo, TenancyFixtures}

  alias Barkpark.Content.{
    Document,
    Lifecycle,
    MutationEvent,
    PublishApproval,
    Revision,
    ScheduledPublish,
    Writer
  }

  alias Barkpark.Content.Papers.{CacheRefresh, Proposals}
  alias Barkpark.Content.Workers.ScheduledPublishWorker

  @ds "production"
  @article "artikkel"
  @old "The first text."
  @draft "The text of the draft."
  @newer "The newer published text."

  setup do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @article,
          "title" => "Artikkel",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "ingress", "type" => "text"},
            %{"name" => "note", "type" => "text"},
            %{"name" => "about", "type" => "reference", "refType" => @article}
          ]
        },
        @ds,
        scope
      )

    raw = "stale-draft-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(raw, "w", @ds, ~w(read write publish admin), ws.id)
    {:ok, raw: raw, scope: scope}
  end

  # ── The two kinds of document ──────────────────────────────────────────────

  defp blocks(text) do
    [
      %{"id" => "h-1", "type" => "heading", "level" => 1, "text" => "Title"},
      %{"id" => "b-1", "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}
    ]
  end

  defp id(type), do: "stale-#{type}-#{System.unique_integer([:positive])}"

  defp publish_first!(@article, id, c) do
    doc = %{"_id" => id, "_type" => @article, "title" => "Title", "ingress" => @old}
    mutate!(c, %{"createOrReplace" => doc, "publish" => true})
  end

  defp publish_first!("paper", id, _c), do: ingest!(id, @old)

  # A push of the whole Paper writes the published row and leaves the draft.
  defp ingest!(id, text) do
    # Each call of the fixture has labels of its own; a second push keeps the first.
    kept = with nil <- row(id, "paper"), do: %{content: %{}}
    labels = Map.take(kept.content, ["description", "tags"])
    attrs = Map.merge(%{"slug" => id, "blocks" => blocks(text)}, labels)
    {:ok, paper} = Content.upsert_paper(LabelFixtures.paper_attrs(attrs))
    paper
  end

  defp field(@article), do: "ingress"
  defp field("paper"), do: "blocks"
  defp value(@article, text), do: text
  defp value("paper", text), do: blocks(text)

  defp save!(type, id, text, c),
    do:
      mutate!(c, %{
        "patch" => %{"id" => id, "type" => type, "set" => %{field(type) => value(type, text)}}
      })

  defp change_published!("paper", id, text), do: ingest!(id, text)
  defp change_published!(type, id, text), do: write!(id, type, %{field(type) => text})

  # A write of the published row that leaves no history, as an older release or a
  # plugin can make it.
  defp write!(id, type, fields) do
    doc = row(id, type)

    doc
    |> Document.changeset(%{
      "content" => Map.merge(doc.content, fields),
      "rev" => Writer.generate_rev()
    })
    |> Repo.update!()
  end

  defp seed!(type, c) do
    id = id(type)
    publish_first!(type, id, c)
    save!(type, id, @draft, c)
    assert text(row(id, type)) == @old
    assert text(draft(id, type)) == @draft
    id
  end

  defp stale!(type, c) do
    id = seed!(type, c)
    change_published!(type, id, @newer)
    id
  end

  defp row(id, type) do
    case Content.get_document(id, type, @ds) do
      {:ok, doc} -> doc
      _ -> nil
    end
  end

  defp draft(id, type), do: row("drafts." <> id, type)

  defp text(nil), do: nil
  defp text(%{type: "paper"} = doc), do: doc.content["blocks"] |> List.last() |> words()
  defp text(doc), do: doc.content["ingress"]
  defp words(%{"content" => content}), do: Enum.map_join(content, & &1["value"])

  # ── The requests ───────────────────────────────────────────────────────────

  defp send_json(c, path, body) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> c.raw)
    |> put_req_header("content-type", "application/json")
    |> post(path, Jason.encode!(body))
  end

  defp mutate(c, op), do: send_json(c, "/v1/data/mutate/#{@ds}", %{"mutations" => [op]})

  defp mutate!(c, op) do
    resp = mutate(c, op)
    assert resp.status == 200, resp.resp_body
    json_response(resp, 200)
  end

  defp review(c, type, id, more \\ %{}),
    do:
      send_json(
        c,
        "/v1/data/publish-review/#{@ds}",
        Map.merge(%{"id" => id, "type" => type}, more)
      )

  defp confirm(c, type, id, review) do
    approval = %{"confirm" => true, "review" => review["review"]}
    mutate(c, %{"publish" => %{"id" => id, "type" => type, "publishApproval" => approval}})
  end

  defp publish(c, type, id) do
    case review(c, type, id) do
      %{status: 200} = resp -> confirm(c, type, id, json_response(resp, 200))
      refused -> refused
    end
  end

  # The refusal has its own code and both rows are as they were, byte for byte.
  defp assert_stopped(type, id, fields, request) do
    before = {row(id, type), draft(id, type)}
    error = request.() |> json_response(409) |> Map.fetch!("error")
    assert error["code"] == "draft_behind_published"
    assert error["message"] =~ "nothing was published"
    assert error["message"] =~ "Both texts are kept"
    assert error["hint"] =~ "bp doc discard-draft #{type} #{id}"
    assert error["details"]["fields"] == fields
    assert error["details"]["publishedRevision"] == row(id, type).rev
    assert {row(id, type), draft(id, type)} == before
    assert text(draft(id, type)) not in [nil, text(row(id, type))]
    error
  end

  for type <- ["artikkel", "paper"] do
    describe "#{type}:" do
      @describetag type: type

      test "a draft older than the published text is not published", %{type: type} = c do
        id = stale!(type, c)
        assert_stopped(type, id, [field(type)], fn -> publish(c, type, id) end)
        assert text(row(id, type)) == @newer
      end

      test "saving the old draft again does not make it newer", %{type: type} = c do
        id = stale!(type, c)
        save!(type, id, "Saved again.", c)
        assert_stopped(type, id, [field(type)], fn -> publish(c, type, id) end)
        assert text(draft(id, type)) == "Saved again."
      end

      test "a publish with no review, and one from the server, stop too", %{type: type} = c do
        id = stale!(type, c)
        op = %{"publish" => %{"id" => id, "type" => type}}
        assert_stopped(type, id, [field(type)], fn -> mutate(c, op) end)

        assert {:error, {:draft_behind_published, %{id: ^id}}} =
                 Content.publish_document(id, type, @ds, c.scope)

        assert {text(row(id, type)), text(draft(id, type))} == {@newer, @draft}
      end

      test "a draft with nothing that says what it was made from stops", %{type: type} = c do
        id = stale!(type, c)
        Repo.delete_all(from(e in MutationEvent, where: e.doc_id == ^"drafts.#{id}"))
        assert_stopped(type, id, [field(type)], fn -> publish(c, type, id) end)

        # Not even the history.
        id = bare!(type, 10, c)
        assert_stopped(type, id, [field(type)], fn -> publish(c, type, id) end)
      end

      test "an old draft with nothing recorded is published when nothing changed",
           %{type: type} = c do
        id = bare!(type, -10, c)
        assert publish(c, type, id).status == 200
        assert text(row(id, type)) == @draft
      end

      test "edit and publish, and a first publish, are as before", %{type: type} = c do
        id = seed!(type, c)
        assert publish(c, type, id).status == 200
        assert text(row(id, type)) == @draft
        assert draft(id, type) == nil
        save!(type, id, "Next.", c)
        assert publish(c, type, id).status == 200
        assert text(row(id, type)) == "Next."
      end

      test "the same change in both texts is no conflict", %{type: type} = c do
        id = seed!(type, c)
        change_published!(type, id, @draft)
        assert publish(c, type, id).status == 200
      end

      test "discarding the draft keeps the newer text", %{type: type} = c do
        id = stale!(type, c)
        mutate!(c, %{"discardDraft" => %{"id" => id, "type" => type}})
        assert {text(row(id, type)), draft(id, type)} == {@newer, nil}
        save!(type, id, "Next.", c)
        assert publish(c, type, id).status == 200
        assert text(row(id, type)) == "Next."
      end

      test "the draft can be published over the version that was shown", %{type: type} = c do
        id = stale!(type, c)
        error = assert_stopped(type, id, [field(type)], fn -> publish(c, type, id) end)
        over = %{"overPublished" => error["details"]["publishedRevision"]}
        shown = c |> review(type, id, over) |> json_response(200)
        assert shown["before"]["content"][field(type)] == row(id, type).content[field(type)]
        newer = row(id, type)
        assert confirm(c, type, id, shown).status == 200
        assert {text(row(id, type)), draft(id, type)} == {@draft, nil}

        # The text that was replaced can be restored.
        assert Repo.exists?(from(r in Revision, where: r.doc_id == ^id and r.rev == ^newer.rev))
      end

      test "a change while the publisher confirms stops it again", %{type: type} = c do
        id = stale!(type, c)
        over = %{"overPublished" => row(id, type).rev}
        shown = c |> review(type, id, over) |> json_response(200)
        change_published!(type, id, "Newer still.")
        before = {row(id, type), draft(id, type)}
        error = c |> confirm(type, id, shown) |> json_response(409) |> Map.fetch!("error")
        assert error["code"] == "publish_review_stale"
        assert {row(id, type), draft(id, type)} == before
        assert_stopped(type, id, [field(type)], fn -> publish(c, type, id) end)
        # The choice was for the version before this one.
        assert_stopped(type, id, [field(type)], fn -> review(c, type, id, over) end)
        assert text(row(id, type)) == "Newer still."
      end

      test "an ordinary review does not let newer text be replaced", %{type: type} = c do
        id = seed!(type, c)
        shown = c |> review(type, id) |> json_response(200)
        change_published!(type, id, @newer)
        assert c |> confirm(type, id, shown) |> json_response(409)
        assert {text(row(id, type)), text(draft(id, type))} == {@newer, @draft}
      end

      test "a scheduled publish fails and says why, and the next one runs", %{type: type} = c do
        id = seed!(type, c)
        other = seed!(type, c)
        [first, second] = for one <- [id, other], do: schedule!(c, type, one)
        change_published!(type, id, @newer)
        for one <- [first, second], do: perform_job(ScheduledPublishWorker, %{"id" => one})

        assert %{status: "failed", reason: reason} = fetch(first)
        assert reason =~ "the published version was changed after the draft was made"
        assert {text(row(id, type)), text(draft(id, type))} == {@newer, @draft}
        assert %{status: "published"} = fetch(second)
        assert text(row(other, type)) == @draft
      end

      test "a schedule confirmed over the newer text runs, for that text only",
           %{type: type} = c do
        id = stale!(type, c)
        other = stale!(type, c)

        [first, second] =
          for one <- [id, other],
              do: schedule!(c, type, one, %{"overPublished" => row(one, type).rev})

        change_published!(type, other, "Newer still.")
        for one <- [first, second], do: perform_job(ScheduledPublishWorker, %{"id" => one})
        assert %{status: "published"} = fetch(first)
        assert text(row(id, type)) == @draft
        assert %{status: "failed"} = fetch(second)
        assert {text(row(other, type)), text(draft(other, type))} == {"Newer still.", @draft}
      end

      for {name, fields} <- [
            superseded: %{"superseded_by" => "another"},
            rendered: %{"body_html" => "<p>x</p>", "body_html_sv" => 99},
            preview: %{"preview" => %{"title" => "x"}},
            exported: %{"bp_export_status" => %{"state" => "sent"}}
          ] do
        @tag fields: fields
        test "a server write stops nothing (#{name})", %{type: type} = c do
          id = seed!(type, c)
          write!(id, type, c.fields)
          assert publish(c, type, id).status == 200
          assert text(row(id, type)) == @draft
        end
      end
    end
  end

  # The two rows and nothing else: no event, no history. The published row was
  # written `seconds` after the draft was made.
  defp bare!(type, seconds, c) do
    id = id(type)
    made = DateTime.add(DateTime.utc_now(), -60)
    labels = Map.take(LabelFixtures.paper_attrs(), ["description", "tags"])

    for {doc_id, text, at, status} <- [
          {id, @newer, DateTime.add(made, seconds), "published"},
          {"drafts." <> id, @draft, made, "draft"}
        ] do
      %Document{inserted_at: at, updated_at: at}
      |> Document.changeset(%{
        "doc_id" => doc_id,
        "type" => type,
        "dataset" => @ds,
        "title" => "Title",
        "status" => status,
        "content" => Map.put(labels, field(type), value(type, text)),
        "rev" => Writer.generate_rev(),
        "workspace_id" => c.scope[:workspace_id],
        "project_id" => c.scope[:project_id]
      })
      |> Repo.insert!()
    end

    id
  end

  defp schedule!(c, type, id, more \\ %{}) do
    shown = c |> review(type, id, more) |> json_response(200)

    body = %{
      "id" => id,
      "type" => type,
      "publishAt" => DateTime.utc_now() |> DateTime.add(3600) |> DateTime.to_iso8601(),
      "publishApproval" => %{"confirm" => true, "review" => shown["review"]}
    }

    c
    |> send_json("/v1/data/schedules/#{@ds}", body)
    |> json_response(201)
    |> get_in(["schedule", "_id"])
  end

  defp fetch(schedule_id), do: Repo.get(ScheduledPublish, schedule_id)

  describe "what the server writes by itself" do
    test "a reference taken out of the published text and the draft", c do
      target = id(@article)
      publish_first!(@article, target, c)
      id = id(@article)
      publish_first!(@article, id, c)
      write!(id, @article, %{"about" => %{"_type" => "reference", "_ref" => target}})
      save!(@article, id, @draft, c)
      Content.disconnect_references(target, @ds, c.scope)
      refute get_in(row(id, @article).content, ["about", "_ref"]) == target
      assert publish(c, @article, id).status == 200
    end

    test "a document that replaces another marks it, and its draft can be published", c do
      id = seed!(@article, c)
      next = id(@article)

      mutate!(c, %{
        "createOrReplace" => %{
          "_id" => next,
          "_type" => @article,
          "title" => "Next",
          "ingress" => "x",
          "supersedes" => id
        },
        "publish" => true
      })

      assert row(id, @article).content["superseded_by"] == next
      assert publish(c, @article, id).status == 200
    end

    test "the render cache of a Paper typed in without history", c do
      id = id("paper")
      ingest!(id, @old)
      typed!(id, "Typed in the published Paper.")
      propose!(id)
      paper = write!(id, "paper", %{"body_html_sv" => 0})
      assert {:ok, _} = CacheRefresh.refresh(paper, paper.content["blocks"], @ds)
      assert publish(c, "paper", id).status == 200
    end

    test "a new grid in an embedded sheet", c do
      id = id("paper")
      sheet = fn grid -> %{"id" => "s-1", "type" => "sheet", "ref" => "x", "snapshot" => grid} end
      ingest!(id, @old)
      write!(id, "paper", %{"blocks" => blocks(@old) ++ [sheet.(%{"rows" => [["1"]]})]})

      patch = %{"id" => id, "type" => "paper", "set" => %{"description" => "From the draft."}}
      mutate!(c, %{"patch" => patch})
      write!(id, "paper", %{"blocks" => blocks(@old) ++ [sheet.(%{"rows" => [["2"]]})]})

      assert :ok = stale(id, "paper")
    end
  end

  defp stale(id, type) do
    draft = draft(id, type)
    Barkpark.Content.StaleDraft.check(draft, draft.content, row(id, type), [])
  end

  # Typing in the published Paper: a block op, which leaves no revision.
  defp typed!(id, text) do
    {:ok, _} =
      Content.apply_paper_block_op(
        id,
        %{
          "op" => "patch-block",
          "id" => "b-1",
          "patch" => %{"content" => [%{"type" => "text", "value" => text}]}
        },
        @ds
      )
  end

  # An agent's proposal: a draft with one more block.
  defp propose!(id) do
    source = id("paper")
    ingest!(source, "The source.")
    block = %{"id" => "p-1", "type" => "paragraph", "content" => [text_node("Proposed.")]}

    {:ok, _} =
      Proposals.propose_paper_blocks(
        id,
        [%{"op" => "append-block", "block" => block}],
        %{"doc_id" => source, "agent" => "agent"},
        @ds
      )
  end

  defp text_node(text), do: %{"type" => "text", "value" => text}

  describe "a proposal's draft" do
    test "stops when the Paper was changed after the proposal", c do
      id = id("paper")
      ingest!(id, @old)
      propose!(id)
      ingest!(id, @newer)
      assert_stopped("paper", id, ["blocks"], fn -> publish(c, "paper", id) end)
      assert text(row(id, "paper")) == @newer
      assert text(draft(id, "paper")) == "Proposed."
    end

    test "stops when somebody typed in the published Paper after it", c do
      id = id("paper")
      ingest!(id, @old)
      propose!(id)
      typed!(id, @newer)
      assert_stopped("paper", id, ["blocks"], fn -> publish(c, "paper", id) end)
    end

    test "is published when nothing changed, also after typing before it", c do
      id = id("paper")
      ingest!(id, @old)
      typed!(id, "Typed first.")
      propose!(id)
      assert publish(c, "paper", id).status == 200
      assert text(row(id, "paper")) == "Proposed."
    end
  end

  test "several publishes: the stale one is refused by name and the others stand", c do
    stale = stale!(@article, c)
    fine = seed!(@article, c)
    assert_stopped(@article, stale, ["ingress"], fn -> publish(c, @article, stale) end)
    assert publish(c, @article, fine).status == 200
    assert text(row(fine, @article)) == @draft
  end

  test "a caller who may not read the whole document is told nothing about it", c do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "hemmelig",
          "title" => "Hemmelig",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "ingress", "type" => "text"},
            %{"name" => "secret", "type" => "text", "private" => true}
          ]
        },
        @ds,
        c.scope
      )

    base = %Document{
      id: Ecto.UUID.generate(),
      doc_id: "x",
      type: "hemmelig",
      dataset: @ds,
      title: "T",
      rev: "r2",
      content: %{"secret" => "new"},
      updated_at: DateTime.utc_now(),
      workspace_id: c.scope[:workspace_id]
    }

    draft = %{base | doc_id: "drafts.x", rev: "d1", content: %{"secret" => "old"}}
    draft = %{draft | inserted_at: DateTime.add(DateTime.utc_now(), -60)}

    ctx = %Barkpark.Content.CallerContext{principal_type: :api_token, token_id: "t"}
    opts = [caller_context: ctx, source: :api] ++ c.scope

    assert {:error, {:draft_behind_published, %{fields: ["secret"]}}} =
             Lifecycle.public_result(draft, base, opts)

    assert {:error, :publish_approval_required} = PublishApproval.check(draft, base, opts)
  end
end
