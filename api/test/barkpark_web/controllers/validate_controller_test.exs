defmodule BarkparkWeb.ValidateControllerTest do
  # `post` requires title and slug and warns on an empty summary; `author`
  # requires name. Writes only advise by default, so bad documents land.
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Auth, Content, Repo}
  alias Barkpark.Content.DatasetValidation

  @dataset "valcheck"
  @token "vc-admin"

  defp field(name, rules), do: %{"name" => name, "type" => "string", "validation" => rules}

  setup do
    Auth.create_token(@token, "admin", @dataset, ["read", "write", "admin"])

    for {name, fields} <- [
          post: [
            field("title", %{"required" => true}),
            field("slug", %{"required" => true}),
            field("summary", %{"required" => true, "level" => "warning"})
          ],
          author: [field("name", %{"required" => true})]
        ] do
      %{"name" => to_string(name), "title" => "T", "visibility" => "public", "fields" => fields}
      |> Content.upsert_schema(@dataset)
    end

    for {type, content} <- [
          {"post", %{"_id" => "ok", "title" => "T", "slug" => "s", "summary" => "x"}},
          {"post", %{"_id" => "noslug", "title" => "T", "summary" => "x"}},
          {"post", %{"_id" => "warnonly", "title" => "T", "slug" => "s"}},
          {"author", %{"_id" => "a1", "title" => "A"}}
        ] do
      {:ok, _} = Content.create_document(type, content, @dataset)
    end

    :ok
  end

  defp validate(query) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{@token}")
    |> get("/v1/data/validate/#{@dataset}#{query}")
  end

  # {document lines by bare id, summary line}
  defp read(conn) do
    assert conn.status == 200
    lines = conn.resp_body |> String.split("\n", trim: true) |> Enum.map(&Jason.decode!/1)
    {docs, [summary]} = Enum.split(lines, -1)
    assert summary["_barkpark_validate"] == "summary"
    {Map.new(docs, &{String.replace_prefix(&1["_id"], "drafts.", ""), &1}), summary}
  end

  test "streams each failing document with path, code and message, then a summary" do
    {docs, summary} = read(validate(""))

    assert Enum.sort(Map.keys(docs)) == ["a1", "noslug", "warnonly"]
    assert [%{"path" => "/slug", "code" => "required"}] = docs["noslug"]["errors"]
    assert docs["warnonly"]["errors"] == []
    assert [%{"path" => "/summary", "message" => "Required"}] = docs["warnonly"]["warnings"]
    assert [%{"path" => "/name"}] = docs["a1"]["errors"]

    assert %{"checked" => 4, "failing" => 3, "errors" => 2, "warnings" => 1} = summary
    assert %{"stopped" => false, "complete" => true} = summary
  end

  test "?type narrows the read to the named types" do
    {docs, summary} = read(validate("?type=post"))
    assert {Enum.sort(Map.keys(docs)), summary["checked"]} == {["noslug", "warnonly"], 3}

    {docs, summary} = read(validate("?type=author,nosuchtype"))
    assert {Map.keys(docs), summary["checked"]} == {["a1"], 1}
  end

  test "more than 50 types, a non-string type, or an unsupported perspective is a 400" do
    many = Enum.map_join(1..51, ",", &"t#{&1}")
    assert json_response(validate("?type=#{many}"), 400)["error"]["code"] == "invalid_filter"
    assert json_response(validate("?type[]=post"), 400)["error"]["code"] == "invalid_filter"
    assert json_response(validate("?perspective=raw"), 400)["error"]["code"] == "malformed"
  end

  test "the read stops at the document limit and says so" do
    {:ok, batches} =
      Repo.transaction(fn ->
        Enum.to_list(DatasetValidation.stream(@dataset, perspective: :drafts, max_documents: 2))
      end)

    assert List.last(batches) == :stopped
    assert batches |> Enum.drop(-1) |> Enum.map(&elem(&1, 0)) |> Enum.sum() == 2
  end

  test "a document reports at most 100 findings, errors first, and counts the cut" do
    fields =
      Enum.map(1..105, &field("e#{&1}", %{"required" => true})) ++
        [field("w1", %{"required" => true, "level" => "warning"})]

    schema = %{"name" => "big", "fields" => fields}
    line = DatasetValidation.document_line(%{"_id" => "b", "_type" => "big"}, schema)
    assert {length(line["errors"]), line["warnings"], line["cut"]} == {100, [], 6}

    line = DatasetValidation.document_line(%{"_id" => "b", "_type" => "big"}, schema, 200)
    assert {length(line["errors"]), length(line["warnings"]), line["cut"]} == {105, 1, 0}

    ok = %{"name" => "p", "fields" => [field("title", %{"required" => true})]}
    assert DatasetValidation.document_line(%{"_id" => "x", "title" => "T"}, ok) == nil
  end
end
