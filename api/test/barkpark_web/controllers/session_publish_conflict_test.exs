defmodule BarkparkWeb.SessionPublishConflictTest do
  @moduledoc """
  What a session publish does when the draft and the published session cannot be
  combined (`Content.SessionPublish`), and the doors beside it: a direct publish
  and an unpublish while a draft stands.

  Entries that were only added are combined: `SessionPublishLogTest`. Another
  checkpoint, or logs that differ in more than that, is a 409 `session_conflict`;
  nothing is written and the draft is kept. So is a published session made after
  the draft. The answer says how to go on, and the tests here follow it.
  """
  # @impacted-by lib/barkpark/content/lifecycle.ex
  # @impacted-by lib/barkpark/content/session_publish.ex
  # @impacted-by lib/barkpark/content/papers/block_ops/log_merge.ex
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Auth, Content, Repo, TenancyFixtures}
  alias Barkpark.Content.{Document, Writer}

  @ingest_token "barkpark-test-ingest-token"
  @dataset "production"
  @path "/v1/plugins/bulldocs/sessions"

  setup do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    admin = "session-publish-conflict-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(admin, "w", @dataset, ~w(read write publish admin), ws.id)
    {:ok, admin: admin, scope: [workspace_id: ws.id, project_id: project.id]}
  end

  defp send_json(token, path, body) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("content-type", "application/json")
    |> post(path, Jason.encode!(body))
  end

  defp ingest!(path, body), do: @ingest_token |> send_json(path, body) |> json_response(200)

  defp para(id),
    do: %{
      "id" => id,
      "type" => "paragraph",
      "content" => [%{"type" => "text", "value" => "Prose #{id}."}]
    }

  defp checkpoint!(slug, blocks) do
    attrs = %{"slug" => slug, "title" => "S", "status" => "open", "blocks" => blocks}
    ingest!(@path, attrs)
  end

  defp log!(slug, note),
    do: ingest!("#{@path}/#{slug}/events", %{"kind" => "note", "note" => note})

  defp touch!(slug, id, attrs \\ %{}),
    do: ingest!("#{@path}/#{slug}/conversations", Map.put(attrs, "conversation", id))

  defp append!(slug, id),
    do: ingest!("#{@path}/#{slug}/ops", %{"op" => "append-block", "block" => para(id)})

  # A published session with the block "a", one event and one conversation.
  defp seed do
    slug = "session-publish-conflict-#{System.unique_integer([:positive])}"
    checkpoint!(slug, [para("a")])
    log!(slug, "before")
    touch!(slug, "conv-before")
    slug
  end

  # The same, with a draft that adds the block "b".
  defp seed_draft do
    slug = seed()
    append!(slug, "b")
    slug
  end

  defp mutate(op, admin),
    do: send_json(admin, "/v1/data/mutate/#{@dataset}", %{"mutations" => [op]})

  defp mutate!(op, admin) do
    resp = mutate(op, admin)
    assert resp.status == 200, resp.resp_body
  end

  # What `bp doc publish` sends: the review, then its confirmation.
  defp publish(slug, admin) do
    op = %{"id" => slug, "type" => "session"}
    review = send_json(admin, "/v1/data/publish-review/#{@dataset}", op)

    if review.status == 200 do
      approval = %{"confirm" => true, "review" => json_response(review, 200)["review"]}
      mutate(%{"publish" => Map.put(op, "publishApproval", approval)}, admin)
    else
      review
    end
  end

  defp publish!(slug, admin) do
    resp = publish(slug, admin)
    assert resp.status == 200, resp.resp_body
  end

  defp unpublish(slug), do: %{"unpublish" => %{"id" => slug, "type" => "session"}}

  defp row(id) do
    case Content.get_document(id, "session", @dataset) do
      {:ok, doc} -> doc
      {:error, :not_found} -> nil
    end
  end

  defp draft(slug), do: row("drafts." <> slug)
  defp ids(doc), do: Enum.map(doc.content["blocks"], & &1["id"])
  defp notes(doc), do: Enum.map(doc.content["events"], & &1["note"])
  defp conversations(doc), do: Enum.map(doc.content["conversations"], & &1["id"])

  # `bp doc patch session <slug> --unset 'events[N]'`: it writes the draft.
  defp remove_event!(slug, note, admin) do
    at = Enum.find_index(notes(draft(slug)), &(&1 == note))
    unset = %{"id" => slug, "type" => "session", "unset" => ["events[#{at}]"]}
    mutate!(%{"patch" => unset}, admin)
  end

  # A change no session route makes: write one log of a row directly.
  defp rewrite!(doc, field, fun) do
    content = Map.update!(doc.content, field, fun)

    doc
    |> Document.changeset(%{"content" => content, "rev" => Writer.generate_rev()})
    |> Repo.update!()
  end

  # The refusal carries its own code and names the draft, and no row has moved.
  defp assert_conflict(slug, reason, request) do
    before = {draft(slug), row(slug)}
    error = request.() |> json_response(409) |> Map.fetch!("error")
    assert error["code"] == "session_conflict"
    assert error["message"] =~ "nothing was written"
    assert error["message"] =~ "The draft is kept"

    assert error["details"] == %{"id" => slug, "draft" => "drafts." <> slug, "reason" => reason}
    assert {draft(slug), row(slug)} == before
    error
  end

  defp change!(:checkpoint, slug), do: checkpoint!(slug, [para("a"), para("x")])

  defp change!(:removed_event, slug),
    do: rewrite!(draft(slug), "events", &Enum.drop(&1, -1))

  defp change!(:moved_conversation, slug),
    do: touch!(slug, "conv-before", %{"cwd" => "/work/other"})

  describe "a publish that cannot combine the two" do
    for {change, reason} <- [
          checkpoint: "text",
          removed_event: "log",
          moved_conversation: "log"
        ] do
      @tag change: change, reason: reason
      test "is refused and keeps the draft (#{change})", ctx do
        slug = seed_draft()
        change!(ctx.change, slug)
        assert_conflict(slug, ctx.reason, fn -> publish(slug, ctx.admin) end)

        # The server's own publish, which asks for no review.
        assert {:error, {:session_conflict, %{id: ^slug}}} =
                 Content.publish_document(slug, "session", @dataset, ctx.scope)

        assert ids(draft(slug)) == ~w(a b)
      end
    end

    # The new checkpoint starts counting again, so it has the number the draft has.
    test "is refused when the published session was made after the draft", ctx do
      slug = "session-publish-conflict-#{System.unique_integer([:positive])}"
      checkpoint!(slug, [para("a")])
      mutate!(unpublish(slug), ctx.admin)
      checkpoint!(slug, [para("fresh")])
      assert row(slug).content["rev"] == draft(slug).content["rev"]

      assert_conflict(slug, "recreated", fn -> publish(slug, ctx.admin) end)
      assert ids(row(slug)) == ["fresh"]
    end
  end

  describe "the way on from a refusal" do
    test "the text of both sides and every entry can be kept", ctx do
      slug = seed_draft()
      checkpoint!(slug, [para("a"), para("x")])
      log!(slug, "after")
      logged = row(slug)

      hint = assert_conflict(slug, "text", fn -> publish(slug, ctx.admin) end)["hint"]
      assert hint =~ "bp session publish #{slug} --file <session.json>"
      assert hint =~ "`bp doc discard-draft session #{slug}`"
      assert hint =~ "`slug`, `blocks` and the other fields you want to keep, such as `title`, "
      assert hint =~ "`status`, `ended_at` and `transcript`"
      # What to save first is said before any command.
      assert [first, _steps] = String.split(hint, "`bp ", parts: 2)
      assert first =~ "Those that only the draft has are discarded with it"
      assert first =~ "save them somewhere else first"

      checkpoint!(slug, [para("a"), para("x"), para("b")])
      mutate!(%{"discardDraft" => %{"id" => slug, "type" => "session"}}, ctx.admin)

      assert ids(row(slug)) == ~w(a x b)
      assert row(slug).content["events"] == logged.content["events"]
      assert row(slug).content["conversations"] == logged.content["conversations"]
      refute draft(slug)
    end

    # The published session is newer than the draft. Each side has events of its own.
    test "every event of both is kept when the published session is newer", ctx do
      slug = seed()
      mutate!(unpublish(slug), ctx.admin)
      checkpoint!(slug, [para("fresh")])
      log!(slug, "after")
      touch!(slug, "conv-before")
      touch!(slug, "conv-after")
      events = draft(slug).content["events"] ++ row(slug).content["events"]
      assert Enum.map(events, & &1["note"]) == ~w(before after)

      hint = assert_conflict(slug, "recreated", fn -> publish(slug, ctx.admin) end)["hint"]
      assert hint =~ "Keep the draft, do not discard it"
      assert hint =~ "nobody may run `bp session publish`"
      # What to pause is said before the steps.
      assert [warning, _steps] = String.split(hint, "1. ", parts: 2)
      assert warning =~ "the session cannot be read and takes no events, also not those sent when"
      assert warning =~ "log what is missing after step 4"
      assert warning =~ "save those you want from the published session in step 1, before step 2"
      assert hint =~ "`slug`, `blocks` and the other fields you want to keep, such as `title`, "
      assert hint =~ "`status`, `ended_at` and `transcript`"
      assert hint =~ "2. Run `bp doc unpublish session #{slug}`"
      assert hint =~ "4. Run `bp doc publish session #{slug}`"
      assert hint =~ "5. Run `bp session publish #{slug} --file <session.json>`"

      mutate!(unpublish(slug), ctx.admin)
      publish!(slug, ctx.admin)
      checkpoint!(slug, [para("a"), para("fresh")])

      assert row(slug).content["events"] == events
      assert conversations(row(slug)) == ~w(conv-before conv-after)
      assert ids(row(slug)) == ~w(a fresh)
      refute draft(slug)
    end

    # Restoring a version writes the draft, whichever row the version was of. Here
    # the author then takes one event out of the draft.
    test "an event the author took out can be kept out, and only that one", ctx do
      slug = seed()
      mutate!(unpublish(slug), ctx.admin)
      checkpoint!(slug, [para("fresh")])
      log!(slug, "kept")
      log!(slug, "remove me")
      checkpoint!(slug, [para("fresh"), para("more")])

      version =
        slug
        |> Content.list_revisions("session", @dataset, ctx.scope)
        |> Enum.find(fn version ->
          Enum.any?(version.content["events"] || [], &(&1["note"] == "remove me"))
        end)

      assert {:ok, _} = Content.restore_revision(version.id, "session", @dataset, ctx.scope)
      log!("drafts." <> slug, "draft only")
      remove_event!(slug, "remove me", ctx.admin)
      log!(slug, "after")

      assert [kept, draft_only] = draft(slug).content["events"]
      assert [^kept, %{"note" => "remove me"}, later] = row(slug).content["events"]

      hint = assert_conflict(slug, "recreated", fn -> publish(slug, ctx.admin) end)["hint"]
      # Said before the step that does it.
      assert [warning, _steps] = String.split(hint, "1. ", parts: 2)
      assert warning =~ "an entry you took out of the draft is there again"
      assert warning =~ "take it out again"
      assert warning =~ "before you publish"
      assert hint =~ "--unset 'events[N]'"

      mutate!(unpublish(slug), ctx.admin)
      refute row(slug)
      assert notes(draft(slug)) == ["kept", "remove me", "draft only", "after"]

      remove_event!(slug, "remove me", ctx.admin)
      publish!(slug, ctx.admin)
      assert row(slug).content["events"] == [kept, draft_only, later]
      refute draft(slug)
    end

    # A running session reports its conversation again after every checkpoint.
    for {latest, cwd} <- [published: "/work/b", draft: "/work/c"] do
      @tag latest: latest, cwd: cwd
      test "a conversation both sides have is there once (latest: #{latest})", ctx do
        slug = seed()
        touch!(slug, "conv-before", %{"cwd" => "/work/a", "harness" => "h"})
        mutate!(unpublish(slug), ctx.admin)
        checkpoint!(slug, [para("a")])
        touch!(slug, "conv-before", %{"cwd" => "/work/b"})
        touch!(slug, "conv-new")

        if ctx.latest == :draft,
          do: touch!("drafts." <> slug, "conv-before", %{"cwd" => "/work/c"})

        assert [ours] = draft(slug).content["conversations"]
        assert [theirs, new] = row(slug).content["conversations"]
        assert ours["first_seen"] < theirs["first_seen"]
        assert_conflict(slug, "recreated", fn -> publish(slug, ctx.admin) end)

        mutate!(unpublish(slug), ctx.admin)
        publish!(slug, ctx.admin)

        assert [conversation, ^new] = row(slug).content["conversations"]

        assert conversation == %{
                 "id" => "conv-before",
                 "harness" => "h",
                 "cwd" => ctx.cwd,
                 "first_seen" => ours["first_seen"],
                 "last_active" => max(ours["last_active"], theirs["last_active"])
               }
      end
    end

    # `bp doc unpublish`, `bp doc patch --unset 'events[N]'`, `bp doc publish`.
    for start <- [:no_draft, :draft, :refused] do
      @tag start: start
      test "the author can take one event out, and only that one (#{start})", ctx do
        slug = if ctx.start == :no_draft, do: seed(), else: seed_draft()
        log!(slug, "remove me")
        log!(slug, "after")
        touch!(slug, "conv-after")
        logged = row(slug)

        if ctx.start == :refused do
          rewrite!(draft(slug), "events", fn _ -> [] end)
          hint = assert_conflict(slug, "log", fn -> publish(slug, ctx.admin) end)["hint"]
          assert hint =~ "bp doc unpublish session #{slug}"
          assert hint =~ "bp doc patch session #{slug} --unset 'events[N]'"
          assert hint =~ "bp doc publish session #{slug}"
          # What to know first is said before the steps.
          assert [first, _steps] = String.split(hint, "To keep the text of both", parts: 2)
          assert first =~ "save them somewhere else first"
          assert first =~ "the session cannot be read and takes no events"
          assert first =~ "log what is missing afterwards"
          assert first =~ "Older versions still show"
          assert first =~ "must be replaced"
          assert first =~ "nobody may run `bp session publish`"

          checkpoint!(slug, [para("a"), para("b")])
          mutate!(%{"discardDraft" => %{"id" => slug, "type" => "session"}}, ctx.admin)
        end

        mutate!(unpublish(slug), ctx.admin)
        refute row(slug)
        assert notes(draft(slug)) == ["before", "remove me", "after"]

        at = Enum.find_index(notes(draft(slug)), &(&1 == "remove me"))
        unset = %{"id" => slug, "type" => "session", "unset" => ["events[#{at}]"]}
        mutate!(%{"patch" => unset}, ctx.admin)
        publish!(slug, ctx.admin)

        published = row(slug)
        kept = Enum.reject(logged.content["events"], &(&1["note"] == "remove me"))
        assert published.content["events"] == kept
        assert published.content["conversations"] == logged.content["conversations"]
        assert ids(published) == if(ctx.start == :no_draft, do: ["a"], else: ~w(a b))
        refute draft(slug)
      end
    end
  end

  describe "an unpublish while a draft stands" do
    test "takes the published session's entries into the draft", ctx do
      slug = seed_draft()
      log!("drafts." <> slug, "draft only")
      log!(slug, "after")
      touch!(slug, "conv-after")
      touch!(slug, "conv-before")
      logged = row(slug)

      mutate!(unpublish(slug), ctx.admin)

      refute row(slug)
      assert ids(draft(slug)) == ~w(a b)
      assert notes(draft(slug)) == ["before", "draft only", "after"]
      assert draft(slug).content["conversations"] == logged.content["conversations"]
    end

    test "leaves the draft as it was when the published session has nothing new", ctx do
      slug = seed_draft()
      before = draft(slug)
      mutate!(unpublish(slug), ctx.admin)

      refute row(slug)
      assert {draft(slug).rev, draft(slug).content} == {before.rev, before.content}
    end

    test "is refused when the entries cannot be combined", ctx do
      slug = seed_draft()
      change!(:removed_event, slug)
      log!(slug, "after")
      assert_conflict(slug, "log", fn -> mutate(unpublish(slug), ctx.admin) end)
      assert notes(row(slug)) == ~w(before after)
    end
  end

  # A direct publish builds its document from the request. With a draft standing
  # the built document takes over that row's times; without one it has none.
  for standing <- [:no_draft, :draft] do
    @tag standing: standing
    test "createOrReplace with publish (#{standing})", ctx do
      slug = if ctx.standing == :draft, do: seed_draft(), else: seed()
      log!(slug, "after")
      touch!(slug, "conv-after")
      logged = row(slug)

      attrs = %{
        "_id" => slug,
        "_type" => "session",
        "title" => "S",
        "blocks" => [para("new")],
        "events" => []
      }

      ops = [%{"createOrReplace" => attrs, "publish" => true}]
      assert {:ok, _} = Content.apply_mutations(ops, @dataset, ctx.scope)

      assert ids(row(slug)) == ["new"]
      assert row(slug).content["events"] == logged.content["events"]
      assert row(slug).content["conversations"] == logged.content["conversations"]
      refute draft(slug)
    end
  end
end
