defmodule BarkparkWeb.Studio.StudioNewTagPublishesByNameTest do
  @moduledoc """
  task-655768f4fa3c9fed — a tag made with Studio's "+" must be usable.

  The publish wall registers a tag by its DOCUMENT ID (`TagRegistry`), while
  Studio births every document with a generated id (`tag-<16 hex>`). Found
  dogfooding: New tag, title it "editorial", Publish — then every document
  weighted with `editorial` was refused `unknown_tag`. The first publish of a
  generated-id tag now publishes it under the name its title gives.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Content
  alias Barkpark.Content.TagRegistry

  @dataset "production"

  setup do
    TagRegistry.register!(@dataset)
    :ok
  end

  defp new_tag(conn, title) do
    {:ok, view, _html} =
      live(with_default_workspace_admin(conn, @dataset), scoped_studio("/d/#{@dataset}/studio"))

    render_click(view, "new-document", %{"type" => "tag"})

    draft =
      "tag"
      |> Content.list_documents(@dataset, perspective: :raw)
      |> Enum.find(&(Content.draft?(&1.doc_id) and &1.doc_id =~ ~r/^drafts\.tag-[0-9a-f]{16}$/))

    assert draft, "Studio's new-document should birth a drafts.tag-<hex> row"
    pub_id = Content.published_id(draft.doc_id)

    {:ok, view, _html} =
      live(
        with_default_workspace_admin(conn, @dataset),
        scoped_studio("/d/#{@dataset}/studio/tag/#{pub_id}")
      )

    BarkparkWeb.EditorPost.change(view, %{"doc" => %{"title" => title}})
    {view, pub_id}
  end

  defp tag_rows(id) do
    for doc_id <- [id, Content.draft_id(id)],
        match?({:ok, _}, Content.get_document(doc_id, "tag", @dataset)),
        do: doc_id
  end

  test "publishing a new tag titled 'Editorial Process' registers editorial-process", %{
    conn: conn
  } do
    {view, generated} = new_tag(conn, "Editorial Process")

    BarkparkWeb.EditorPost.press(view, "publish")
    assert has_element?(view, "#publish-review", "editorial-process")
    html = BarkparkWeb.PublishReviewTestHelpers.confirm(view)
    assert html =~ "Published tag “editorial-process”"

    assert {:ok, tag} = Content.get_document("editorial-process", "tag", @dataset)
    assert tag.title == "Editorial Process"
    approval = Barkpark.Repo.get_by!(Content.PublishApproval, published_rev: tag.rev)
    assert approval.doc_id == "editorial-process"
    assert tag_rows(generated) == []

    weighted = %Barkpark.Content.Document{
      doc_id: "drafts.n1",
      type: "note",
      content: %{
        "tags" => [%{"tag" => "editorial-process", "strength" => 80, "rationale" => "x"}]
      }
    }

    assert :ok = TagRegistry.validate_publish(weighted, @dataset, [])
  end

  test "a refused publish under the tag name keeps the original draft for retry", %{conn: conn} do
    {view, generated} = new_tag(conn, "Retry Tag")
    generated_draft = Content.draft_id(generated)
    assert {:ok, original} = Content.get_document(generated_draft, "tag", @dataset)

    html =
      Barkpark.RefusePublish.run(fn -> BarkparkWeb.PublishReviewTestHelpers.publish(view) end)

    assert html =~ "test publish refusal"
    assert tag_rows("retry-tag") == []
    assert Content.list_revisions("retry-tag", "tag", @dataset) == []
    assert {:ok, ^original} = Content.get_document(generated_draft, "tag", @dataset)

    html = BarkparkWeb.PublishReviewTestHelpers.publish(view)
    assert html =~ "Published tag “retry-tag”"
    assert tag_rows("retry-tag") == ["retry-tag"]
    assert tag_rows(generated) == []
  end

  test "an Untitled tag is refused with a sentence naming the fix, and nothing is published",
       %{conn: conn} do
    {view, generated} = new_tag(conn, "Untitled")

    html = BarkparkWeb.PublishReviewTestHelpers.publish(view)
    assert html =~ "Name the tag before publishing"
    assert tag_rows(generated) == [Content.draft_id(generated)]
    assert {:error, _} = Content.get_document(generated, "tag", @dataset)
  end

  test "a name another tag already holds is refused and names that tag", %{conn: conn} do
    {:ok, _} =
      Content.create_document("tag", %{"doc_id" => "editorial", "title" => "editorial"}, @dataset)

    {:ok, _} = Content.publish_document("editorial", "tag", @dataset)

    {view, generated} = new_tag(conn, "Editorial")

    html = BarkparkWeb.PublishReviewTestHelpers.publish(view)
    assert html =~ "A tag named “editorial” already exists"
    assert tag_rows(generated) == [Content.draft_id(generated)]
  end

  test "an exhausted insert conflict reports a taken tag name and keeps the draft", %{conn: conn} do
    {view, generated} = new_tag(conn, "Conflicting Tag")
    draft_id = Content.draft_id(generated)
    assert {:ok, original} = Content.get_document(draft_id, "tag", @dataset)
    Barkpark.PublishConflict.inject!("conflicting-tag")

    html = BarkparkWeb.PublishReviewTestHelpers.publish(view)

    assert html =~ "A tag named “conflicting-tag” already exists"
    assert {:ok, ^original} = Content.get_document(draft_id, "tag", @dataset)
    assert tag_rows("conflicting-tag") == []
  end

  test "a named tag draft created after the name check survives the refused publish", %{
    conn: conn
  } do
    {view, generated} = new_tag(conn, "Racing Tag")
    draft_id = Content.draft_id("racing-tag")
    handler_id = {__MODULE__, make_ref()}

    :ok =
      :telemetry.attach(
        handler_id,
        [:barkpark, :repo, :query],
        &__MODULE__.seed_after_name_check/4,
        %{
          pid: view.pid,
          test: self(),
          handler_id: handler_id,
          draft_id: draft_id
        }
      )

    html =
      try do
        BarkparkWeb.PublishReviewTestHelpers.publish(view)
      after
        :telemetry.detach(handler_id)
      end

    assert_received {:seeded_draft, original}
    assert html =~ "A tag named “racing-tag” already exists"
    assert {:ok, ^original} = Content.get_document(draft_id, "tag", @dataset)
    assert tag_rows("racing-tag") == [draft_id]
    assert tag_rows(generated) == [Content.draft_id(generated)]
  end

  @doc false
  def seed_after_name_check(
        _event,
        _measurements,
        %{source: "documents", params: [draft_id, "tag" | _], result: {:ok, %{num_rows: 0}}},
        %{pid: pid, test: test, handler_id: handler_id, draft_id: draft_id}
      )
      when pid == self() do
    :ok = :telemetry.detach(handler_id)

    {:ok, _} =
      Content.create_document("tag", %{"doc_id" => draft_id, "title" => "Pending tag"}, @dataset)

    {:ok, original} = Content.get_document(draft_id, "tag", @dataset)
    send(test, {:seeded_draft, original})
  end

  def seed_after_name_check(_event, _measurements, _metadata, _config), do: :ok
end
