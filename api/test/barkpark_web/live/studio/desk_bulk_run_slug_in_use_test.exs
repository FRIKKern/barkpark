defmodule BarkparkWeb.Studio.DeskBulkRunSlugInUseTest do
  @moduledoc """
  FRIKKern/barkpark#26977: a desk bulk publish keeps Sanity's slug rule, as
  the single Publish does (`Desk.SlugInUse.guard/2`). A draft whose slug
  another document of the type already holds is not published, and the
  summary counts it failed with "Slug: Slug is already in use".
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.Content
  alias BarkparkWeb.Studio.Desk.BulkRun

  @dataset "production"

  setup do
    n = System.unique_integer([:positive])
    type = "brsu_post_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Bulk slug posts",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "slug", "title" => "Slug", "type" => "slug"}
          ]
        },
        @dataset
      )

    socket = %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}, dataset: @dataset, scope: []}}
    %{n: n, type: type, socket: socket}
  end

  defp draft!(type, id, slug) do
    {:ok, _} =
      Content.create_document(type, %{"doc_id" => id, "title" => id, "slug" => slug}, @dataset)
  end

  test "a draft whose slug another document holds counts failed with the slug message", c do
    [theirs, ours, free] = for k <- 1..3, do: "brsu-#{c.n}-#{k}"
    taken = "brsu-taken-#{c.n}"

    draft!(c.type, theirs, taken)
    {:ok, _} = Content.publish_document(theirs, c.type, @dataset)
    draft!(c.type, ours, taken)
    draft!(c.type, free, "brsu-free-#{c.n}")

    plan = for id <- [ours, free], do: {id, :write}
    work = BulkRun.work(c.socket, "desk-pane-1-test", %{type: c.type}, :publish, plan, [])

    assert {:publish, outcomes, written} = work.()
    assert outcomes == [{:failed, "Slug: Slug is already in use"}, :done]
    assert written == [free]

    assert {:error, :not_found} = Content.get_document(ours, c.type, @dataset)

    assert BulkRun.summary(:publish, outcomes) == %{
             tone: "critical",
             title: "Published 1 of 2",
             description: "1 failed: Slug: Slug is already in use"
           }
  end
end
