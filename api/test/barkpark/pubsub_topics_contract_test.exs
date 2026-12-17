defmodule Barkpark.PubSubTopicsContractTest do
  use Barkpark.DataCase, async: false

  alias Barkpark.Content.{Broadcast, Document}
  alias Phoenix.PubSub

  test "api/CLAUDE.md names the per-document topic and one exclusive list route per scope" do
    guide = File.read!(Path.expand("../../CLAUDE.md", __DIR__))
    [_, topics] = String.split(guide, "## PubSub topics\n", parts: 2)
    section = hd(String.split(topics, "\n## ", parts: 2))

    refute section =~ ~r/\b(additive|as\s+well|both|also|in\s+addition)\b/i
    assert section =~ ~r/\b(exactly\s+one|only\s+one|a\s+single)\s+list\s+topic\b/i

    dataset = ~S(#{dataset})
    global = Broadcast.global_list_topic(dataset)
    workspace = Broadcast.workspace_list_topic(dataset, ~S(#{workspace_id}))

    document =
      Broadcast.doc_topic(
        ~S(#{published_id}),
        ~S(#{type}),
        ~S(#{normalized_workspace_id}),
        dataset
      )

    assert section =~ "`#{document}`"

    assert list_topics(section, ~r/workspace_id\s*==\s*nil/) == [global]
    assert list_topics(section, ~r/workspace[- ]owned/i) == [workspace]
  end

  defp list_topics(section, scope) do
    for entry <- String.split(section, ~r/\n(?:[-*] |\n)/),
        entry =~ scope,
        [_, topic] <- Regex.scan(~r/`"?(documents:[^"`]+)"?`/, entry),
        do: topic
  end

  test "each list receives only its own changes while each document receives its update" do
    dataset = "pubsub-topics-contract"
    workspace_id = Barkpark.Tenancy.get_default_workspace().id
    shared = %Document{dataset: dataset, type: "post", doc_id: "shared", workspace_id: nil}
    owned = %{shared | doc_id: "owned", workspace_id: workspace_id}

    for doc <- [shared, owned] do
      topic = Broadcast.doc_topic(doc.doc_id, doc.type, doc.workspace_id, dataset)
      :ok = PubSub.subscribe(Barkpark.PubSub, topic)
    end

    # Subscribe to one list at a time. The frames themselves carry no topic name.
    for {topic, expected} <- [
          {Broadcast.global_list_topic(dataset), shared.doc_id},
          {Broadcast.workspace_list_topic(dataset, workspace_id), owned.doc_id}
        ] do
      :ok = PubSub.subscribe(Barkpark.PubSub, topic)
      :ok = Broadcast.broadcast_document_mutation(shared, "update")
      :ok = Broadcast.broadcast_document_mutation(owned, "update")

      assert_received {:document_changed, %{doc_id: ^expected}}
      refute_received {:document_changed, _}
      assert_received {:doc_updated, %{doc_id: "shared"}}
      assert_received {:doc_updated, %{doc_id: "owned"}}
      refute_received {:doc_updated, _}
      :ok = PubSub.unsubscribe(Barkpark.PubSub, topic)
    end
  end
end
