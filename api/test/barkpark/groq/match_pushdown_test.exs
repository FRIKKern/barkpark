defmodule Barkpark.Groq.MatchPushdownTest do
  # `name match "jo*"` narrows the SQL read: a row whose `name` string lacks a
  # word of the pattern is never loaded. It only narrows, so every answer
  # equals the in-memory evaluator's over the same documents.
  # async: false, because the loaded-row count reads a global telemetry event.
  use Barkpark.DataCase, async: false

  alias Barkpark.{Content, Groq, TenancyFixtures}
  alias Barkpark.Content.CallerContext
  alias Barkpark.Groq.{Evaluator, MemorySource, Parser, Pushdown}

  @ds "groq-match-pushdown"

  # {id, name, aliases}; nil leaves the field out.
  @people [
    {"p01", "Jo Nesbø", nil},
    {"p02", "John Smith", ["Johnny"]},
    {"p03", "Ada Lovelace", ["Jo"]},
    {"p04", "Alan Turing", nil},
    {"p05", "Mary Jones", nil},
    # Match drops a dot next to a letter, so this is the token "JO".
    {"p06", "J.O. Bakke", nil},
    # U+212A KELVIN SIGN matches `k` in Match.
    {"p07", "Kari Nordmann", ["Kari"]},
    {"p08", "Øyvind Johansen", nil},
    {"p09", "Grethe Øvre", nil},
    {"p10", nil, ["Joanna"]},
    # Holds "jo" but no word starting with it: SQL keeps it, the evaluator drops it.
    {"p11", "Bjorn Berg", nil},
    {"p12", "Per Hansen", nil},
    {"p13", "Liv Dahl", nil},
    {"p14", "Ola Lie", nil},
    {"p15", "Kari Nilsen", nil},
    {"p16", "Siri Moe", nil},
    {"p17", "Eva Strand", nil},
    {"p18", "Nils Holm", nil},
    {"p19", "Tor Bakken", nil},
    {"p20", "Anne Lund", nil}
  ]

  setup do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]

    fields = [
      %{"name" => "name", "type" => "string"},
      %{"name" => "aliases", "type" => "arrayOf", "of" => %{"type" => "string"}}
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "person", "title" => "Person", "visibility" => "public", "fields" => fields},
        @ds,
        scope
      )

    for doc <- docs() do
      {:ok, _} = Content.create_document("person", doc, @ds, scope)
      {:ok, _} = Content.publish_document(doc["_id"], "person", @ds, scope)
    end

    %{scope: scope}
  end

  defp docs do
    for {id, name, aliases} <- @people do
      [{"_id", id}, {"_type", "person"}, {"name", name}, {"aliases", aliases}]
      |> Enum.reject(fn {_k, v} -> is_nil(v) end)
      |> Map.new()
    end
  end

  defp groq(q, params, scope) do
    opts = scope ++ [caller_context: CallerContext.anonymous()]

    {:ok, %{result_json: json}} =
      Groq.query(q, params, dataset: @ds, perspective: :published, scope_opts: opts)

    json |> IO.iodata_to_binary() |> Jason.decode!()
  end

  defp in_memory(q, params) do
    {:ok, tree} = Parser.parse(q, params)
    {:ok, value} = Evaluator.evaluate(tree, source: MemorySource.new(docs()))
    value |> Jason.encode!() |> Jason.decode!()
  end

  defp ids(rows), do: Enum.map(rows, & &1["_id"])

  # The result of `fun`, and the rows each SQL statement that tests the
  # match returned.
  defp with_match_reads(fun) do
    me = self()
    id = "groq-match-pushdown-#{System.unique_integer()}"

    :telemetry.attach(
      id,
      [:barkpark, :repo, :query],
      fn _, _, meta, _ -> send(me, {:sql, meta.query, meta.result}) end,
      nil
    )

    result =
      try do
        fun.()
      after
        :telemetry.detach(id)
      end

    reads = for {query, rows} <- collect([]), query =~ "LIKE ALL", do: rows
    {result, reads}
  end

  defp collect(acc) do
    receive do
      {:sql, query, {:ok, %{num_rows: n}}} -> collect([{query, n} | acc])
      {:sql, _query, _result} -> collect(acc)
    after
      0 -> Enum.reverse(acc)
    end
  end

  @bench ~s'*[_type == "person" && name match "jo*"] | order(name asc){_id, name}'

  test "the bench query loads only candidate rows and gives the evaluator's answer", %{
    scope: scope
  } do
    {result, reads} = with_match_reads(fn -> groq(@bench, %{}, scope) end)

    assert result == in_memory(@bench, %{})
    assert Enum.sort(ids(result)) == ["p01", "p02", "p05", "p06", "p08"]

    # p01, p02, p05, p06, p08, p11 hold "jo"; p10 has no name and passes to
    # the evaluator. The other 13 persons are never read.
    assert reads != []
    assert Enum.uniq(reads) == [7]
  end

  for {label, query, params} <- [
        {"a prefix *", ~s'*[_type == "person" && name match "jo*"]', %{}},
        {"several words", ~s'*[_type == "person" && name match "john smi*"]', %{}},
        {"a word inside a token", ~s'*[_type == "person" && name match "*ohan*"]', %{}},
        {"a $param", ~s'*[_type == "person" && name match $q]', %{"q" => "kari"}},
        {"an array-of-strings field", ~s'*[_type == "person" && aliases match "jo*"]', %{}},
        {"a non-ASCII pattern", ~s'*[_type == "person" && name match "øv*"]', %{}},
        {"a pattern with no letters", ~s'*[_type == "person" && name match "*"]', %{}},
        {"an || of matches",
         ~s'*[_type == "person" && (name match "ada" || aliases match "kari")]', %{}}
      ] do
    test "#{label} answers as the in-memory evaluator", %{scope: scope} do
      q = unquote(query) <> " | order(_id asc){_id}"
      params = unquote(Macro.escape(params))
      result = groq(q, params, scope)

      assert result == in_memory(q, params)
      assert result != []
    end
  end

  describe "Pushdown" do
    defp filter(q) do
      {:ok, tree} = Parser.parse(q, %{})
      find_filter(tree)
    end

    defp find_filter({:filter, {:everything}, expr}), do: expr

    defp find_filter(node) when is_tuple(node),
      do: node |> Tuple.to_list() |> Enum.find_value(&find_filter/1)

    defp find_filter(list) when is_list(list), do: Enum.find_value(list, &find_filter/1)
    defp find_filter(_node), do: nil

    test "a match on a content field is a narrowing check, never exact" do
      expr = filter(~s'*[_type == "person" && name match "Jo* J.O. smi*th"]')

      assert {:match, ["name"], ["jo", "smi", "th"]} in Pushdown.constraints(expr).checks
      assert Pushdown.exact(expr) == :error
    end

    test "no check for a non-ASCII pattern, a pattern with no letters, or a system field" do
      for q <- [
            ~s'*[name match "øv*"]',
            ~s'*[name match "*"]',
            ~s'*[_id match "jo*"]',
            ~s'*[title match "jo*"]',
            ~s'*[name match ["jo"]]'
          ] do
        assert Pushdown.constraints(filter(q)).checks == [], q
      end
    end
  end
end
