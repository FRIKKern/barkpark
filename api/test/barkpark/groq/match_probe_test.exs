defmodule Barkpark.Groq.MatchProbeTest do
  # `field match "jo*"` at the top of a filter narrows the SQL read to rows whose
  # string holds every word of the pattern (`Barkpark.Groq.MatchProbe`), and the
  # evaluator still applies the whole filter, so every answer equals the
  # in-memory evaluation over all documents. async: false: one test lowers the
  # per-fetch cap through the application env.
  use Barkpark.DataCase, async: false

  alias Barkpark.{Content, Groq, TenancyFixtures}
  alias Barkpark.Groq.{Evaluator, MemorySource, Parser}

  @ds "match-probe"

  @people [
    {"john", "John Smith"},
    {"joanna", "Joanna Jones"},
    # `Match` drops a dot between letters, so this is the token "Joanna".
    {"dotted", "Jo.anna"},
    # An array of strings: `match` reads every string in it.
    {"list", ["Jo", "Jim"]},
    {"bob", "Bob Stone"},
    {"carl", "Carl Berg"},
    {"dana", "Dana Holm"},
    {"eve", "Ève Dupont"},
    # A Kelvin sign, which a caseless match pairs with "k".
    {"kelvin", "Kari Nord"},
    {"olaf", "Olaf Strand"}
  ]

  setup do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "person", "title" => "person", "visibility" => "public", "fields" => []},
        @ds,
        scope
      )

    for {id, name} <- @people do
      {:ok, _} =
        Content.create_document(
          "person",
          %{"doc_id" => id, "content" => %{"name" => name}},
          @ds,
          scope
        )

      {:ok, _} = Content.publish_document(id, "person", @ds, scope)
    end

    %{scope: scope}
  end

  defp groq(q, scope, params \\ %{}) do
    case Groq.query(q, params, dataset: @ds, perspective: :published, scope_opts: scope) do
      {:ok, %{result_json: json}} -> json |> IO.iodata_to_binary() |> Jason.decode!()
      {:error, error} -> {:error, error}
    end
  end

  defp in_memory(docs, q, params \\ %{}) do
    {:ok, tree} = Parser.parse(q, params)
    {:ok, value} = Evaluator.evaluate(tree, source: MemorySource.new(docs))
    value
  end

  @bench ~s'*[_type == "person" && name match "jo*"] | order(name asc){_id, name}'

  test "a prefix match loads only candidate rows and returns the evaluator's answer", %{
    scope: scope
  } do
    docs = groq(~s'*[_type == "person"]', scope)
    assert length(docs) == length(@people)
    expected = in_memory(docs, @bench)

    assert expected |> Enum.map(& &1["_id"]) |> Enum.sort() == [
             "dotted",
             "joanna",
             "john",
             "list"
           ]

    previous = Application.get_env(:barkpark, Barkpark.Groq, [])
    Application.put_env(:barkpark, Barkpark.Groq, max_documents_per_fetch: 5)
    on_exit(fn -> Application.put_env(:barkpark, Barkpark.Groq, previous) end)

    # The type is over the cap, so only the SQL probe lets the match answer.
    assert {:error, {:limit, _}} = groq(~s'*[_type == "person"]', scope)
    assert groq(@bench, scope) == expected
  end

  test "each match shape equals the in-memory evaluation", %{scope: scope} do
    docs = groq(~s'*[_type == "person"]', scope)

    for {q, params} <- [
          # a prefix *
          {~s'*[_type == "person" && name match "jo*"]._id', %{}},
          {~s'*[_type == "person" && name match "Jo"]._id', %{}},
          # several words
          {~s'*[_type == "person" && name match "john smith"]._id', %{}},
          {~s'*[_type == "person" && name match "jo* sm*"]._id', %{}},
          {~s'*[_type == "person" && name match "joanna"]._id', %{}},
          # a $param
          {~s'*[_type == "person" && name match $q]._id', %{"q" => "jo*"}},
          {~s'*[_type == "person" && name match $q]._id', %{"q" => "carl berg"}},
          # an array of strings
          {~s'*[_type == "person" && name match "jim"]._id', %{}},
          # non-ASCII: in the pattern, and in the text against an ASCII pattern
          {~s'*[_type == "person" && name match "ève"]._id', %{}},
          {~s'*[_type == "person" && name match "EVE"]._id', %{}},
          {~s'*[_type == "person" && name match "kari"]._id', %{}},
          # a pattern with no letters or digits
          {~s'*[_type == "person" && name match "*"]._id', %{}}
        ] do
      assert Enum.sort(groq(q, scope, params)) == Enum.sort(in_memory(docs, q, params)),
             "#{q} #{inspect(params)}"
    end

    # The shapes above are not vacuous: several keep some rows and drop others.
    assert Enum.sort(groq(~s'*[_type == "person" && name match "jim"]._id', scope)) == ["list"]

    assert groq(~s'*[_type == "person" && name match $q]._id', scope, %{"q" => "carl berg"}) ==
             ["carl"]
  end
end
