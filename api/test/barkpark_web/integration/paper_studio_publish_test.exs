defmodule BarkparkWeb.Integration.PaperStudioPublishTest do
  @moduledoc """
  A ferry operator revises an existing timetable. The author writes through
  HTTP, a second person approves in Studio and a member reads the new Paper.

  ConnTest and LiveViewTest drive the endpoint in one SQL sandbox. This does
  not exercise browser JavaScript, network transport, concurrent transactions,
  scheduled jobs or token expiry. See docs/contracts/publish-approval.md.
  """
  # @impacted-by lib/barkpark_web/controllers/mutate_controller.ex
  # @impacted-by lib/barkpark/content/publish_approval.ex
  # @impacted-by lib/barkpark/content/lifecycle.ex
  # @impacted-by lib/barkpark/content/reader_writes.ex
  # @impacted-by lib/barkpark_web/live/studio/publish_review.ex
  # @impacted-by lib/barkpark_web/live/studio/studio_live/shared/paper.ex
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, LabelFixtures, Repo, TenancyFixtures}
  alias Barkpark.Content.{Document, PublishApproval, Revision, ScheduledPublish}
  alias BarkparkWeb.{EditorPost, PublishReviewTestHelpers}

  @dataset "production"
  @slug "harbour-ferry"
  @target %{"id" => @slug, "type" => "paper"}
  @required {428, "publish_approval_required"}
  @stale {409, "publish_review_stale"}
  @old "The first ferry leaves at 07:30."
  @new "The first ferry leaves at 07:15."
  @interim "The first ferry leaves at 06:45."

  setup do
    ws = TenancyFixtures.create_workspace!()
    project = TenancyFixtures.create_project!(ws)
    scope = [workspace_id: ws.id, project_id: project.id]

    schema =
      Application.app_dir(:barkpark, "priv/plugins/bulldocs/schemas/paper.json")
      |> File.read!()
      |> Jason.decode!()

    for dataset <- [@dataset, "staging"] do
      {:ok, _} = Content.upsert_schema(schema, dataset, scope)
      LabelFixtures.register_tags!(dataset, ["ferry", "timetable"])
    end

    %{
      refusals: [],
      root: "/w/#{ws.slug}/p/#{project.slug}",
      scope: scope,
      author: actor(ws, ~w(read write)),
      publisher: actor(ws, ~w(read write publish)),
      other: actor(ws, ~w(read write publish)),
      reader: actor(ws, ~w(read)),
      outsider: actor(TenancyFixtures.create_workspace!(), ~w(read))
    }
  end

  test "only the revision shown and confirmed in Studio replaces the public timetable", ctx do
    steps = [
      &publish_original/1,
      &create_draft/1,
      &edit_blocks/1,
      &review_in_studio/1,
      &reject_missing_or_foreign_approval/1,
      &reject_stale_review/1,
      &review_in_studio/1,
      &confirm_and_check_receipt/1,
      &read_as_member/1,
      &refuse_non_member/1
    ]

    {count, final} =
      Enum.reduce(steps, {0, ctx}, fn step, {n, state} -> {n + 1, step.(state)} end)

    assert count == 10
    assert length(final.refusals) == 10

    assert final.refusals == [
             :wrong_dataset,
             :missing_approval,
             :reader_review,
             :unconfirmed_review,
             :other_publisher,
             :edited_after_review,
             :stale_studio_dialog,
             :delayed_confirmation,
             :restored_after_review,
             :non_member
           ]
  end

  # A first-publication preview binds the values before a row ID exists.
  # Two stored drafts would differ in ID and revision as well as scope.
  defp publish_original(ctx) do
    paper = %{
      "_id" => @slug,
      "_type" => "paper",
      "title" => "Harbour ferry timetable",
      "description" => "Morning departures from the harbour to the island.",
      "tags" => LabelFixtures.named_weighted_labels(["ferry", "timetable"])["tags"],
      "blocks" => blocks(@old),
      "event_type" => nil
    }

    batch = fn dataset ->
      approved =
        PublishReviewTestHelpers.approve(
          http(ctx.publisher),
          "#{ctx.root}/v1/data/mutate/#{dataset}",
          @target,
          paper
        )

      mutate(ctx, ctx.publisher, [%{"create" => paper}, %{"publish" => approved}])
    end

    ctx =
      assert_refusal(ctx, :wrong_dataset, fn ->
        assert json_response(batch.("staging"), 409)["error"]["code"] == "publish_review_stale"
      end)

    assert fetch(ctx, @slug) == {:error, :not_found}
    assert fetch(ctx, "drafts." <> @slug) == {:error, :not_found}
    assert json_response(batch.(@dataset), 200)
    {:ok, base} = fetch(ctx, @slug)
    assert base.content["blocks"] == blocks(@old)
    assert Map.fetch(base.content, "event_type") == {:ok, nil}
    Map.merge(ctx, %{paper: paper, base: base})
  end

  defp create_draft(ctx) do
    assert json_response(mutate(ctx, ctx.author, [%{"create" => ctx.paper}]), 200)
    draft = draft!(ctx)
    assert draft.content["blocks"] == blocks(@old)
    assert Map.fetch(draft.content, "event_type") == {:ok, nil}
    assert fetch(ctx, @slug) == {:ok, ctx.base}
    assert paper_rows(Revision) != []
    Map.put(ctx, :draft, draft)
  end

  defp edit_blocks(ctx) do
    draft = edit(ctx, @new)
    refute draft.rev == ctx.draft.rev
    refute Map.has_key?(draft.content, "event_type")
    body = reader_text(ctx)
    assert body =~ @old
    refute body =~ @new
    %{ctx | draft: draft}
  end

  defp reject_missing_or_foreign_approval(ctx) do
    approved = approval(ctx.review)
    unconfirmed = put_in(approved, ["publishApproval", "confirm"], false)

    ctx
    |> refuse_publish(:missing_approval, ctx.publisher, @target, @required)
    |> assert_refusal(:reader_review, fn ->
      response = post(http(ctx.reader), "#{ctx.root}/v1/data/publish-review/#{@dataset}", @target)
      assert json_response(response, 403)["error"]["reason"] == "reader_write_not_permitted"
    end)
    |> refuse_publish(:unconfirmed_review, ctx.publisher, unconfirmed, @required)
    |> refuse_publish(:other_publisher, ctx.other, approved, @stale)
    |> Map.put(:approved, approved)
  end

  # As in the scheduled revision contract, omit ifRevisionID. Restoring the
  # prose is another Paper write, so even the stream counter advances.
  defp reject_stale_review(ctx) do
    edited = edit(ctx, @interim)

    changed =
      %{ctx | draft: edited}
      |> refuse_publish(:edited_after_review, ctx.publisher, ctx.approved, @stale)
      |> assert_refusal(:stale_studio_dialog, fn ->
        PublishReviewTestHelpers.confirm(ctx.view)
        assert has_element?(ctx.view, ~s(#publish-review [data-draft-revision="#{edited.rev}"]))
      end)
      |> assert_refusal(:delayed_confirmation, fn ->
        # A second click from the old dialog must not approve the replacement review.
        EditorPost.press(ctx.view, "paper-publish", %{"confirm_review" => ctx.nonce})
        refute has_element?(ctx.view, "#publish-review")
      end)

    restored = edit(changed, @new)
    assert Map.delete(restored.content, "rev") == Map.delete(ctx.draft.content, "rev")
    assert restored.content["rev"] > edited.content["rev"]
    refute restored.rev in [ctx.draft.rev, edited.rev]

    refuse_publish(
      %{changed | draft: restored},
      :restored_after_review,
      ctx.publisher,
      ctx.approved,
      @stale
    )
  end

  defp review_in_studio(ctx) do
    review = review(ctx)
    session = Plug.Test.init_test_session(scoped_conn(), %{"api_token" => ctx.publisher.raw})
    {:ok, view, _} = live(session, "#{ctx.root}/d/#{@dataset}/studio/paper/#{@slug}")
    EditorPost.press_on(view, element(view, ~s(button[data-test-id="paper-publish"])))
    assert has_element?(view, "#publish-review #approve-publication")
    dialog = view |> element("#publish-review") |> render() |> LazyHTML.from_fragment()

    [nonce] =
      LazyHTML.attribute(
        LazyHTML.query(dialog, "#approve-publication"),
        "phx-value-confirm_review"
      )

    article = LazyHTML.query(dialog, "article")
    assert LazyHTML.attribute(article, "data-publish-document") == [@slug]
    assert LazyHTML.attribute(article, "data-draft-revision") == [ctx.draft.rev]
    assert LazyHTML.attribute(article, "data-published-revision") == [ctx.base.rev]
    assert LazyHTML.attribute(article, "data-diff-digest") == [review["diffDigest"]]

    # Editing blocks also updates the derived body and its HTML cache.
    changed = ~w(blocks body body_html)
    result = review["result"]["content"]
    assert fields(dialog, "diff", "del") == Map.take(ctx.base.content, ["event_type" | changed])
    assert has_element?(view, ~s(#publish-review [data-field="event_type"] dd), "Removed")
    assert fields(dialog, "diff", "ins") == Map.take(result, ["rev" | changed])
    # A title written through the document API is recorded as the content
    # title too, and the dialog lists that key under its own name.
    {recorded, shown} = Map.pop!(result, "title")
    assert recorded == ctx.draft.title
    shown = Map.put(shown, "content.title", recorded)
    assert fields(dialog, "result", "dd") == Map.put(shown, "title", ctx.draft.title)

    assert_unchanged(ctx)
    Map.merge(ctx, %{view: view, review: review, nonce: nonce})
  end

  defp confirm_and_check_receipt(ctx) do
    PublishReviewTestHelpers.confirm(ctx.view)
    {:ok, published} = fetch(ctx, @slug)
    assert values(published) == ctx.review["result"]
    refute published.rev in [ctx.base.rev, ctx.draft.rev]
    assert fetch(ctx, ctx.draft.doc_id) == {:error, :not_found}

    audit = Repo.get_by!(PublishApproval, published_rev: published.rev)

    assert {audit.draft_id, audit.draft_rev, audit.base_rev} ==
             {ctx.draft.id, ctx.draft.rev, ctx.base.rev}

    assert {audit.actor_kind, audit.actor_id, audit.diff_digest} ==
             {"api_token", ctx.publisher.id, ctx.review["diffDigest"]}

    assert {audit.workspace_id, audit.project_id, audit.dataset, audit.type, audit.doc_id} ==
             {ctx.scope[:workspace_id], ctx.scope[:project_id], @dataset, "paper", @slug}

    ctx
  end

  defp read_as_member(ctx) do
    body = reader_text(ctx)
    assert body =~ @new
    refute body =~ @old
    refute body =~ @interim
    ctx
  end

  defp refuse_non_member(ctx) do
    assert_refusal(ctx, :non_member, fn ->
      response = get(http(ctx.outsider), "#{ctx.root}/papers/#{@slug}")
      assert response.status == 403
      refute response.resp_body =~ @new
      refute response.resp_body =~ ctx.paper["title"]
    end)
  end

  defp actor(ws, permissions) do
    raw = Ecto.UUID.generate()
    {:ok, token} = Auth.create_token(raw, "Ferry desk", @dataset, permissions, ws.id)
    %{raw: raw, id: token.id}
  end

  defp http(actor), do: scoped_conn() |> put_req_header("authorization", "Bearer " <> actor.raw)

  defp mutate(ctx, actor, operations) do
    http(actor)
    |> put_req_header("content-type", "application/json")
    |> post("#{ctx.root}/v1/data/mutate/#{@dataset}", Jason.encode!(%{"mutations" => operations}))
  end

  defp blocks(text) do
    [
      %{
        "id" => "route",
        "type" => "heading",
        "level" => 2,
        "content" => [%{"type" => "text", "value" => "Island route"}]
      },
      %{
        "id" => "departure",
        "type" => "paragraph",
        "content" => [%{"type" => "text", "value" => text}]
      }
    ]
  end

  defp edit(ctx, text) do
    patch = Map.merge(@target, %{"set" => %{"blocks" => blocks(text)}, "unset" => ["event_type"]})
    assert json_response(mutate(ctx, ctx.author, [%{"patch" => patch}]), 200)
    draft = draft!(ctx)
    assert draft.content["blocks"] == blocks(text)
    draft
  end

  defp review(ctx) do
    review =
      http(ctx.publisher)
      |> post("#{ctx.root}/v1/data/publish-review/#{@dataset}", @target)
      |> json_response(200)

    assert is_binary(review["diffDigest"]) and review["diffDigest"] != ""
    assert review["before"] == values(ctx.base)
    # Republishing stamps the strongest label and advances the Paper stream.
    expected = ctx.draft.content |> Map.put("main_tag", "ferry") |> Map.update!("rev", &(&1 + 1))
    assert review["result"] == %{"title" => ctx.draft.title, "content" => expected}
    assert review["draftRevision"] == ctx.draft.rev
    assert review["publishedRevision"] == ctx.base.rev
    review
  end

  defp approval(review),
    do: Map.put(@target, "publishApproval", %{"confirm" => true, "review" => review["review"]})

  defp refuse_publish(ctx, name, actor, op, {status, code}) do
    assert_refusal(ctx, name, fn ->
      response = mutate(ctx, actor, [%{"publish" => op}])
      assert json_response(response, status)["error"]["code"] == code
      assert_unchanged(ctx)
    end)
  end

  defp assert_refusal(ctx, name, request) do
    before =
      for schema <- [Document, PublishApproval, ScheduledPublish, Revision],
          do: {schema, paper_rows(schema)}

    request.()

    for {schema, rows} <- before do
      current = paper_rows(schema)
      assert length(current) == length(rows), "#{name} changed the #{inspect(schema)} count"
      assert current === rows, "#{name} changed #{inspect(schema)} rows"
    end

    %{ctx | refusals: ctx.refusals ++ [name]}
  end

  # Check both draft and public history across datasets. A staging approval
  # submitted to production must leave neither side with a scheduled job.
  defp paper_rows(schema) do
    ids = [@slug, "drafts." <> @slug]
    Repo.all(from row in schema, where: row.doc_id in ^ids, order_by: row.id)
  end

  defp assert_unchanged(ctx) do
    assert draft!(ctx) == ctx.draft
    assert fetch(ctx, @slug) == {:ok, ctx.base}
    refute Repo.get_by(PublishApproval, draft_id: ctx.draft.id)
  end

  defp fetch(ctx, id), do: Content.get_document(id, "paper", @dataset, ctx.scope)

  defp draft!(ctx) do
    {:ok, draft} = fetch(ctx, "drafts." <> @slug)
    draft
  end

  defp values(row), do: %{"title" => row.title, "content" => row.content}

  defp reader_text(ctx) do
    http(ctx.reader)
    |> get("#{ctx.root}/papers/#{@slug}")
    |> html_response(200)
    |> LazyHTML.from_document()
    |> LazyHTML.query("#paper-body")
    |> LazyHTML.text()
  end

  defp fields(dialog, section, tag) do
    rows =
      for row <- LazyHTML.query(dialog, "[data-publish-#{section}] [data-field]"),
          node <- LazyHTML.query(row, tag) do
        [key] = LazyHTML.attribute(row, "data-field")
        {key, node |> LazyHTML.text() |> Jason.decode!()}
      end

    fields = Map.new(rows)
    assert length(rows) == map_size(fields)
    fields
  end
end
