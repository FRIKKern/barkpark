defmodule Barkpark.Search.RulesImportTest do
  @moduledoc """
  #23006 [1] — synonyms and decompound rules import from a CSV or JSON file per
  search surface. [2] — a 77-synonym, 26-rule list imports into a test workspace
  and answers queries.

  The 77 + 26 list is SYNTHETIC (`test/fixtures/search/`): no Relewise export
  is in the repository, so the fixture has the same counts and shape, with
  made-up Norwegian words.
  """
  use Barkpark.DataCase, async: true

  import Barkpark.TenancyFixtures

  alias Barkpark.Content
  alias Barkpark.Search.{RulesImport, SurfaceConfigs, Synonyms}

  @ds "rules-import-test"
  @fixture Path.expand(
             "../../fixtures/search/synthetic_rules_77_synonyms_26_decompounds.csv",
             __DIR__
           )

  setup do
    ws = create_workspace!()
    proj = create_project!(ws)
    %{ws: ws, scope: [workspace_id: ws.id, project_id: proj.id]}
  end

  defp kinds(surface, ws) do
    Synonyms.list(surface, @ds, ws.id) |> Enum.frequencies_by(& &1.kind)
  end

  describe "CSV" do
    test "imports synonyms and decompound rules into one surface", %{ws: ws} do
      csv = """
      kind,from,to
      one_way,Roman,bok
      alt,krim,krimroman
      decompound,barnebok,barne+bok
      decompound,lydbok,"lyd bok"
      """

      assert {:ok, %{synonyms: 2, decompounds: 2, created: 4, unchanged: 0}} =
               RulesImport.run("documents", @ds, "csv", csv, ws.id)

      rows = Synonyms.list("documents", @ds, ws.id)
      assert %{from: "roman", to: "bok", kind: "one_way"} = Enum.find(rows, &(&1.from == "roman"))
      assert %{kind: "alt_correction"} = Enum.find(rows, &(&1.from == "krim"))
      assert %{to: "lyd bok", kind: "decompound"} = Enum.find(rows, &(&1.from == "lydbok"))
      assert kinds("media", ws) == %{}
    end

    test "reads ; as the separator, any column order, CRLF, a BOM and quoted fields", %{ws: ws} do
      csv =
        "﻿from;kind;to\r\n\"sci;fi\";one_way;\"science \"\"fiction\"\"\"\r\nkokebok;decompound;koke+bok\r\n"

      assert {:ok, %{synonyms: 1, decompounds: 1}} =
               RulesImport.run("media", @ds, "csv", csv, ws.id)

      assert Enum.any?(Synonyms.list("media", @ds, ws.id), &(&1.to == ~s(science "fiction")))
    end

    test "one bad row writes nothing, and every problem names its line", %{ws: ws} do
      csv = """
      kind,from,to
      one_way,roman,bok
      sideways,a,b
      decompound,barnebok,bok
      one_way,,bok
      """

      assert {:error, problems} = RulesImport.run("documents", @ds, "csv", csv, ws.id)

      assert problems == [
               %{row: 3, message: "kind must be one_way, alt_correction or decompound"},
               %{row: 4, message: "a compound needs at least two parts"},
               %{row: 5, message: "from is required"}
             ]

      assert Synonyms.list("documents", @ds, ws.id) == []
    end

    test "refuses a file without the header, an open quote, or no rows", %{ws: ws} do
      assert {:error, [%{row: 1}]} =
               RulesImport.run("documents", @ds, "csv", "a,b,c\nx,y,z\n", ws.id)

      assert {:error, [%{row: 2, message: "a quoted field is not closed"}]} =
               RulesImport.run(
                 "documents",
                 @ds,
                 "csv",
                 "kind,from,to\none_way,\"open,bok\n",
                 ws.id
               )

      assert {:error, [%{message: "the file holds no rules"}]} =
               RulesImport.run("documents", @ds, "csv", "kind,from,to\n", ws.id)
    end
  end

  describe "limits" do
    test "a file over 2,000,000 bytes is refused before it is read", %{ws: ws} do
      csv = "kind,from,to\n" <> String.duplicate("one_way,roman,bok\n", 120_000)
      assert byte_size(csv) > 2_000_000

      assert {:error, [%{row: nil, message: "the file is larger than 2000000 bytes"}]} =
               RulesImport.run("documents", @ds, "csv", csv, ws.id)

      json =
        ~s({"synonyms": [{"from": "a", "to": ") <> String.duplicate("b", 2_000_000) <> ~s("}]})

      assert {:error, [%{message: "the file is larger than 2000000 bytes"}]} =
               RulesImport.run("documents", @ds, "json", json, ws.id)

      assert Synonyms.list("documents", @ds, ws.id) == []
    end

    test "CSV stops at the first row past 5,000 and names its line", %{ws: ws} do
      rows = for i <- 1..5_001, do: "one_way,ord#{i},bok\n"
      csv = IO.iodata_to_binary(["kind,from,to\n" | rows])

      assert {:error, [%{row: 5_002, message: "at most 5000 rows per import"}]} =
               RulesImport.run("documents", @ds, "csv", csv, ws.id)

      ok = IO.iodata_to_binary(["kind,from,to\n" | Enum.take(rows, 5_000)])
      assert {:ok, {:ok, entries}} = {:ok, RulesImport.parse("csv", ok)}
      assert length(entries) == 5_000
      assert Synonyms.list("documents", @ds, ws.id) == []
    end

    test "JSON with more than 5,000 rules is refused", %{ws: ws} do
      json =
        Jason.encode!(%{"synonyms" => for(i <- 1..5_001, do: %{"from" => "o#{i}", "to" => "b"})})

      assert {:error, [%{message: "at most 5000 rows per import"}]} =
               RulesImport.run("documents", @ds, "json", json, ws.id)
    end

    test "a field longer than 256 characters is refused", %{ws: ws} do
      long = String.duplicate("a", 257)

      csv =
        "kind,from,to\none_way,roman,bok\none_way,#{long},bok\ndecompound,barnebok,barne+#{long}\n"

      assert {:error, problems} = RulesImport.run("documents", @ds, "csv", csv, ws.id)

      assert problems == [
               %{row: 3, message: "from is longer than 256 characters"},
               %{row: 4, message: "to is longer than 256 characters"}
             ]

      json = Jason.encode!(%{"decompounds" => [%{"compound" => "x", "parts" => ["a", long]}]})

      assert {:error, [%{row: "decompounds[1]", message: "to is longer than 256 characters"}]} =
               RulesImport.run("documents", @ds, "json", json, ws.id)

      assert Synonyms.list("documents", @ds, ws.id) == []
    end
  end

  test "a CSV problem names the line its record starts on, after a multiline field", %{ws: ws} do
    csv = """
    kind,from,to
    one_way,roman,"bok
    med to
    linjer"
    sideways,a,b
    one_way,"x
    y",
    """

    assert {:error, problems} = RulesImport.run("documents", @ds, "csv", csv, ws.id)

    assert problems == [
             %{row: 5, message: "kind must be one_way, alt_correction or decompound"},
             %{row: 6, message: "to is required"}
           ]

    assert Synonyms.list("documents", @ds, ws.id) == []
  end

  describe "JSON" do
    test "imports synonyms, a list of targets and decompound rules", %{ws: ws} do
      json =
        Jason.encode!(%{
          "synonyms" => [
            %{"from" => "roman", "to" => "bok"},
            %{"from" => "krim", "to" => ["thriller", "spenning"], "kind" => "alt_correction"}
          ],
          "decompounds" => [%{"compound" => "krimroman", "parts" => ["krim", "roman"]}]
        })

      assert {:ok, %{synonyms: 3, decompounds: 1, created: 4}} =
               RulesImport.run("media", @ds, "json", json, ws.id)

      assert kinds("media", ws) == %{"one_way" => 1, "alt_correction" => 2, "decompound" => 1}
    end

    test "names the list and position of a bad entry", %{ws: ws} do
      json =
        Jason.encode!(%{
          "synonyms" => [%{"from" => "a", "to" => "b"}, "nope", %{"from" => "x", "to" => "x"}],
          "decompounds" => [%{"compound" => "barnebok", "parts" => ["barne"]}]
        })

      assert {:error, problems} = RulesImport.run("documents", @ds, "json", json, ws.id)

      assert problems == [
               %{row: "synonyms[2]", message: "a rule must be an object"},
               %{row: "synonyms[3]", message: "from and to are the same"},
               %{row: "decompounds[1]", message: "a compound needs at least two parts"}
             ]

      assert Synonyms.list("documents", @ds, ws.id) == []
    end

    test "an empty or non-string target list rolls back the valid rows too", %{ws: ws} do
      json =
        Jason.encode!(%{
          "synonyms" => [
            %{"from" => "roman", "to" => "bok"},
            %{"from" => "krim", "to" => []},
            %{"from" => "thriller", "to" => ["spenning", 7]},
            %{"from" => "lyd", "to" => ["lydbok"]}
          ],
          "decompounds" => [
            %{"compound" => "barnebok", "parts" => ["barne", "bok"]},
            %{"compound" => "kokebok", "parts" => ["koke", 1, "bok"]},
            %{"compound" => "lydbok", "parts" => ["lyd", nil, "bok"]},
            %{"compound" => "hagebok", "parts" => []}
          ]
        })

      assert {:error, problems} = RulesImport.run("documents", @ds, "json", json, ws.id)

      assert problems == [
               %{row: "synonyms[2]", message: "to must not be an empty list"},
               %{row: "synonyms[3]", message: "every to must be a string"},
               %{row: "decompounds[2]", message: "each part must be a string"},
               %{row: "decompounds[3]", message: "each part must be a string"},
               %{row: "decompounds[4]", message: "a compound needs at least two parts"}
             ]

      assert Synonyms.list("documents", @ds, ws.id) == []
    end

    test "refuses malformed JSON, the wrong shape and an unknown format", %{ws: ws} do
      assert {:error, [%{message: "not valid JSON" <> _}]} =
               RulesImport.run("documents", @ds, "json", "{nope", ws.id)

      assert {:error, [%{message: ~s(JSON must be an object) <> _}]} =
               RulesImport.run("documents", @ds, "json", "[1,2]", ws.id)

      assert {:error, [%{message: "synonyms must be a list"}]} =
               RulesImport.run("documents", @ds, "json", ~s({"synonyms": {}}), ws.id)

      assert {:error, [%{message: "format must be csv or json"}]} =
               RulesImport.run("documents", @ds, "xml", "<a/>", ws.id)

      assert {:error, [%{message: "content must be the file's text"}]} =
               RulesImport.run("documents", @ds, "csv", nil, ws.id)
    end
  end

  test "importing the same file again changes nothing", %{ws: ws} do
    csv = "kind,from,to\none_way,roman,bok\ndecompound,barnebok,barne+bok\none_way,roman,bok\n"

    assert {:ok, %{created: 2, unchanged: 0}} =
             RulesImport.run("documents", @ds, "csv", csv, ws.id)

    assert {:ok, %{created: 0, unchanged: 2}} =
             RulesImport.run("documents", @ds, "csv", csv, ws.id)

    assert length(Synonyms.list("documents", @ds, ws.id)) == 2
  end

  test "rows land in the caller's workspace only", %{ws: ws} do
    other = create_workspace!()
    csv = "kind,from,to\ndecompound,barnebok,barne+bok\n"

    assert {:ok, _} = RulesImport.run("documents", @ds, "csv", csv, ws.id)
    assert Synonyms.list("documents", @ds, other.id) == []
    assert Synonyms.list("documents", @ds, nil) == []
  end

  test "JSON decompound rejects joined parts exceeding 256 characters atomically", %{ws: ws} do
    p1 = String.duplicate("a", 128)
    p2 = String.duplicate("b", 129)

    json =
      Jason.encode!(%{
        "synonyms" => [%{"kind" => "one_way", "from" => "valid", "to" => "ok"}],
        "decompounds" => [%{"compound" => "longword", "parts" => [p1, p2]}]
      })

    assert {:error, problems} =
             RulesImport.run("documents", @ds, "json", json, ws.id)

    assert Enum.any?(problems, &(&1.message =~ "256"))
    assert Synonyms.list("documents", @ds, ws.id) == []
  end

  test "JSON decompound with separator inside a part canonicalizes and reimports idempotently",
       %{ws: ws} do
    json =
      Jason.encode!(%{
        "decompounds" => [%{"compound" => "barnebokhandel", "parts" => ["barne+bok", "handel"]}]
      })

    assert {:ok, %{decompounds: 1, created: 1, unchanged: 0}} =
             RulesImport.run("documents", @ds, "json", json, ws.id)

    assert {:ok, %{decompounds: 1, created: 0, unchanged: 1}} =
             RulesImport.run("documents", @ds, "json", json, ws.id)
  end

  describe "the 77 + 26 list (synthetic fixture)" do
    setup %{scope: scope} do
      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => "book",
            "title" => "Book",
            "visibility" => "public",
            "fields" => [
              %{"name" => "displayName", "type" => "string"},
              %{"name" => "Description", "type" => "string"}
            ]
          },
          @ds,
          scope
        )

      for {id, title, description} <- [
            {"barnebok", "Vinterlesing", "En barnebok om snø."},
            {"fjelltur", "Høyt og lavt", "Den beste fjellturen er en fjelltur i mai."},
            {"kokebok", "Fra kjøkkenet", "En kokebok med gryter."}
          ] do
        content = %{"displayName" => title, "Description" => description}

        {:ok, _} =
          Content.create_document("book", %{"doc_id" => id, "content" => content}, @ds, scope)

        {:ok, _} = Content.publish_document(id, "book", @ds, scope)
      end

      :ok
    end

    defp ids(q, scope) do
      {hits, _total, _meta} = Content.search_documents(q, @ds, [type: "book"] ++ scope)
      Enum.map(hits, & &1.doc_id)
    end

    test "CSV: all 103 rows import into the documents surface and answer queries",
         %{ws: ws, scope: scope} do
      csv = File.read!(@fixture)

      assert {:ok, %{synonyms: 77, decompounds: 26, created: 103, unchanged: 0}} =
               RulesImport.run("documents", @ds, "csv", csv, ws.id)

      assert %{"decompound" => 26} = counts = kinds("documents", ws)
      assert counts["one_way"] + counts["alt_correction"] == 77

      refute "barnebok" in ids("bok", scope)
      {:ok, _} = SurfaceConfigs.upsert("documents", @ds, %{"decompound" => true}, ws.id)
      assert "barnebok" in ids("bok", scope)
      assert "fjelltur" in ids("tur", scope)
      assert "kokebok" in ids("koke", scope)

      # A one_way synonym from the same file: `oppskrift` also searches `kokebok`.
      assert "kokebok" in ids("oppskrift", scope)
    end

    test "JSON: the same list imports into the media surface, not documents", %{ws: ws} do
      [_header | lines] = @fixture |> File.read!() |> String.split("\n", trim: true)

      {decs, syns} =
        lines
        |> Enum.map(&String.split(&1, ",", parts: 3))
        |> Enum.split_with(fn [kind | _] -> kind == "decompound" end)

      json =
        Jason.encode!(%{
          "synonyms" =>
            for([kind, from, to] <- syns, do: %{"kind" => kind, "from" => from, "to" => to}),
          "decompounds" =>
            for(
              [_, compound, parts] <- decs,
              do: %{"compound" => compound, "parts" => String.trim(parts, ~s("))}
            )
        })

      assert {:ok, %{synonyms: 77, decompounds: 26, created: 103}} =
               RulesImport.run("media", @ds, "json", json, ws.id)

      assert kinds("documents", ws) == %{}
      assert map_size(kinds("media", ws)) == 3
    end
  end
end
