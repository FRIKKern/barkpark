defmodule Barkpark.Search.TextConfigTest do
  @moduledoc """
  gh-23003: the full-text language is set per dataset, `english` by default.
  With `norwegian`, every weighted field is folded (æ/ø/å) and stemmed in
  Norwegian, the query the same way, and changing the setting reindexes the
  dataset in batches.
  """
  use Barkpark.DataCase, async: true

  import Barkpark.TenancyFixtures

  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Repo
  alias Barkpark.Search.{TextConfig, TextConfigReindex}

  @admin %CallerContext{principal_type: :api_token, is_admin: true}

  @fields [
    %{"name" => "author", "type" => "string"},
    %{"name" => "category", "type" => "string"},
    %{"name" => "body", "type" => "text"},
    %{"name" => "notes", "type" => "text", "private" => true}
  ]

  defp scope! do
    ws = create_workspace!()
    proj = create_project!(ws)
    [workspace_id: ws.id, project_id: proj.id]
  end

  # A dataset with a public `book` schema; returns its datasets row id.
  defp dataset!(scope, ds) do
    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "book", "title" => "Book", "visibility" => "public", "fields" => @fields},
        ds,
        scope
      )

    %{rows: [[id]]} =
      Repo.query!(
        "SELECT id::text FROM datasets WHERE project_id = $1::text::uuid AND slug = $2",
        [scope[:project_id], ds]
      )

    id
  end

  defp doc!(scope, ds, id, content) do
    {:ok, _} =
      Content.create_document(
        "book",
        Map.merge(%{"doc_id" => id, "title" => "Memo #{id}"}, content),
        ds,
        scope
      )

    {:ok, _} = Content.publish_document(id, "book", ds, scope)
  end

  defp norwegian!(dataset_id) do
    {:ok, _} = TextConfig.put(dataset_id, "norwegian")
    TextConfigReindex.run(dataset_id)
  end

  defp count(scope, ds, q, ctx \\ @admin) do
    {_hits, n, _} = Content.search_documents(q, ds, [caller_context: ctx] ++ scope)
    n
  end

  defp ids(scope, ds, q, ctx \\ @admin) do
    {hits, _n, _} = Content.search_documents(q, ds, [caller_context: ctx] ++ scope)
    hits |> Enum.map(& &1.doc_id) |> Enum.sort()
  end

  defp vector_holds?(column, doc_id, ds, weights, config, word) do
    %{rows: [[held]]} =
      Repo.query!(
        """
        SELECT coalesce(ts_filter(#{column}, $3::"char"[]) @@ to_tsquery($4::text::regconfig, $5), false)
        FROM documents WHERE doc_id = $1 AND dataset = $2
        """,
        [doc_id, ds, weights, config, word]
      )

    held
  end

  describe "[0] the setting is per dataset, and the default is unchanged" do
    test "a new dataset is english, with no language vector" do
      scope = scope!()
      id = dataset!(scope, "tc-default")
      doc!(scope, "tc-default", "b1", %{"body" => "en bok"})

      assert TextConfig.get(id) == "english"

      assert %{rows: [[nil]]} =
               Repo.query!(
                 "SELECT search_vector_lang FROM documents WHERE doc_id = 'b1' AND dataset = 'tc-default'"
               )

      # English search as before: the stem of "bøkene" is not "bok".
      assert count(scope, "tc-default", "bok") == 1
      assert count(scope, "tc-default", "bøkene") == 0
    end

    test "only a value on the allowlist is accepted, by the code and by the database" do
      scope = scope!()
      id = dataset!(scope, "tc-allow")

      assert TextConfig.put(id, "german") == {:error, :invalid_config}
      assert TextConfig.put(id, "english'; DROP TABLE documents; --") == {:error, :invalid_config}
      assert TextConfig.put(Ecto.UUID.generate(), "norwegian") == {:error, :not_found}

      assert_raise Postgrex.Error, ~r/datasets_search_config_check/, fn ->
        Repo.query!("UPDATE datasets SET search_config = 'german' WHERE id = $1::text::uuid", [id])
      end

      assert {:ok, %{from: "english", to: "norwegian"}} = TextConfig.put(id, "norwegian")
      assert TextConfig.get(id) == "norwegian"
    end

    test "two datasets of one project search in their own language" do
      scope = scope!()
      en = dataset!(scope, "tc-en")
      no = dataset!(scope, "tc-no")
      norwegian!(no)

      for ds <- ["tc-en", "tc-no"], do: doc!(scope, ds, "b1", %{"body" => "en bok om romaner"})

      assert TextConfig.get(en) == "english"
      assert ids(scope, "tc-no", "bøkene") == ["b1"]
      assert count(scope, "tc-en", "bøkene") == 0
    end
  end

  describe "[1] with norwegian, 'bøkene' finds 'bok' and 'romaner' finds 'roman'" do
    test "the stemmed, folded query meets the stemmed, folded document" do
      scope = scope!()
      norwegian!(dataset!(scope, "tc-nb"))

      doc!(scope, "tc-nb", "bok", %{"body" => "Dette er en bok."})
      doc!(scope, "tc-nb", "roman", %{"body" => "En roman fra Bergen."})
      doc!(scope, "tc-nb", "other", %{"body" => "Noe helt annet."})

      assert ids(scope, "tc-nb", "bøkene") == ["bok"]
      assert ids(scope, "tc-nb", "romaner") == ["roman"]
      # The other way round, and as a non-admin reader of the public index.
      assert ids(scope, "tc-nb", "bok", CallerContext.anonymous()) == ["bok"]
      assert ids(scope, "tc-nb", "romanene", CallerContext.anonymous()) == ["roman"]
    end
  end

  describe "[2] folding applies to title, author, category and body" do
    setup do
      scope = scope!()
      en = dataset!(scope, "tc-fold-en")
      no = dataset!(scope, "tc-fold-no")
      norwegian!(no)

      content = %{
        "title" => "Blåbær",
        "author" => "Jo Nesbø",
        "category" => "Økonomi",
        "body" => "Kjærlighet på pinne"
      }

      for ds <- ["tc-fold-en", "tc-fold-no"], do: doc!(scope, ds, "f1", content)
      %{scope: scope, en: en, no: no}
    end

    test "each field lands folded, at its own weight, in the language vector" do
      for {weight, word} <- [
            {"A", "blabaer"},
            {"B", "nesbo"},
            {"B", "okonomi"},
            {"D", "kjaerlighet"}
          ] do
        assert vector_holds?(
                 "search_vector_lang",
                 "f1",
                 "tc-fold-no",
                 [weight],
                 "norwegian",
                 word
               ),
               "#{word} not folded at weight #{weight}"
      end

      # The unfolded spelling is not in it: folding ran before stemming.
      for word <- ~w(nesbø økonomi kjærlighet) do
        refute vector_holds?(
                 "search_vector_lang",
                 "f1",
                 "tc-fold-no",
                 ~w(A B C D),
                 "norwegian",
                 word
               )
      end
    end

    test "the english dataset keeps its unfolded search_vector and no language vector" do
      assert vector_holds?("search_vector", "f1", "tc-fold-en", ["B"], "english", "nesbø")
      refute vector_holds?("search_vector", "f1", "tc-fold-en", ["B"], "english", "nesbo")

      assert %{rows: [[nil]]} =
               Repo.query!(
                 "SELECT search_vector_lang FROM documents WHERE doc_id = 'f1' AND dataset = 'tc-fold-en'"
               )
    end

    test "inflected forms find each field through the search", %{scope: scope} do
      # økonomien -> okonomi (category), kjærligheten -> kjaer (body),
      # nesbøs -> nesbo (author), blåbærene -> blaba (title).
      for q <- ~w(økonomien kjærligheten nesbøs blåbærene) do
        assert ids(scope, "tc-fold-no", q) == ["f1"], "#{q} missed"
      end

      assert count(scope, "tc-fold-en", "kjærligheten") == 0

      # A quoted phrase is folded before it is stemmed too.
      assert ids(scope, "tc-fold-no", ~s("blåbærene")) == ["f1"]
      assert ids(scope, "tc-fold-no", ~s("kjærligheten på pinne")) == ["f1"]
    end
  end

  describe "the public index of a norwegian dataset" do
    test "is in norwegian and still leaves the private field out" do
      scope = scope!()
      norwegian!(dataset!(scope, "tc-pub"))
      doc!(scope, "tc-pub", "p1", %{"body" => "romaner", "notes" => "hemmelighetene"})

      anon = CallerContext.anonymous()
      assert ids(scope, "tc-pub", "roman", anon) == ["p1"]
      assert count(scope, "tc-pub", "hemmelighet", anon) == 0
      assert count(scope, "tc-pub", "hemmelighet") == 1

      # A writer cannot pick the language of their own document's public vector.
      doc!(scope, "tc-pub", "p2", %{
        "body" => "romaner",
        "notes" => "x",
        "_bp_search_config" => "simple"
      })

      assert ids(scope, "tc-pub", "roman", anon) == ["p1", "p2"]
    end
  end

  describe "[3] the reindex" do
    test "walks the dataset in batches, follows each change, and takes no table lock" do
      scope = scope!()
      id = dataset!(scope, "tc-re")
      for i <- 1..25, do: doc!(scope, "tc-re", "r#{i}", %{"body" => "en bok nummer #{i}"})

      # Rows that are not book documents of this dataset stay as they are.
      other = dataset!(scope, "tc-re-other")
      doc!(scope, "tc-re-other", "o1", %{"body" => "bok"})

      {:ok, %{from: "english"}} = TextConfig.put(id, "norwegian")

      # Before the reindex reaches them, the documents still answer through
      # search_vector.
      assert count(scope, "tc-re", "bok") > 0

      %{rows: [[n]]} =
        Repo.query!("SELECT count(*) FROM documents WHERE dataset_id = $1::text::uuid", [id])

      seen = :counters.new(1, [])

      stats =
        TextConfigReindex.run(id, batch: 10, on_batch: fn b -> :counters.add(seen, 1, b.rows) end)

      assert stats.batches == div(n + 9, 10)
      assert stats.rows == n and stats.written == n
      assert :counters.get(seen, 1) == n
      assert stats.config == "norwegian"
      assert count(scope, "tc-re", "bøkene") == 25

      # Every table lock this transaction took on `documents` (the sandbox
      # holds them until the test ends, so the writes above count too) is one
      # of the three that never block a reader or a writer of another row.
      %{rows: modes} =
        Repo.query!("""
        SELECT DISTINCT mode FROM pg_locks
        WHERE pid = pg_backend_pid() AND relation = 'documents'::regclass
        """)

      assert "RowExclusiveLock" in List.flatten(modes)
      assert List.flatten(modes) -- ~w(AccessShareLock RowShareLock RowExclusiveLock) == []

      assert %{rows: [[0]]} =
               Repo.query!(
                 "SELECT count(*) FROM documents WHERE dataset_id = $1::text::uuid AND search_vector_lang IS NOT NULL",
                 [other]
               )

      # A later write follows the setting through the trigger.
      doc!(scope, "tc-re", "late", %{"body" => "romaner"})
      assert ids(scope, "tc-re", "roman") == ["late"]

      # Back to english: the language vectors are cleared.
      {:ok, %{from: "norwegian", to: "english"}} = TextConfig.put(id, "english")

      %{rows: [[n_now]]} =
        Repo.query!("SELECT count(*) FROM documents WHERE dataset_id = $1::text::uuid", [id])

      back = TextConfigReindex.run(id, batch: 10)
      assert n_now > n and back.written == n_now

      assert %{rows: [[0]]} =
               Repo.query!(
                 "SELECT count(*) FROM documents WHERE dataset_id = $1::text::uuid AND search_vector_lang IS NOT NULL",
                 [id]
               )

      assert count(scope, "tc-re", "bøkene") == 0
      # Nothing left to clear.
      assert TextConfigReindex.run(id, batch: 10).written == 0
    end
  end
end
