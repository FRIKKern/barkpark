defmodule BarkparkWeb.SessionOpsInARowTest do
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.Content

  @token "barkpark-test-ingest-token"
  @path "/v1/plugins/bulldocs/sessions"

  defp send_json(path, body) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> @token)
    |> put_req_header("content-type", "application/json")
    |> post(path, Jason.encode!(body))
    |> json_response(200)
  end

  defp para(id),
    do: %{
      "id" => id,
      "type" => "paragraph",
      "content" => [%{"type" => "text", "value" => "Prose #{id}."}]
    }

  defp append(id), do: %{"op" => "append-block", "block" => para(id)}

  defp seed do
    slug = "session-ops-in-a-row-#{System.unique_integer([:positive])}"

    send_json(@path, %{
      "slug" => slug,
      "title" => "S",
      "status" => "open",
      "blocks" => [para("a")]
    })

    slug
  end

  defp draft_ids(slug) do
    {:ok, draft} = Content.get_document("drafts." <> slug, "session", "production")
    Enum.map(draft.content["blocks"], & &1["id"])
  end

  test "two session ops in a row are both in the draft" do
    slug = seed()

    first = send_json("#{@path}/#{slug}/ops", append("b"))
    assert first["ok"] == true
    assert first["written_doc_id"] == "drafts." <> slug
    # The first op is in the draft before the second is sent.
    assert draft_ids(slug) == ["a", "b"]

    second = send_json("#{@path}/#{slug}/ops", append("c"))
    assert second["ok"] == true
    assert second["written_doc_id"] == "drafts." <> slug

    assert draft_ids(slug) == ["a", "b", "c"]
  end
end
