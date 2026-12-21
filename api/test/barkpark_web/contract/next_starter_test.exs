defmodule BarkparkWeb.Contract.NextStarterTest do
  @moduledoc """
  The Next starter replays this fixture against its pinned SDK and route handlers.
  Check the stable fields it consumes, allowing additive fields and fresh revisions.
  This covers flat published reads, one replayed publish and the signed payload.
  It omits scoped reads, drafts, live reconnects and outbound webhook delivery.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, LabelFixtures, TenancyFixtures}
  alias Barkpark.Webhooks.Dispatcher

  @fixture Path.expand("../../fixtures/next_starter.json", __DIR__)

  test "the starter fixture matches the API and dispatcher", %{conn: conn} do
    sample = File.read!(@fixture) |> Jason.decode!()
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]
    token = Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(token, "fixture", "production", ["read", "listen"], ws.id)
    conn = put_req_header(conn, "authorization", "Bearer " <> token)

    labels = LabelFixtures.with_named_labels(%{}, "production", ["coast", "travel"])
    publish("paper", "p1", "Field notes", labels, scope)
    publish("post", "p2", "Lighthouse", %{"slug" => "beacon", "related" => "p1"}, scope)

    assert map_size(sample["responses"]) == 5

    for {path, expected} <- sample["responses"] do
      accept =
        if String.starts_with?(path, ["/v1/data/doc/", "/v1/data/query/"]),
          do: "application/vnd.barkpark+json",
          else: "*/*"

      response = conn |> put_req_header("accept", accept) |> get(path)
      assert response.status == 200
      body = Jason.decode!(response.resp_body)
      # The corpus has no promised node order.
      actual =
        if String.starts_with?(path, "/v1/graph"),
          do: Map.update!(body, "nodes", &Enum.sort_by(&1, fn node -> node["id"] end)),
          else: body

      assert_sample(expected, actual)
    end

    # A partial slug must miss so the starter can fall back to the by-id read.
    partial = "/v1/data/query/production/post?filter[slug][eq]=bea&limit=1&perspective=published"

    assert %{"result" => %{"documents" => []}} =
             conn
             |> put_req_header("accept", "application/vnd.barkpark+json")
             |> get(partial)
             |> json_response(200)

    # Retire after replay so the live loop ends without a socket or a sleep.
    listen = sample["listen"]
    send(self(), :retire)

    stream =
      conn
      |> put_req_header("accept", "text/event-stream")
      |> put_req_header("x-barkpark-api-version", "2026-04-01")
      |> put_req_header("last-event-id", "0")
      |> get(listen["path"])

    assert stream.status == 200
    assert get_resp_header(stream, "content-type") == [listen["contentType"]]
    actual = mutation(stream.resp_body)
    expected = mutation(listen["frame"])
    assert_sample(expected, Map.replace!(actual, "eventId", expected["eventId"]))

    hook = sample["webhook"]

    payload =
      Dispatcher.build_payload("publish", "post", "p2", actual["result"], "production", scope)

    assert_sample(Jason.decode!(hook["body"]), Jason.decode!(Jason.encode!(payload)))
    # Sign the fixture bytes, independent of JSON key order and generated IDs.
    headers = Dispatcher.signature_headers(hook["body"], 1_800_000_000, "fixture-only")
    assert Map.new(headers) == hook["headers"]
  end

  defp publish(type, id, title, content, scope) do
    schema = %{
      "name" => type,
      "title" => title,
      "visibility" => "public",
      "fields" => [
        %{"name" => "slug", "type" => "string"},
        %{"name" => "related", "type" => "reference"}
      ]
    }

    {:ok, _} = Content.upsert_schema(schema, "production", scope)
    attrs = %{"doc_id" => id, "title" => title, "content" => content}
    {:ok, _} = Content.create_document(type, attrs, "production", scope)
    {:ok, _} = Content.publish_document(id, type, "production", scope)
  end

  defp mutation(stream) do
    [frame] =
      String.split(stream, "\n\n") |> Enum.filter(&String.contains?(&1, "event: mutation"))

    ["id: " <> id, "event: mutation", "data: " <> json] = String.split(frame, "\n")
    data = Jason.decode!(json)
    assert data["eventId"] == String.to_integer(id)
    data
  end

  defp assert_sample(expected, actual) when is_map(expected) do
    assert map_size(expected) > 0
    for {key, value} <- expected, do: assert_sample(value, Map.fetch!(actual, key))
  end

  defp assert_sample(expected, actual) when is_list(expected) do
    assert length(actual) == length(expected)
    Enum.zip_with(expected, actual, &assert_sample/2)
  end

  defp assert_sample(expected, actual), do: assert(actual == expected)
end
