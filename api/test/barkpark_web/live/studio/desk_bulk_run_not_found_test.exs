defmodule BarkparkWeb.Studio.DeskBulkRunNotFoundTest do
  @moduledoc """
  A desk bulk publish or unpublish reads what is stored once, when it starts
  (`BulkRun.stored/2`). A row another tab publishes or unpublishes before its
  turn has nothing left to do: the write answers `:not_found`, and the summary
  counts it skipped, not failed with "The document is no longer there". Only a
  document that is not stored at all is gone.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.Content
  alias BarkparkWeb.Studio.Desk.BulkRun

  @dataset "production"

  setup do
    n = System.unique_integer([:positive])
    type = "brnf_note_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Bulk run notes",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    socket = %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}, dataset: @dataset, scope: []}}
    %{n: n, type: type, socket: socket}
  end

  defp draft!(type, id) do
    {:ok, _} = Content.create_document(type, %{"doc_id" => id, "title" => id}, @dataset)
  end

  # The run as the desk starts it: every planned row is to be written.
  defp prepare(c, action, ids) do
    plan = for id <- ids, do: {id, :write}

    socket =
      if action == :publish,
        do: BarkparkWeb.PublishReviewTestHelpers.approved_bulk_socket(c.socket, c.type, ids),
        else: c.socket

    BulkRun.work(socket, "desk-pane-1-test", %{type: c.type}, action, plan, [])
  end

  test "another writer publishes a ticked draft after planning and it counts as no changes", c do
    [a, b] = for k <- 1..2, do: "brnf-#{c.n}-#{k}"
    for id <- [a, b], do: draft!(c.type, id)

    assert %{^a => {true, false}, ^b => {true, false}} =
             BulkRun.stored(c.socket, %{type: c.type, ids: [a, b]})

    work = prepare(c, :publish, [a, b])
    writer = Task.async(fn -> Content.publish_document(b, c.type, @dataset) end)
    assert {:ok, _} = Task.await(writer)

    assert {:publish, outcomes, written} = work.()
    assert outcomes == [:done, :skipped]
    assert written == [a]

    assert BulkRun.summary(:publish, outcomes) == %{
             tone: "positive",
             title: "Published 1 of 2",
             description: "1 had no changes to publish."
           }
  end

  test "a row already unpublished elsewhere counts as skipped", c do
    [a, b] = for k <- 1..2, do: "brnf-#{c.n}-#{k}"

    for id <- [a, b] do
      draft!(c.type, id)
      {:ok, _} = Content.publish_document(id, c.type, @dataset)
    end

    work = prepare(c, :unpublish, [a, b])
    {:ok, _} = Content.unpublish_document(b, c.type, @dataset)

    assert {:unpublish, [:done, :skipped], [^a]} = work.()
  end

  test "a ticked draft deleted after planning is gone", c do
    id = "brnf-#{c.n}-deleted"
    draft!(c.type, id)
    work = prepare(c, :publish, [id])
    {:ok, _} = Content.delete_document(id, c.type, @dataset)

    assert {:publish, [outcome], []} = work.()
    assert outcome == BulkRun.gone()
  end
end
