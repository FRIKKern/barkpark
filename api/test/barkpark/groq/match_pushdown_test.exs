defmodule Barkpark.Groq.MatchPushdownTest do
  # `field match "pattern"` narrows the read in SQL: a stored string must hold
  # each word of the pattern. It only narrows, so every answer is the in-memory
  # evaluation's, including the shapes that add no SQL test.
  use Barkpark.DataCase, async: true

  alias Barkpark.{Content, Groq, TenancyFixtures}
  alias Barkpark.Groq.{Evaluator, MemorySource, Parser, Pushdown}

  @ds "match-probe"

  @people [
    {"m1", %{"name" => "John Smith"}},
    {"m2", %{"name" => "Joanna"}},
    {"m3", %{"name" => "Jo.hn Doe"}},
    {"m4", %{"name" => "Bobby Johnson"}},
    {"m5", %{"name" => "Ojo Ade"}},
    {"m6", %{"name" => "Zoë Joy"}},
    {"m7", %{"name" => "Kim Lee"}},
    {"m8", %{"name" => "SMITH, JOE"}},
    {"m9", %{"aliases" => ["Jo", "Kit"]}},
    {"m10", %{"name" => "Ann", "aliases" => ["Johnny"]}}
  ]

  setup do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]

    fields = [
      %{"name" => "name", "type" => "string"},
      %{"name" => "aliases", "type" => "array", "of" => [%{"type" => "string"}]}
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "person", "title" => "Person", "visibility" => "public", "fields" => fields},
        @ds,
        scope
      )

    others = for i <- 1..12, do: {"o#{i}", %{"name" => "Person #{i}"}}

    for {id, content} <- @people ++ others do
      {:ok, _} =
        Content.create_document("person", %{"doc_id" => id, "content" => content}, @ds, scope)

      {:ok, _} = Content.publish_document(id, "person", @ds, scope)
    end

    %{scope: scope, total: length(@people) + length(others)}
  end

  defp groq(q, scope, params \\ %{}) do
    {:ok, %{result_json: json}} =
      Groq.query(q, params, dataset: @ds, perspective: :published, scope_opts: scope)

    json |> IO.iodata_to_binary() |> Jason.decode!()
  end

  defp in_memory(docs, q, params \\ %{}) do
    {:ok, tree} = Parser.parse(q, params)
    {:ok, value} = Evaluator.evaluate(tree, source: MemorySource.new(docs))
    value
  end

  defp filter_expr(query, params \\ %{}) do
    {:ok, tree} = Parser.parse(query, params)
    find_filter(tree)
  end

  defp find_filter({:filter, {:everything}, expr}), do: expr
  defp find_filter(node) when is_tuple(node), do: node |> Tuple.to_list() |> find_filter()
  defp find_filter(list) when is_list(list), do: Enum.find_value(list, &find_filter/1)
  defp find_filter(_), do: nil

  defp checks(filter, params \\ %{}),
    do: Pushdown.constraints(filter_expr("*[#{filter}]", params)).checks

  test "a match on a field is a narrowing check, never an exact one" do
    assert checks(~s'name match "jo*"') == [{:match, ["name"], ["jo"]}]
    assert checks(~s'name match "smith jo*"') == [{:match, ["name"], ["smith", "jo"]}]
    assert checks(~s'name match $q', %{"q" => "Jo*"}) == [{:match, ["name"], ["Jo"]}]

    for filter <- [
          ~s'name match "zoë"',
          ~s'name match "*"',
          ~s'name match "!!"',
          ~s'name match "j*n"',
          ~s'name match ["jo"]',
          ~s'title match "jo"',
          ~s'"jo" match name'
        ] do
      assert checks(filter) == [], filter
    end

    assert Pushdown.exact(filter_expr(~s'*[name match "jo*"]')) == :error
  end

  test "the bench query loads only candidate rows and answers as the evaluator does",
       %{scope: scope, total: total} do
    q = ~s'*[_type == "person" && name match "jo*"] | order(name asc){_id, name}'
    docs = groq(~s'*', scope)
    me = self()
    id = "match-probe-#{System.unique_integer()}"

    :telemetry.attach(
      id,
      [:barkpark, :repo, :query],
      fn _, _, meta, _ -> send(me, {:sql, meta.query, meta.params, meta.result}) end,
      nil
    )

    answer =
      try do
        groq(q, scope)
      after
        :telemetry.detach(id)
      end

    assert answer == in_memory(docs, q)

    assert Enum.map(answer, & &1["_id"]) |> Enum.sort() ==
             Enum.sort(["m1", "m2", "m3", "m4", "m6", "m8"])

    sized =
      for {:sql, sql, params, {:ok, %{num_rows: n}}} <- collect([]),
          sql =~ "pg_column_size" and "[jJ][oO]" in params,
          do: n

    assert sized != [], "no sized read carried the match probe"
    assert Enum.sum(sized) < total
    assert Enum.sum(sized) >= length(answer)
  end

  @shapes [
    ~s'*[_type == "person" && name match "jo*"]{_id}',
    ~s'*[_type == "person" && name match "smith jo*"]{_id}',
    ~s'*[_type == "person" && name match "john"]{_id}',
    ~s'*[_type == "person" && name match "kim"]{_id}',
    ~s'*[_type == "person" && name match "zoë"]{_id}',
    ~s'*[_type == "person" && name match "!!"]{_id}',
    ~s'*[_type == "person" && aliases match "jo*"]{_id}',
    ~s'*[_type == "person" && (name match "ann" || aliases match "kit")]{_id}'
  ]

  test "every shape equals the in-memory evaluation", %{scope: scope} do
    docs = groq(~s'*', scope)

    for q <- @shapes do
      assert Enum.sort(groq(q, scope)) == Enum.sort(in_memory(docs, q)), q
    end

    q = ~s'*[_type == "person" && name match $q]{_id}'

    for pattern <- ["jo*", "SMITH", "zoë", "*"] do
      params = %{"q" => pattern}

      assert Enum.sort(groq(q, scope, params)) == Enum.sort(in_memory(docs, q, params)),
             pattern
    end
  end

  defp collect(acc) do
    receive do
      msg -> collect([msg | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
