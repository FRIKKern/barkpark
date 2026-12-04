defmodule Barkpark.Groq.MatchPushdownTest do
  # `field match "jo*"` narrows the SQL read by the pattern's ASCII words; the
  # evaluator still applies `match`, so every answer is the in-memory one.
  use Barkpark.DataCase, async: true

  alias Barkpark.{Content, Groq, TenancyFixtures}
  alias Barkpark.Groq.{Evaluator, MemorySource, Parser, Pushdown}

  @ds "groq-match"

  @people [
    {"p1", %{"name" => "John Smith"}},
    {"p2", %{"name" => "joanna"}},
    {"p3", %{"name" => "Bob Jones"}},
    {"p4", %{"name" => "Alice Brown", "aliases" => ["Johnny", "Smitty"]}},
    # holds "jo", but no token starts with it
    {"p5", %{"name" => "Mary Major"}},
    # Match strips the dot inside a word: the token is "Joseph"
    {"p6", %{"name" => "J.oseph Kari"}},
    {"p7", %{"name" => "Jørgen Nordmann"}},
    # the Kelvin sign
    {"p8", %{"name" => "Kari Lund"}},
    {"p9", %{"name" => "Smith Johnson", "aliases" => ["Jo"]}},
    {"p10", %{"aliases" => ["Kari", "Jonas"]}}
  ]

  setup do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "person",
          "title" => "person",
          "visibility" => "public",
          "fields" => [
            %{"name" => "name", "type" => "string"},
            %{"name" => "aliases", "type" => "array", "of" => [%{"type" => "string"}]}
          ]
        },
        @ds,
        scope
      )

    for {id, content} <- @people do
      {:ok, _} =
        Content.create_document("person", %{"doc_id" => id, "content" => content}, @ds, scope)

      {:ok, _} = Content.publish_document(id, "person", @ds, scope)
    end

    %{scope: scope}
  end

  defp groq(q, scope, params \\ %{}) do
    {:ok, %{result_json: json}} =
      Groq.query(q, params, dataset: @ds, perspective: :published, scope_opts: scope)

    json |> IO.iodata_to_binary() |> Jason.decode!()
  end

  defp in_memory(docs, q, params) do
    {:ok, tree} = Parser.parse(q, params)
    {:ok, value} = Evaluator.evaluate(tree, source: MemorySource.new(docs))
    value
  end

  @bench ~s'*[_type == "person" && name match "jo*"] | order(name asc){_id, name}'

  @shapes [
    {@bench, %{}},
    # several words, each a whole token or a prefix
    {~s'*[_type == "person" && name match "john smith"]{_id}', %{}},
    {~s'*[_type == "person" && name match "smi* jo*"]{_id}', %{}},
    {~s'*[_type == "person" && name match "joseph"]{_id}', %{}},
    # a parameter, in upper case
    {~s'*[_type == "person" && name match $q]{_id}', %{"q" => "JO*"}},
    # an array of strings: each word may sit in another element
    {~s'*[_type == "person" && aliases match "jo*"]{_id}', %{}},
    {~s'*[_type == "person" && aliases match "kari jonas"]{_id}', %{}},
    # non-ASCII: no probe for the word, the ASCII one still narrows
    {~s'*[_type == "person" && name match "jø*"]{_id}', %{}},
    {~s'*[_type == "person" && name match "jørgen nord*"]{_id}', %{}},
    # a letter Unicode folds from a non-ASCII one
    {~s'*[_type == "person" && name match "kari"]{_id}', %{}},
    # no letters or digits, and a list pattern: no probe
    {~s'*[_type == "person" && name match "*"]{_id}', %{}},
    {~s'*[_type == "person" && name match ["jo*", "smith"]]{_id}', %{}},
    # under `||` and `!`, and counted
    {~s'*[_type == "person" && (name match "jo*" || aliases match "kari")]{_id}', %{}},
    {~s'*[_type == "person" && !(name match "jo*")]{_id}', %{}},
    {~s'count(*[_type == "person" && name match "jo*"])', %{}}
  ]

  test "every shape equals in-memory evaluation", %{scope: scope} do
    docs = groq(~s'*', scope)

    for {q, params} <- @shapes do
      assert groq(q, scope, params) == in_memory(docs, q, params), q
    end
  end

  test "the Text match query reads only candidate rows from SQL", %{scope: scope} do
    me = self()
    id = "groq-match-#{System.unique_integer()}"

    :telemetry.attach(
      id,
      [:barkpark, :repo, :query],
      fn _, _, meta, _ ->
        if @ds in List.wrap(meta[:params]),
          do: send(me, {:sql, meta.query, meta[:params], meta[:result]})
      end,
      nil
    )

    result =
      try do
        groq(@bench, scope)
      after
        :telemetry.detach(id)
      end

    assert result |> Enum.map(& &1["_id"]) |> Enum.sort() == ["p1", "p2", "p3", "p6", "p9"]

    sized =
      for {:sql, q, params, {:ok, %{num_rows: n}}} <- collect([]),
          q =~ "pg_column_size",
          Enum.any?(params, &(is_binary(&1) and &1 =~ "like_regex")),
          do: n

    # Six rows hold "jo" in `name` ("Mary Major" too); the type holds ten.
    assert sized != []
    assert Enum.all?(sized, &(&1 >= length(result) and &1 < length(@people))), inspect(sized)
  end

  defp collect(acc) do
    receive do
      msg -> collect([msg | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  describe "Pushdown" do
    defp checks(filter, params \\ %{}) do
      {:ok, tree} = Parser.parse(~s'*[_type == "person" && #{filter}]', params)
      Pushdown.constraints(filter_expr(tree)).checks
    end

    defp filter_expr({:filter, {:everything}, expr}), do: expr

    defp filter_expr(node) when is_tuple(node),
      do: node |> Tuple.to_list() |> Enum.find_value(&filter_expr/1)

    defp filter_expr(list) when is_list(list), do: Enum.find_value(list, &filter_expr/1)
    defp filter_expr(_), do: nil

    test "a string pattern on a content path gives its ASCII words" do
      assert checks(~s'name match "jo*"') == [{:match, ["name"], ["jo"]}]
      assert checks(~s'(name match "John SMITH*")') == [{:match, ["name"], ["john", "smith"]}]
      assert checks(~s'a.b match $q', %{"q" => "Kari"}) == [{:match, ["a", "b"], ["kari"]}]
      assert checks(~s'name match "J.R.R. jø* x_y j*n"') == [{:match, ["name"], ["jrr"]}]
    end

    test "no check without an ASCII word, on a list pattern or off a content path" do
      for filter <- [
            ~s'name match "jø*"',
            ~s'name match "*"',
            ~s'name match "- !"',
            ~s'name match ["jo*"]',
            ~s'title match "jo*"',
            ~s'_id match "jo*"',
            ~s'name match other',
            # A slug or reference may be stored bare: left to the evaluator.
            ~s'slug.current match "jo*"',
            ~s'author._ref match "jo*"',
            ~s'author._type match "ref*"',
            ~s'(name match "jo*" || slug.current match "jo*")'
          ] do
        assert checks(filter) == [], filter
      end
    end

    test "a match is never exact" do
      {:ok, tree} = Parser.parse(~s'*[_type == "person" && name match "jo*"]')
      assert Pushdown.exact(filter_expr(tree)) == :error
    end
  end
end
