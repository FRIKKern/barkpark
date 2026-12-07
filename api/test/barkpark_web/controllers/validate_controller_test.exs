defmodule BarkparkWeb.ValidateControllerTest do
  @moduledoc """
  `GET /v1/data/validate/:dataset` runs each stored document's schema rules
  and streams one NDJSON line per document that breaks one, then a summary.
  The schemas gain their rules AFTER the documents are written, the case the
  route is for: content that was fine when saved and fails now.
  """
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.Auth
  alias Barkpark.Content

  @dataset "valtest"
  @token "val-admin-token"
  @reader "val-reader-token"
  @wide 105

  setup do
    Auth.create_token(@token, "admin", @dataset, ["read", "write", "admin"])
    Auth.create_token(@reader, "reader", @dataset, ["read"])

    post = [%{"name" => "body", "type" => "string"}]
    author = [%{"name" => "bio", "type" => "string"}]
    wide = for i <- 1..@wide, do: %{"name" => "f#{i}", "type" => "string"}

    # The documents are written while the schemas have no rules.
    schema("post", post)
    schema("author", author)
    schema("wide", wide)

    create("post", "drafts.p-ok", %{"body" => "fine"})
    create("post", "drafts.p-missing", %{})
    create("post", "drafts.p-long", %{"body" => "far too long"})
    create("author", "drafts.a-missing", %{})
    create("wide", "drafts.w1", %{})

    required = %{"required" => true}
    schema("post", rule(post, [required, %{"max" => 5, "level" => "warning"}]))
    schema("author", rule(author, required))
    schema("wide", rule(wide, required))

    :ok
  end

  defp rule(fields, validation), do: Enum.map(fields, &Map.put(&1, "validation", validation))

  defp create(type, id, content) do
    {:ok, _} =
      Content.create_document(
        type,
        %{"doc_id" => id, "title" => id, "content" => content},
        @dataset
      )
  end

  defp schema(name, fields) do
    Content.upsert_schema(%{"name" => name, "title" => name, "fields" => fields}, @dataset)
  end

  defp validate(query \\ "", token \\ @token) do
    resp =
      scoped_conn()
      |> put_req_header("authorization", "Bearer #{token}")
      |> get("/v1/data/validate/#{@dataset}#{query}")

    {resp.status, resp.resp_body}
  end

  defp lines(body) do
    lines = body |> String.split("\n", trim: true) |> Enum.map(&Jason.decode!/1)
    {docs, [summary]} = Enum.split(lines, -1)
    assert summary["_barkpark_validate"] == "summary"
    {Map.new(docs, &{&1["_id"], &1}), summary}
  end

  test "a missing required field is an error with its path, code and message" do
    {200, body} = validate("?type=post")
    {docs, summary} = lines(body)

    assert [%{"path" => "/body", "code" => "required", "message" => msg}] =
             docs["drafts.p-missing"]["errors"]

    assert is_binary(msg) and msg != ""
    refute Map.has_key?(docs, "drafts.p-ok")
    assert summary["checked"] == 3
    assert summary["failing"] == 2
    assert summary["errors"] == 1
    assert summary["stopped"] == false
  end

  test "a document that only breaks a warning rule lists warnings and no errors" do
    {200, body} = validate("?type=post")
    {docs, summary} = lines(body)

    assert %{"errors" => [], "warnings" => [%{"path" => "/body"}], "cut" => 0} =
             docs["drafts.p-long"]

    assert summary["warnings"] == 1
  end

  test "?type narrows to the named types, and more than 50 names is refused" do
    {200, body} = validate("?type=author")
    {docs, summary} = lines(body)
    assert Map.keys(docs) == ["drafts.a-missing"]
    assert summary["checked"] == 1

    {200, body} = validate("?type=post,author")
    {docs, _} = lines(body)
    assert "drafts.a-missing" in Map.keys(docs) and "drafts.p-missing" in Map.keys(docs)
    refute Map.has_key?(docs, "drafts.w1")

    {200, body} = validate()
    {docs, summary} = lines(body)
    assert Map.has_key?(docs, "drafts.w1")
    assert summary["checked"] == 5

    many = Enum.map_join(1..51, ",", &"t#{&1}")
    assert {400, _} = validate("?type=#{many}")
    assert {400, _} = validate("?type[]=post")
    assert {400, _} = validate("?perspective=raw")
  end

  test "with no ?perspective a read-only token checks published, an editor drafts" do
    {200, body} = validate("", @reader)
    assert {%{}, %{"checked" => 0}} = lines(body)

    {200, body} = validate("?perspective=drafts", @reader)
    assert {_, %{"checked" => 5}} = lines(body)
  end

  test "one document reports at most 100 findings and says how many it cut" do
    {200, body} = validate("?type=wide")
    {docs, summary} = lines(body)
    doc = docs["drafts.w1"]

    assert length(doc["errors"]) == 100
    assert doc["cut"] == @wide - 100
    assert summary["errors"] == @wide
  end
end
