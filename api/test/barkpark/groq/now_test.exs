defmodule Barkpark.Groq.NowTest do
  # Sanity's now() is the query's start time: one GROQ answer holds one
  # instant, however many evaluator rounds a join takes, and a filter that
  # compares a field with now() narrows the read in SQL.
  use Barkpark.DataCase, async: true

  alias Barkpark.{Content, Groq, TenancyFixtures}
  alias Barkpark.Groq.{Parser, Pushdown}

  @ds "groq-now"

  setup do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]

    for {name, fields} <- [
          {"post",
           [
             %{"name" => "title", "type" => "string"},
             %{"name" => "publishedAt", "type" => "datetime"},
             %{"name" => "author", "type" => "reference", "refType" => "author"}
           ]},
          {"author", [%{"name" => "name", "type" => "string"}]}
        ] do
      {:ok, _} =
        Content.upsert_schema(
          %{"name" => name, "title" => name, "visibility" => "public", "fields" => fields},
          @ds,
          scope
        )
    end

    for {type, id, content} <- [
          {"author", "a1", %{"name" => "Ada"}},
          {"post", "past",
           %{"title" => "Past", "publishedAt" => "2020-01-01T00:00:00.000Z", "author" => "a1"}},
          {"post", "future",
           %{"title" => "Future", "publishedAt" => "2999-01-01T00:00:00.000Z", "author" => "a1"}}
        ] do
      {:ok, _} =
        Content.create_document(type, %{"doc_id" => id, "content" => content}, @ds, scope)

      {:ok, _} = Content.publish_document(id, type, @ds, scope)
    end

    %{scope: scope}
  end

  defp groq(q, scope) do
    {:ok, %{result_json: json}} =
      Groq.query(q, %{}, dataset: @ds, perspective: :published, scope_opts: scope)

    json |> IO.iodata_to_binary() |> Jason.decode!()
  end

  test "now() before and after a ->join is one instant", %{scope: scope} do
    q =
      ~s'{"before": now(), ' <>
        ~s'"post": *[_id == "past"][0]{"author": author->name, "at": now()}, ' <>
        ~s'"after": now()}'

    for _ <- 1..5 do
      %{"before" => before, "post" => post, "after" => after_join} = groq(q, scope)
      assert post["author"] == "Ada"
      assert before == post["at"]
      assert before == after_join
    end
  end

  test "publishedAt <= now() keeps what is already published", %{scope: scope} do
    assert groq(~s'*[_type == "post" && publishedAt <= now()]._id', scope) == ["past"]
    assert groq(~s'*[_type == "post" && now() < publishedAt]._id', scope) == ["future"]
  end

  describe "Pushdown" do
    @instant "2026-01-01T00:00:00.000Z"

    defp checks(filter) do
      {:ok, tree} = Parser.parse(~s'*[#{filter}]', %{})

      tree
      |> filter_expr()
      |> Pushdown.constraints(fn {:func, "global", "now", []} -> @instant end)
      |> Map.fetch!(:checks)
    end

    defp filter_expr({:filter, {:everything}, expr}), do: expr

    defp filter_expr(node) when is_tuple(node),
      do: node |> Tuple.to_list() |> Enum.find_value(&filter_expr/1)

    defp filter_expr(list) when is_list(list), do: Enum.find_value(list, &filter_expr/1)
    defp filter_expr(_), do: nil

    test "a content path against now() gives a range check" do
      assert checks(~s'publishedAt < now()') == [{:range, ["publishedAt"], "<", @instant}]
      assert checks(~s'publishedAt <= now()') == [{:range, ["publishedAt"], "<=", @instant}]
      assert checks(~s'now() < publishedAt') == [{:range, ["publishedAt"], ">", @instant}]
    end
  end
end
