defmodule Barkpark.Content.ListenResumeTest do
  use Barkpark.ConcurrencyCase, async: false

  alias Barkpark.{Content, TenancyFixtures}
  alias Barkpark.Content.{Broadcast, Document, EventLog, MutationEvent}

  test "resume from the highest id seen during 300 concurrent creates loses no commit", %{
    dataset: ds
  } do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]
    schema = %{"name" => "post", "title" => "Post", "fields" => []}
    {:ok, _} = Content.upsert_schema(schema, ds, scope)

    create = fn n ->
      {:ok, doc} =
        Content.create_document("post", %{"_id" => "p#{n}", "title" => "Post #{n}"}, ds, scope)

      doc.doc_id
    end

    create.(0)
    [anchor] = Enum.to_list(EventLog.replay_since(ds, 0, ws.id))

    # Keep the first insert invisible until the other 299 have committed.
    parent = self()

    first =
      Task.async(fn ->
        Repo.transaction(
          fn ->
            # Use the event writer directly so the outer transaction does not
            # hold the dataset provisioning lock across all the other creates.
            doc =
              Repo.insert!(%Document{
                doc_id: "drafts.p1",
                type: "post",
                dataset: ds,
                workspace_id: ws.id,
                project_id: project.id,
                rev: Ecto.UUID.generate(),
                title: "Post 1"
              })

            event = Broadcast.save_event(doc, "post", ds, "create", nil)
            id = event.doc_id
            send(parent, :inserted)

            receive do
              :commit -> id
            after
              30_000 -> Repo.rollback(:timeout)
            end
          end,
          timeout: 35_000
        )
      end)

    assert_receive :inserted, 10_000

    rest =
      2..300
      |> Task.async_stream(create, max_concurrency: 8, timeout: 30_000)
      |> Enum.map(fn {:ok, id} -> id end)

    assert Repo.aggregate(
             from(e in MutationEvent, where: e.dataset == ^ds and e.id > ^anchor.id),
             :count
           ) == 299

    page = EventLog.changes_page(ds, {0, anchor.id}, ws.id, limit: 301, events: true)
    assert Enum.all?(page.events, fn {event, _} -> event.id == anchor.id end)

    seen = EventLog.replay_since(ds, anchor.id, ws.id, batch: 37) |> Enum.to_list()
    cursor = Enum.max(Enum.map(seen, & &1.id), fn -> anchor.id end)

    # The HTTP path waits for the original writers, then pins that same
    # cutoff for both the welcome and every replay page.
    cutoff = Task.async(fn -> EventLog.head_event_id(ds, ws.id) end)
    early = Task.yield(cutoff, 50)
    send(first.pid, :commit)
    assert {:ok, id} = Task.await(first)
    resumed = EventLog.replay_since(ds, cursor, ws.id, batch: 37) |> Enum.to_list()
    received = Enum.map(seen ++ resumed, & &1.doc_id)
    assert length(received) == 300
    assert Enum.sort(received) == Enum.sort([id | rest])

    assert early == nil
    through = Task.await(cutoff)
    assert is_integer(through)
    create.(301)
    assert EventLog.head_event_id(ds, ws.id, through: through) == List.last(resumed).id
    assert Enum.to_list(EventLog.replay_since(ds, anchor.id, ws.id, through: through)) == resumed
  end
end
