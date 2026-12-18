defmodule Barkpark.Search.DecompoundSearchTest do
  @moduledoc """
  #23006 [0] — a query for `bok` matches `barnebok` when decompounding is on.

  The compound sits in the description, not the title: the title arm already
  matches any substring of three letters or more, so only the word index can
  show whether decompounding did the work.
  """
  use Barkpark.DataCase, async: true

  import Barkpark.TenancyFixtures
  import Ecto.Query, only: [from: 2]

  alias Barkpark.Content
  alias Barkpark.Search.{Decompounds, SurfaceConfigs, Synonyms}

  @ds "decompound-search-test"

  setup do
    [a, b] =
      for tag <- ["a", "b"] do
        ws = create_workspace!()
        proj = create_project!(ws)
        scope = [workspace_id: ws.id, project_id: proj.id]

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

        book(scope, "#{tag}-barnebok", "Vinterlesing", "En barnebok om snø og is.")
        book(scope, "#{tag}-krim", "Mørke netter", "En krimroman fra Bergen.")
        book(scope, "#{tag}-annet", "Hagestell", "Råd om roser og busker.")
        %{ws: ws, scope: scope}
      end

    %{a: a, b: b}
  end

  defp book(scope, id, title, description) do
    content = %{"displayName" => title, "Description" => description}

    {:ok, _} =
      Content.create_document("book", %{"doc_id" => id, "content" => content}, @ds, scope)

    {:ok, _} = Content.publish_document(id, "book", @ds, scope)
  end

  defp ids(q, scope) do
    {hits, _total, _meta} = Content.search_documents(q, @ds, [type: "book"] ++ scope)
    Enum.map(hits, & &1.doc_id)
  end

  defp rule(surface, ws, compound, parts) do
    attrs = %{"kind" => "decompound", "from" => compound, "to" => parts}
    {:ok, row} = Synonyms.create(surface, @ds, attrs, ws.id)
    row
  end

  defp decompound(ws, on?) do
    {:ok, _} = SurfaceConfigs.upsert("documents", @ds, %{"decompound" => on?}, ws.id)
  end

  test "with decompounding on, a part finds the compound", %{a: a} do
    rule("documents", a.ws, "barnebok", "barne+bok")
    rule("documents", a.ws, "krimroman", "krim roman")
    decompound(a.ws, true)

    assert "a-barnebok" in ids("bok", a.scope)
    assert "a-barnebok" in ids("barne", a.scope)
    assert "a-krim" in ids("roman", a.scope)
    refute "a-annet" in ids("bok", a.scope)
  end

  test "with decompounding off, the same rule finds nothing", %{a: a} do
    rule("documents", a.ws, "barnebok", "barne+bok")

    refute "a-barnebok" in ids("bok", a.scope)

    decompound(a.ws, true)
    assert "a-barnebok" in ids("bok", a.scope)

    decompound(a.ws, false)
    refute "a-barnebok" in ids("bok", a.scope)
  end

  test "an omitted decompound key keeps the setting", %{a: a} do
    decompound(a.ws, true)
    {:ok, _} = SurfaceConfigs.upsert("documents", @ds, %{"zeroHitStrategy" => "none"}, a.ws.id)
    assert SurfaceConfigs.get("documents", @ds, a.ws.id)["decompound"] == true
  end

  test "an explicit null decompound is refused and keeps the setting", %{a: a} do
    decompound(a.ws, true)

    assert {:error, %Ecto.Changeset{errors: [decompound: {"must be true or false", _}]}} =
             SurfaceConfigs.upsert("documents", @ds, %{"decompound" => nil}, a.ws.id)

    assert SurfaceConfigs.get("documents", @ds, a.ws.id)["decompound"] == true

    # A first write for a surface with no row yet is refused the same way.
    assert {:error, %Ecto.Changeset{}} =
             SurfaceConfigs.upsert("media", @ds, %{"decompound" => nil}, a.ws.id)

    {:ok, _} = SurfaceConfigs.upsert("documents", @ds, %{}, a.ws.id)
    assert SurfaceConfigs.get("documents", @ds, a.ws.id)["decompound"] == true
  end

  test "another workspace's rule does not apply", %{a: a, b: b} do
    rule("documents", a.ws, "barnebok", "barne+bok")
    decompound(a.ws, true)
    decompound(b.ws, true)

    assert "a-barnebok" in ids("bok", a.scope)
    refute "b-barnebok" in ids("bok", b.scope)
  end

  test "a rule on another surface does not apply", %{a: a} do
    rule("media", a.ws, "barnebok", "barne+bok")
    decompound(a.ws, true)

    refute "a-barnebok" in ids("bok", a.scope)
  end

  test "a disabled rule does not apply", %{a: a} do
    row = rule("documents", a.ws, "barnebok", "barne+bok")

    Barkpark.Repo.update_all(from(s in Barkpark.Search.Synonym, where: s.id == ^row.id),
      set: [enabled: false]
    )

    decompound(a.ws, true)

    refute "a-barnebok" in ids("bok", a.scope)
  end

  test "a decompound rule is neither a synonym nor a correction", %{a: a} do
    rule("documents", a.ws, "barnebok", "barne+bok")
    decompound(a.ws, true)

    assert {%{"barnebok" => ["barnebok"]}, nil} =
             Synonyms.expand_terms("documents", @ds, ["barnebok"], a.ws.id)

    assert Synonyms.search_terms("documents", @ds, "barnebok", a.ws.id) == ["barnebok"]
    assert Synonyms.correction_for("documents", @ds, "barnebok", a.ws.id) == nil
    {_hits, _total, meta} = Content.search_documents("bok", @ds, [type: "book"] ++ a.scope)
    assert meta.corrected_to == nil
  end

  test "compounds_for maps each word to the compounds that hold it", %{a: a, b: b} do
    rule("documents", a.ws, "barnebok", "barne bok")
    rule("documents", a.ws, "lydbok", "lyd bok")

    assert Decompounds.compounds_for("documents", @ds, ["Bok", "barne", "is"], a.ws.id) == %{
             "Bok" => ["barnebok", "lydbok"],
             "barne" => ["barnebok"],
             "is" => []
           }

    assert Decompounds.compounds_for("documents", @ds, ["bok"], b.ws.id) == %{"bok" => []}
    assert Decompounds.compounds_for("documents", @ds, ["bok"], nil) == %{"bok" => []}
  end

  describe "a rule must name a compound and two parts" do
    for {from, to, message} <- [
          {"barnebok", "bok", "a compound needs at least two parts"},
          {"barne bok", "barne+bok", "compound must be one word"},
          {"barnebok", "barnebok+bok", "a part cannot be the compound itself"}
        ] do
      test "#{from} = #{to}", %{a: a} do
        attrs = %{"kind" => "decompound", "from" => unquote(from), "to" => unquote(to)}
        assert {:error, cs} = Synonyms.create("documents", @ds, attrs, a.ws.id)
        assert {unquote(message), _} = cs.errors[:from_query]
      end
    end

    test "the parts are stored joined by one space", %{a: a} do
      row = rule("documents", a.ws, "Barnebok", " Barne + BOK ")
      assert %{from: "barnebok", to: "barne bok", kind: "decompound"} = row
    end
  end
end
