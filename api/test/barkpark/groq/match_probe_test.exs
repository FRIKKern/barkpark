defmodule Barkpark.Groq.MatchProbeTest do
  # `name match "jo*"` narrows the SQL read to rows whose text holds each word
  # of the pattern (`Barkpark.Groq.MatchProbe`), and the evaluator still runs
  # `match` on them, so every answer equals the in-memory evaluator's answer
  # over the whole type. async: false: one test lowers the per-fetch limit in
  # the application env.
  use Barkpark.DataCase, async: false

  alias Barkpark.{Content, Groq, TenancyFixtures}
  alias Barkpark.Groq.{Evaluator, MemorySource, Parser, Pushdown}

  @ds "groq-match-probe"

  # 18 persons. "jo*" matches p01-p05 and p14 (an array of strings); p10's
  # text holds "jo" without a word starting with it, so SQL keeps it and the
  # evaluator drops it.
  @persons [
    {"p01", "Jo Nesbø"},
    {"p02", "John Smith"},
    {"p03", "Johanna Berg"},
    {"p04", "Mary Jones"},
    {"p05", "jo.hn doe"},
    {"p06", "Kari Nordmann"},
    {"p07", "Ola Normann"},
    {"p08", "Per Hansen"},
    {"p09", "Siri Lund"},
    {"p10", "Bjorn Ek"},
    {"p11", "Jöran Ek"},
    {"p12", "Øystein Moe"},
    {"p13", "ſigrid Dahl"},
    {"p14", ["Jon", "Snow"]},
    {"p15", 42},
    {"p16", nil},
    {"p17", "Tove Jansson"},
    {"p18", "Liv Ullmann"}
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
          "fields" => [%{"name" => "name", "type" => "string"}]
        },
        @ds,
        scope
      )

    for {id, name} <- @persons do
      attrs = if is_nil(name), do: %{"_id" => id}, else: %{"_id" => id, "name" => name}
      {:ok, _} = Content.create_document("person", attrs, @ds, scope)
      {:ok, _} = Content.publish_document(id, "person", @ds, scope)
    end

    %{scope: scope}
  end

  defp groq(q, params, scope) do
    with {:ok, %{result_json: json}} <-
           Groq.query(q, params, dataset: @ds, perspective: :published, scope_opts: scope) do
      {:ok, json |> IO.iodata_to_binary() |> Jason.decode!()}
    end
  end

  # The answer of the evaluator over every person held in memory, with no
  # SQL narrowing.
  defp in_memory(q, params, scope) do
    {:ok, all} = groq(~s'*[_type == "person"]', %{}, scope)
    assert length(all) == length(@persons)

    {:ok, tree} = Parser.parse(q, params)
    {:ok, value} = Evaluator.evaluate(tree, source: MemorySource.new(all))
    value |> Jason.encode!() |> Jason.decode!()
  end

  defp with_groq_config(config) do
    previous = Application.get_env(:barkpark, Barkpark.Groq, [])
    Application.put_env(:barkpark, Barkpark.Groq, Keyword.merge(previous, config))
    on_exit(fn -> Application.put_env(:barkpark, Barkpark.Groq, previous) end)
  end

  @bench ~s'*[_type == "person" && name match "jo*"] | order(name asc){_id, name}'

  test "the bench's text match loads only candidate rows and gives the evaluator's answer",
       %{scope: scope} do
    expected = in_memory(@bench, %{}, scope)

    ids = expected |> Enum.map(& &1["_id"]) |> Enum.sort()
    assert ids == ~w(p01 p02 p03 p04 p05 p14)

    # 7 candidate rows (p10 too) of 18: under a per-fetch limit of 8 the read
    # is admitted only when SQL narrowed it.
    with_groq_config(max_documents_per_fetch: 8)
    assert groq(@bench, %{}, scope) == {:ok, expected}

    # Control: a pattern that gets no probe reads all 18 rows and is refused.
    assert {:error, {:limit, message}} =
             groq(~s'*[_type == "person" && name match "jö*"]{_id}', %{}, scope)

    assert message =~ "more than 8 documents"
  end

  test "every pattern shape answers as the in-memory evaluator", %{scope: scope} do
    cases = [
      # a prefix *
      {~s'*[_type == "person" && name match "jo*"] | order(_id asc){_id}', %{}},
      # several words
      {~s'*[_type == "person" && name match "jo* nes*"] | order(_id asc){_id}', %{}},
      {~s'*[_type == "person" && name match ["mary", "jon*"]] | order(_id asc){_id}', %{}},
      # a $param
      {~s'*[_type == "person" && name match $q] | order(_id asc){_id}', %{"q" => "John"}},
      # an array-of-strings field
      {~s'*[_type == "person" && name match "snow"] | order(_id asc){_id}', %{}},
      # non-ASCII patterns, which get no probe
      {~s'*[_type == "person" && name match "jö*"] | order(_id asc){_id}', %{}},
      {~s'*[_type == "person" && name match "øystein"] | order(_id asc){_id}', %{}},
      # an ASCII pattern over non-ASCII text that folds to it
      {~s'*[_type == "person" && name match "sigrid"] | order(_id asc){_id}', %{}},
      # dots at a word's edge are dropped before the text is split
      {~s'*[_type == "person" && name match "john"] | order(_id asc){_id}', %{}},
      # no letters or digits
      {~s'*[_type == "person" && name match "*"] | order(_id asc){_id}', %{}},
      # inside an ||
      {~s'*[_type == "person" && (name match "kar*" || name match "liv")] | order(_id asc){_id}',
       %{}}
    ]

    for {q, params} <- cases do
      expected = in_memory(q, params, scope)
      assert groq(q, params, scope) == {:ok, expected}, q
    end

    assert in_memory(~s'*[_type == "person" && name match "snow"]._id', %{}, scope) == ["p14"]
    assert in_memory(~s'*[_type == "person" && name match "john"]._id', %{}, scope) == ~w(p02 p05)
  end

  describe "Pushdown" do
    defp filter(q, params \\ %{}) do
      {:ok, tree} = Parser.parse(q, params)
      find_filter(tree)
    end

    defp find_filter({:filter, {:everything}, expr}), do: expr

    defp find_filter(node) when is_tuple(node),
      do: node |> Tuple.to_list() |> Enum.find_value(&find_filter/1)

    defp find_filter(_), do: nil

    test "a match on a content field is a narrowing check, never exact" do
      expr = filter(~s'*[_type == "person" && name match "Jo* Nes*"]')
      assert Pushdown.constraints(expr).checks == [{:match, ["name"], ["jo", "nes"]}]
      assert Pushdown.exact(expr) == :error

      # `Match` drops the dot between two letters, so the term is `xy*z`.
      expr = filter(~s'*[_type == "person" && a.b match $q]', %{"q" => "x.y*z"})
      assert Pushdown.constraints(expr).checks == [{:match, ["a", "b"], ["xy", "z"]}]
    end

    test "no check for a non-ASCII word, no letter or digit, a system field or a non-string" do
      for q <- [
            ~s'*[_type == "person" && name match "jö*"]',
            ~s'*[_type == "person" && name match "* ..."]',
            ~s'*[_type == "person" && title match "jo"]',
            ~s'*[_type == "person" && _id match "jo"]',
            ~s'*[_type == "person" && name match ["jo"]]',
            ~s'*[_type == "person" && name match 3]'
          ] do
        assert Pushdown.constraints(filter(q)).checks == [], q
      end
    end
  end
end
