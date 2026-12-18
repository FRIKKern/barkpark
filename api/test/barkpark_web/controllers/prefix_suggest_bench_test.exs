defmodule BarkparkWeb.PrefixSuggestBenchTest do
  @moduledoc """
  Latency of `GET /w/:ws/p/:project/v1/data/suggest/:dataset` over 30,000
  published books (task-80c016030f4a4657, #23007: p95 under 50 ms).

  The books are synthetic: a title of two words from small Norwegian word
  lists and a number, one or two contributors from 60 first and 70 last
  names, a series from 40 names, some hyphenated as `Harry-Hole` (one book
  in four has none), and a 2,600 character description that does not compress, so each row's content is
  stored out of line (TOAST) as a real product's is. Each request goes through the router, the
  pipeline, the controller and the database, as a site's public-read token
  on the scoped URL sends it, without `if-none-match` (no 304 short cut).
  The keystrokes are what a reader types: each prefix of a title, a name and
  a series, a few two-letter openings and a miss.

  Prints p50/p95/p99 of the request time and of the `server-timing` the
  controller reports, and asserts the request p95 is under 50 ms. A fast
  answer that is empty proves nothing, so it also asserts that every field
  (title, contributor, series) suggests on many keystrokes, and names known
  hits the corpus must give. Excluded by default. Run:

      mix test --include suggest_bench test/barkpark_web/controllers/prefix_suggest_bench_test.exs
  """
  use BarkparkWeb.ConnCase, async: false
  import Barkpark.RateLimiterSandbox
  setup :reset_rate_limiter!

  alias Barkpark.{Auth, Content, Repo, Tenancy}

  @moduletag :suggest_bench
  @moduletag timeout: 1_800_000
  @moduletag ownership_timeout: 1_800_000

  @dataset "suggest_bench"
  @books 30_000
  @rounds 5

  @title_a ~w(Mørkets Sommerens Vinterens Havets Fjellets Byens Skogens Nattens Lysets Stillhetens
              Kongens Dronningens Ulvens Ravnens Snøens Stormens Elvens Øyas Hjertets Sannhetens
              Harry Hemmelige Siste Første Blodige Glemte Tapte Ville Stille Kalde Varme Røde Blå)
  @title_b ~w(hus vei sang bok reise hemmelighet arv sønn datter fortelling skygge spor gåte drøm
              brev minne løfte kamp flukt time stund vakt port grense)
  @first ~w(Jo Anne Karl Lars Ingrid Kari Ole Nina Per Liv Harald Sigrid Tor Hanne Erik Marit
            Knut Tone Arne Silje Bjørn Heidi Geir Line Rune Mette Svein Hilde Trond Eva Jon Ida
            Odd Berit Kjell Randi Stein Grete Leif Turid Morten Siri Helge Unni Dag Wenche Rolf
            Astrid Finn Gro Nils Bente Pål Elin Even Toril Frode Ragnhild Harriet Sverre)
  @last ~w(Nesbø Holt Hansen Johansen Olsen Larsen Andersen Pedersen Nilsen Kristiansen Jensen
           Karlsen Johnsen Pettersen Eriksen Berg Haugen Hagen Johannessen Andreassen Jacobsen
           Dahl Jørgensen Halvorsen Henriksen Lund Sørensen Jakobsen Moen Gundersen Iversen
           Strand Solberg Svendsen Eide Knutsen Martinsen Paulsen Bakken Kristoffersen Mathisen
           Lie Amundsen Nguyen Rasmussen Ali Lunde Solheim Berge Moe Nygård Bakke Kristensen
           Fredriksen Holm Lien Hauge Christensen Andresen Nielsen Knudsen Evensen Sæther Aas
           Myhre Hanssen Ahmed Haugland)
  @series ~w(Harry-Hole Hanne-Wilhelmsen Varg-Veum Cato-Isaksen William-Wisting Kongeriket
             Skammens Ulvesagaen Isfolket Sagaen Nordlys Fjordsaga Kystserien Fjellserien
             Byserien Ravnesagaen Stormserien Elveserien Vinterserien Sommerserien Krimserien
             Detektivbyrå Lysbringer Mørkeskog Draumkvedet Havgapet Sølvskogen Gullbyen
             Jernvinter Kobberhjertet Steinriket Glassbyen Skyggeland Vindrosa Snøkrystall
             Månefolket Solgudinnen Tidsreisen Dragefjell Trollskogen)

  @keystrokes [
    "h",
    "ha",
    "har",
    "harr",
    "harry",
    "s",
    "so",
    "som",
    "somm",
    "somme",
    "sommer",
    "j",
    "jo",
    "jo n",
    "jo ne",
    "jo nes",
    "jo nesb",
    "v",
    "va",
    "var",
    "varg",
    "varg v",
    "varg ve",
    "k",
    "kr",
    "kri",
    "krim",
    "krims",
    "sk",
    "ske",
    "skje",
    "m",
    "mø",
    "mør",
    "mørk",
    "ingrid b",
    "hemm",
    "hemmel",
    "isf",
    "isfolk",
    "ul",
    "ulv",
    "ulve",
    "be",
    "st",
    "ka",
    "zq",
    "zzq",
    "zzqx"
  ]

  setup do
    {:ok, ws} = Tenancy.create_workspace(%{slug: "suggest-bench", name: "Suggest bench"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "site", name: "Site"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "book",
          "title" => "Book",
          "visibility" => "public",
          "fields" => [
            %{"name" => "displayName", "type" => "string", "search" => "title"},
            %{
              "name" => "Contributors",
              "type" => "array",
              "of" => [%{"type" => "string"}],
              "search" => "author"
            },
            %{"name" => "Series", "type" => "string", "search" => "series"},
            %{"name" => "description", "type" => "text"}
          ]
        },
        @dataset,
        scope
      )

    {:ok, _} = Content.create_document("book", %{"_id" => "template"}, @dataset, scope)
    {:ok, _} = Content.publish_document("template", "book", @dataset, scope)
    t0 = System.monotonic_time(:millisecond)
    seed!()
    seed_ms = System.monotonic_time(:millisecond) - t0

    token = "suggest-bench-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(token, "site", @dataset, ["public-read"], ws.id)
    {:ok, token: token, seed_ms: seed_ms}
  end

  # One INSERT ... SELECT, through the documents triggers (the search slots
  # and vectors are filled as for any write), then ANALYZE.
  defp seed! do
    Repo.query!(
      """
      INSERT INTO documents (id, doc_id, type, dataset, title, status, content, inserted_at,
                             updated_at, rev, workspace_id, project_id, dataset_id, scope_source)
      SELECT gen_random_uuid(), 'b' || g, t.type, t.dataset, '', t.status,
             jsonb_build_object(
               'displayName', ($3::text[])[1 + g % cardinality($3::text[])] || ' ' ||
                              ($4::text[])[1 + (g / 7) % cardinality($4::text[])] || ' ' || g,
               'Contributors',
                 CASE WHEN g % 5 = 0
                   THEN jsonb_build_array(
                     ($5::text[])[1 + g % cardinality($5::text[])] || ' ' ||
                       ($6::text[])[1 + (g / 3) % cardinality($6::text[])],
                     ($5::text[])[1 + (g / 11) % cardinality($5::text[])] || ' ' ||
                       ($6::text[])[1 + (g / 13) % cardinality($6::text[])])
                   ELSE jsonb_build_array(
                     ($5::text[])[1 + g % cardinality($5::text[])] || ' ' ||
                       ($6::text[])[1 + (g / 3) % cardinality($6::text[])])
                 END,
               'description', 'En fortelling om ' || g || ': ' || (
                 SELECT string_agg(md5(g::text || '-' || i), ' ')
                 FROM generate_series(1, 80) AS i)
             )
             || CASE WHEN g % 4 = 0 THEN '{}'::jsonb
                     ELSE jsonb_build_object('Series',
                       ($7::text[])[1 + (g / 5) % cardinality($7::text[])]) END,
             now(), now(), md5(g::text),
             t.workspace_id, t.project_id, t.dataset_id, t.scope_source
      FROM documents t, generate_series(1, $1::int) AS g
      WHERE t.doc_id = 'template' AND t.dataset = $2
      """,
      [@books, @dataset, @title_a, @title_b, @first, @last, @series],
      timeout: :infinity
    )

    Repo.query!("ANALYZE documents")
  end

  test "p95 under 50 ms over 30,000 published books", %{token: token, seed_ms: seed_ms} do
    %{rows: [[published]]} =
      Repo.query!(
        "SELECT count(*) FROM documents WHERE dataset = $1 AND type = 'book' " <>
          "AND doc_id NOT LIKE 'drafts.%'",
        [@dataset]
      )

    assert published >= @books

    # Warm the caches once; the warm-up is not counted.
    for q <- @keystrokes, do: request(token, q)

    samples =
      for _ <- 1..@rounds, q <- @keystrokes do
        reset!()
        request(token, q)
      end

    for {_, status, _, _, _} <- samples, do: assert(status == 200)

    total = Enum.map(samples, fn {_, _, us, _, _} -> us / 1000 end)
    server = Enum.map(samples, fn {_, _, _, ms, _} -> ms end)
    hits = Enum.count(samples, fn {_, _, _, _, result} -> result != [] end)

    # Requests with at least one suggestion of each field.
    field_hits =
      Map.new(~w(title contributor series), fn field ->
        {field,
         Enum.count(samples, fn {_, _, _, _, result} ->
           Enum.any?(result, &(&1["field"] == field))
         end)}
      end)

    IO.puts("""

    suggest over #{published} published books (seeded in #{seed_ms} ms);
    #{length(samples)} requests (#{length(@keystrokes)} keystrokes x #{@rounds}), #{hits} with suggestions
    requests with a suggestion per field: #{inspect(field_hits)}
    | measure | p50 | p95 | p99 | max |
    |---|---|---|---|---|
    | request (router + pipeline + controller), ms | #{pct(total, 50)} | #{pct(total, 95)} | #{pct(total, 99)} | #{Float.round(Enum.max(total), 1)} |
    | server-timing (controller), ms | #{pct(server, 50)} | #{pct(server, 95)} | #{pct(server, 99)} | #{Float.round(Enum.max(server), 1)} |
    """)

    slowest =
      samples
      |> Enum.group_by(fn {q, _, _, _, _} -> q end, fn {_, _, us, _, _} -> us / 1000 end)
      |> Enum.map(fn {q, ms} -> {q, pct(ms, 50)} end)
      |> Enum.sort_by(&(-elem(&1, 1)))
      |> Enum.take(8)

    IO.puts("slowest keystrokes (median ms): " <> inspect(slowest))

    empty = for {q, _, _, _, []} <- samples, uniq: true, do: q
    IO.puts("keystrokes with no suggestion: " <> inspect(empty))

    answers = Map.new(samples, fn {q, _, _, _, result} -> {q, result} end)

    for q <- ["harry", "jo nes", "varg ve", "isfolk", "krims", "ingrid b"] do
      IO.puts("#{q} -> " <> inspect(Enum.map(answers[q], &{&1["field"], &1["text"], &1["id"]})))
    end

    # Every field suggests, on a good share of the keystrokes.
    for {field, n} <- field_hits, do: assert(n >= 5 * @rounds, "#{field}: #{n}")

    # Known hits of the seeded corpus, one or more per field.
    has = fn q, field, pred ->
      Enum.any?(answers[q], &(&1["field"] == field and pred.(&1["text"])))
    end

    assert has.("harry", "title", &String.starts_with?(&1, "Harry "))
    assert has.("harry", "series", &(&1 == "Harry-Hole"))
    assert has.("varg ve", "series", &(&1 == "Varg-Veum"))
    assert has.("isfolk", "series", &(&1 == "Isfolket"))
    assert has.("krims", "series", &(&1 == "Krimserien"))
    assert has.("jo nes", "contributor", &(&1 == "Jo Nesbø"))
    assert has.("ingrid b", "contributor", &String.starts_with?(&1, "Ingrid B"))
    assert has.("mørk", "title", &String.starts_with?(&1, "Mørkets "))
    assert answers["zzqx"] == []

    assert pct(total, 95) < 50.0
  end

  defp request(token, q) do
    {us, conn} =
      :timer.tc(fn ->
        scoped_conn()
        |> put_req_header("authorization", "Bearer " <> token)
        |> get("/w/suggest-bench/p/site/v1/data/suggest/#{@dataset}", q: q)
      end)

    ms =
      case get_resp_header(conn, "server-timing") do
        ["suggest;dur=" <> d] -> String.to_float(d)
        _ -> -1.0
      end

    {q, conn.status, us, ms, conn.resp_body |> Jason.decode!() |> Map.fetch!("result")}
  end

  defp pct(values, p) do
    sorted = Enum.sort(values)
    idx = min(length(sorted) - 1, max(0, ceil(p / 100 * length(sorted)) - 1))
    Float.round(Enum.at(sorted, idx) * 1.0, 1)
  end
end
