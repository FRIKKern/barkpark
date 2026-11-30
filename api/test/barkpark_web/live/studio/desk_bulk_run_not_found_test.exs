defmodule BarkparkWeb.Studio.DeskBulkRunNotFoundTest do
  @moduledoc """
  A desk bulk publish or unpublish row that another tab already did is left
  alone, not gone. Publish and unpublish answer `:not_found` when there is
  nothing to do, so the run read every such row as "The document is no longer
  there". It reads the document again; only a missing one is gone.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.Content
  alias BarkparkWeb.Studio.Desk.BulkRun

  @dataset "production"

  setup do
    type = "bnf_note_#{System.unique_integer([:positive])}"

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

    socket = %Phoenix.LiveView.Socket{
      assigns: %{__changed__: %{}, dataset: @dataset, scope: []}
    }

    %{type: type, socket: socket}
  end

  defp draft!(type, id) do
    {:ok, _} = Content.create_document(type, %{"doc_id" => id, "title" => id}, @dataset)
  end

  # The plan as `Bulk` makes it when the action starts; the run comes after.
  defp run(c, action, plan) do
    state = %{ids: Enum.map(plan, &elem(&1, 0)), type: c.type}
    {^action, outcomes, written} = BulkRun.work(c.socket, "pane", state, action, plan, []).()
    {outcomes, written}
  end

  test "a row already published elsewhere counts as skipped", c do
    [a, b] = for k <- 1..2, do: "bnf-#{System.unique_integer([:positive])}-#{k}"
    draft!(c.type, a)
    draft!(c.type, b)

    # Another tab publishes the first before its turn.
    {:ok, _} = Content.publish_document(a, c.type, @dataset)

    {outcomes, written} = run(c, :publish, [{a, :write}, {b, :write}])

    assert outcomes == [:skipped, :done]
    assert written == [b]

    assert %{title: "Published 1 of 2", description: "1 had no changes to publish."} =
             BulkRun.summary(:publish, outcomes)
  end

  test "a row unpublished elsewhere counts as skipped, a deleted one as gone", c do
    [a, b] = for k <- 1..2, do: "bnf-#{System.unique_integer([:positive])}-#{k}"

    for id <- [a, b] do
      draft!(c.type, id)
      {:ok, _} = Content.publish_document(id, c.type, @dataset)
    end

    {:ok, _} = Content.unpublish_document(a, c.type, @dataset)
    {:ok, _} = Content.delete_document(b, c.type, @dataset)

    {outcomes, _written} = run(c, :unpublish, [{a, :write}, {b, :write}])

    assert outcomes == [:skipped, BulkRun.gone()]
  end
end
