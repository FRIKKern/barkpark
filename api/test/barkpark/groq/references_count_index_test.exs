defmodule Barkpark.Groq.ReferencesCountIndexTest do
  # `count(*[_type == "movie" && references(^._id)])` inside a projection reads the movies
  # once per query, not once per person: past the first few persons each count is a lookup.
  # The counts keep references() semantics: a `_ref`, a bare id in a declared reference
  # field or reference array, and a body wikilink each count, and a movie counts once.
  # async: false, because the SQL count below reads a global telemetry event.
  use Barkpark.DataCase, async: false

  alias Barkpark.{Content, Groq, TenancyFixtures}
  alias Barkpark.Content.CallerContext

  @ds "refs-count-index"
  @people for i <- 1..20, do: "p" <> String.pad_leading("#{i}", 2, "0")

  setup do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]
    ref = %{"type" => "reference", "refType" => "person"}

    for {name, fields} <- [
          {"person", [%{"name" => "name", "type" => "string"}]},
          {"movie",
           [
             %{"name" => "title", "type" => "string"},
             Map.put(ref, "name", "director"),
             %{"name" => "cast", "type" => "arrayOf", "of" => ref},
             %{"name" => "body", "type" => "richText"}
           ]}
        ] do
      {:ok, _} =
        Content.upsert_schema(
          %{"name" => name, "title" => name, "visibility" => "public", "fields" => fields},
          @ds,
          scope
        )
    end

    movies = [
      # bare ids in a reference field and a reference array
      {"m1", %{"director" => "p01", "cast" => ["p02", "p03"]}},
      # a Sanity-shaped _ref, and a body wikilink
      {"m2", %{"director" => %{"_type" => "reference", "_ref" => "p01"}, "body" => body("p02")}},
      {"m3", %{"body" => body("p01"), "cast" => ["p04"]}},
      # the same person twice counts the movie once
      {"m4", %{"director" => "p05", "cast" => ["p05"]}}
    ]

    for id <- @people, do: publish!("person", %{"_id" => id, "name" => id}, scope)
    for {id, attrs} <- movies, do: publish!("movie", Map.put(attrs, "_id", id), scope)

    %{scope: scope}
  end

  defp body(id),
    do: %{
      "blocks" => [
        %{
          "type" => "paragraph",
          "content" => [
            %{
              "type" => "wikilink",
              "docId" => id,
              "target" => id,
              "children" => [%{"type" => "text", "value" => id}]
            }
          ]
        }
      ]
    }

  defp publish!(type, attrs, scope) do
    {:ok, _} = Content.create_document(type, attrs, @ds, scope)
    {:ok, _} = Content.publish_document(attrs["_id"], type, @ds, scope)
  end

  # As an anonymous HTTP caller asks: SQL widens references() to bare ids only in
  # fields the caller may read, so without a caller the scan would miss them.
  defp groq(q, scope) do
    opts = scope ++ [caller_context: CallerContext.anonymous()]

    {:ok, %{result_json: json}} =
      Groq.query(q, %{}, dataset: @ds, perspective: :published, scope_opts: opts)

    json |> IO.iodata_to_binary() |> Jason.decode!()
  end

  @expected %{"p01" => 3, "p02" => 2, "p03" => 1, "p04" => 1, "p05" => 1}

  test "a correlated references() count gives the evaluator's answer for every person", %{
    scope: scope
  } do
    q =
      ~s'*[_type == "person"] | order(_id asc){_id, "n": count(*[_type == "movie" && references(^._id)])}'

    assert groq(q, scope) ==
             for(id <- @people, do: %{"_id" => id, "n" => Map.get(@expected, id, 0)})

    # The bench shape: the count in the filter and again in the projection.
    q2 =
      ~s'*[_type == "person" && count(*[_type == "movie" && references(^._id)]) > 1] | order(_id asc){_id, "n": count(*[_type == "movie" && references(^._id)])}'

    assert groq(q2, scope) == [%{"_id" => "p01", "n" => 3}, %{"_id" => "p02", "n" => 2}]

    # Several ids: a movie that references two of them counts once.
    q3 =
      ~s'*[_type == "person"] | order(_id asc){_id, "n": count(*[_type == "movie" && references(^._id, "p04")])}'

    counts = Map.new(groq(q3, scope), &{&1["_id"], &1["n"]})
    assert counts["p01"] == 3
    assert counts["p04"] == 1
    assert counts["p05"] == 2
    assert counts["p20"] == 1
  end

  test "the movies are read once per query, not once per person", %{scope: scope} do
    me = self()
    id = "refs-count-index-#{System.unique_integer()}"

    :telemetry.attach(
      id,
      [:barkpark, :repo, :query],
      fn _, _, meta, _ -> send(me, {:sql, meta.query}) end,
      nil
    )

    try do
      assert [_ | _] =
               groq(
                 ~s'*[_type == "person"]{_id, "n": count(*[_type == "movie" && references(^._id)])}',
                 scope
               )
    after
      :telemetry.detach(id)
    end

    reads = for {:sql, q} <- collect([]), q =~ ~r/FROM "documents"/, do: q

    # 20 persons: a scan per person would be 20 reads on its own.
    assert length(reads) < 12, Enum.join(reads, "\n")
  end

  defp collect(acc) do
    receive do
      msg -> collect([msg | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
