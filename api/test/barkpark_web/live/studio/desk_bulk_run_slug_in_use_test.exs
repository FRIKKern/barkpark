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

    socket =
      BarkparkWeb.PublishReviewTestHelpers.approved_bulk_socket(c.socket, c.type, [ours, free])

    work = BulkRun.work(socket, "desk-pane-1-test", %{type: c.type}, :publish, plan, [])

    assert {:publish, outcomes, written} = work.()
    assert outcomes == [{:failed, "Slug: Slug is already in use"}, :done]
    assert written == [free]

    assert {:error, :not_found} = Content.get_document(ours, c.type, @dataset)

    assert {:ok, %{content: %{"slug" => "brsu-free-" <> _}}} =
             Content.get_document(free, c.type, @dataset)

    assert BulkRun.summary(:publish, outcomes) == %{
             tone: "critical",
             title: "Published 1 of 2",
             description: "1 failed: Slug: Slug is already in use"
           }
  end

  test "an edit that lands after the slug check is refused, not published unchecked", c do
    [theirs, ours] = for k <- 1..2, do: "brsu-#{c.n}-#{k}"
    taken = "brsu-taken-#{c.n}"

    draft!(c.type, theirs, taken)
    {:ok, _} = Content.publish_document(theirs, c.type, @dataset)
    draft!(c.type, ours, "brsu-free-#{c.n}")

    # Another tab saves the taken slug right after the slug check answers.
    socket = BarkparkWeb.PublishReviewTestHelpers.approved_bulk_socket(c.socket, c.type, [ours])

    race_after_slug_check(fn ->
      {:ok, _} =
        Content.upsert_document(
          c.type,
          %{"doc_id" => ours, "title" => ours, "slug" => taken},
          @dataset
        )
    end)

    work =
      BulkRun.work(socket, "desk-pane-1-test", %{type: c.type}, :publish, [{ours, :write}], [])

    assert {:publish, [outcome], []} = work.()
    assert outcome == {:failed, "The document changed since you loaded it — reload and retry."}
    assert {:error, :not_found} = Content.get_document(ours, c.type, @dataset)
  end

  test "a row whose draft is gone but whose published copy stays is skipped", c do
    id = "brsu-#{c.n}-1"
    draft!(c.type, id, "brsu-free-#{c.n}")
    {:ok, _} = Content.publish_document(id, c.type, @dataset)

    work =
      BulkRun.work(c.socket, "desk-pane-1-test", %{type: c.type}, :publish, [{id, :write}], [])

    assert {:publish, [:skipped], []} = work.()
  end

  # Runs `edit` once, in this process, just after the slug-in-use query (its
  # JSONB containment probe) answers.
  defp race_after_slug_check(edit) do
    owner = self()
    handler = {__MODULE__, make_ref()}

    :ok =
      :telemetry.attach(
        handler,
        [:barkpark, :repo, :query],
        fn _event, _measure, %{query: sql}, _config ->
          if self() == owner and String.contains?(sql, "@>") and
               !Process.get(:brsu_raced) do
            Process.put(:brsu_raced, true)
            edit.()
          end
        end,
        nil
      )

    on_exit(fn -> :telemetry.detach(handler) end)
  end
end
