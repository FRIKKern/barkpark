defmodule BarkparkWeb.ListenPaperReplayTest do
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.Content
  alias Barkpark.Content.{Broadcast, CallerContext, MutationEvent}
  alias Barkpark.Repo
  alias BarkparkWeb.ListenController

  @dataset "paper-replay"
  @reader %CallerContext{principal_type: :api_token, token_id: "tok-r"}
  @admin %CallerContext{principal_type: :api_token, is_admin: true}
  @stale "Removed heading"
  @heading %{"id" => "h", "type" => "heading", "level" => 1, "text" => "Public heading"}

  defp delete_paper(content) do
    {:ok, doc} =
      Content.create_document(
        "paper",
        %{"doc_id" => "drafts.notes", "title" => "Notes"},
        @dataset
      )

    # Model an old row whose title column survived a heading removal.
    doc = Repo.update!(Ecto.Changeset.change(doc, title: @stale, content: content))
    topic = Broadcast.doc_topic("notes", "paper", doc.workspace_id, @dataset)
    :ok = Phoenix.PubSub.subscribe(Barkpark.PubSub, topic)
    assert {:ok, _} = Content.delete_document(doc.doc_id, "paper", @dataset)
    assert_receive {:doc_updated, %{mutation: "delete"} = msg}
    {replay(msg.event_id), msg}
  end

  defp replay(id) do
    event = Enum.find(ListenController.replay_since(@dataset, id - 1), &(&1.id == id))
    assert event.document["title"] == @stale
    assert ListenController.redacted_result(event, @dataset, @admin, []) == event.document
    ListenController.redacted_result(event, @dataset, @reader, [])
  end

  test "a deleted Paper uses its own content title even when the column masked it" do
    {result, msg} = delete_paper(%{"title" => "Written title", "blocks" => [@heading]})
    assert result["title"] == "Written title"
    refute Map.has_key?(result, "paper_content_title")
    assert ListenController.live_result(msg, @dataset, @reader, []) == result
  end

  test "a stale column alone cannot override the surviving heading" do
    preview = %{"title" => @stale, "image" => %{"alt" => @stale, "url" => "/cover.jpg"}}
    {result, msg} = delete_paper(%{"blocks" => [@heading], "preview" => preview})
    assert result["preview"] == %{"image" => %{"url" => "/cover.jpg"}}
    assert result["title"] == "Public heading"
    assert ListenController.live_result(msg, @dataset, @reader, []) == result
  end

  test "a private title stays absent even with a visible heading" do
    private_field("title", "string")
    {result, _} = delete_paper(%{"title" => "Private title", "blocks" => [@heading]})
    assert result["blocks"] == [@heading]
    refute Map.has_key?(result, "title")
    refute Jason.encode!(result) =~ "Private title"
  end

  test "private blocks cannot supply a replacement heading" do
    private_field("blocks", "array")
    {result, _} = delete_paper(%{"blocks" => [@heading]})
    assert result["title"] == "notes"
    refute Map.has_key?(result, "blocks")
    assert result["_id"] == "drafts.notes"
  end

  defp private_field(name, type) do
    assert {:ok, _} =
             Content.upsert_schema(
               %{
                 "name" => "paper",
                 "title" => "Paper",
                 "visibility" => "public",
                 "fields" => [%{"name" => name, "type" => type, "private" => true}]
               },
               @dataset
             )
  end

  test "an earlier event replayed after deletion ignores title evidence inside user data" do
    event =
      legacy_event("update", %{
        "blocks" => [@heading],
        "paper_content_title" => "Untrusted"
      })

    assert replay(event.id)["title"] == "Public heading"
  end

  test "a snapshot map without title provenance uses the visible heading" do
    snapshot = %{
      type: "paper",
      doc_id: "drafts.legacy",
      dataset: @dataset,
      content: %{"title" => @stale, "blocks" => [@heading]}
    }

    assert Content.Envelope.redact_snapshot(snapshot, nil, @reader)["title"] == "Public heading"
  end

  test "an old flattened snapshot without a heading falls back to the published slug" do
    event =
      legacy_event("delete", %{
        "preview" => %{"title" => @stale, "image" => %{"alt" => "Cover art"}}
      })

    result = replay(event.id)
    assert result["title"] == "legacy"
    assert result["preview"] == %{"image" => %{"alt" => "Cover art"}}
  end

  test "a flattened preview drops image fallbacks copied from either stale title" do
    for alt <- [@stale, "Old preview"] do
      preview = %{"title" => "Old preview", "image" => %{"alt" => alt, "url" => "/cover.jpg"}}
      event = legacy_event("delete", %{"preview" => preview})
      assert replay(event.id)["preview"] == %{"image" => %{"url" => "/cover.jpg"}}
    end
  end

  test "a private preview stays absent from a flattened snapshot" do
    private_field("preview", "object")
    event = legacy_event("delete", %{"preview" => %{"image" => %{"alt" => "Private art"}}})
    refute Map.has_key?(replay(event.id), "preview")
  end

  defp legacy_event(mutation, fields) do
    document = %{"_id" => "drafts.legacy", "_type" => "paper", "title" => @stale}

    Repo.insert!(%MutationEvent{
      doc_id: "drafts.legacy",
      type: "paper",
      dataset: @dataset,
      mutation: mutation,
      rev: "old",
      document: Map.merge(document, fields),
      inserted_at: DateTime.utc_now()
    })
  end
end
