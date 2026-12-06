defmodule Barkpark.Content.CodelistsTest do
  use Barkpark.DataCase, async: true

  alias Barkpark.Content.Codelists
  alias Barkpark.Content.Codelists.{Codelist, Translation, Value}

  describe "register/3 + lookup/3 — flat list" do
    test "round-trips a small flat codelist with English-only labels" do
      values = [
        %{code: "A01", translations: [%{language: "eng", label: "By (author)"}]},
        %{code: "A02", translations: [%{language: "eng", label: "With"}]},
        %{code: "B01", translations: [%{language: "eng", label: "Edited by"}]}
      ]

      assert {:ok, %Codelist{}} =
               Codelists.register("onixedit", "onixedit:contributor_role", %{
                 issue: "73",
                 name: "ONIX Contributor Role 73",
                 values: values
               })

      assert %{value: "A01", label: "By (author)", parent_code: nil} =
               Codelists.lookup("onixedit", "onixedit:contributor_role", "A01")

      assert %{value: "B01", label: "Edited by"} =
               Codelists.lookup("onixedit", "onixedit:contributor_role", "B01")

      assert is_nil(Codelists.lookup("onixedit", "onixedit:contributor_role", "ZZ99"))
      assert is_nil(Codelists.lookup("onixedit", "missing-list", "A01"))
    end
  end

  describe "lookup/3 — multi-language fallback" do
    setup do
      {:ok, _} =
        Codelists.register("onixedit", "onixedit:language", %{
          issue: "1",
          values: [
            %{
              code: "nob",
              translations: [
                %{language: "eng", label: "Norwegian Bokmål"},
                %{language: "nob", label: "Norsk bokmål"}
              ]
            },
            %{
              code: "eng",
              translations: [
                %{language: "eng", label: "English"}
              ]
            },
            %{
              code: "fra",
              translations: [
                %{language: "fra", label: "Français"}
              ]
            }
          ]
        })

      :ok
    end

    test "default fallback prefers nob, then eng" do
      # nob entry has both translations; default chain hits nob first
      assert %{label: "Norsk bokmål"} = Codelists.lookup("onixedit", "onixedit:language", "nob")

      # eng entry has only eng; chain falls through to eng
      assert %{label: "English"} = Codelists.lookup("onixedit", "onixedit:language", "eng")
    end

    test "explicit chain overrides defaults" do
      assert %{label: "Norwegian Bokmål"} =
               Codelists.lookup("onixedit", "onixedit:language", "nob", languages: ["eng", "nob"])
    end

    test "no preferred language match falls back to any translation" do
      # fra is the only translation; default chain (nob, eng) misses
      assert %{label: "Français"} = Codelists.lookup("onixedit", "onixedit:language", "fra")
    end

    test "with no preferred match, the lowest language code wins in lookup/4 and tree/3" do
      {:ok, _} =
        Codelists.register("onixedit", "onixedit:fallback-order", %{
          issue: "1",
          values: [
            %{
              code: "X",
              translations: [
                %{language: "swe", label: "Svenska"},
                %{language: "dan", label: "Dansk"}
              ]
            }
          ]
        })

      assert %{label: "Dansk"} =
               Codelists.lookup("onixedit", "onixedit:fallback-order", "X", languages: ["nob"])

      assert [%{value: "X", label: "Dansk"}] =
               Codelists.tree("onixedit", "onixedit:fallback-order", languages: ["nob"])
    end
  end

  describe "tree/2 — hierarchical lookup" do
    test "returns nested roots and children with depth preserved" do
      {:ok, _} =
        Codelists.register("onixedit", "onixedit:thema-mini", %{
          issue: "1.5",
          values: [
            %{
              code: "A",
              translations: [%{language: "eng", label: "The arts"}],
              children: [
                %{
                  code: "AB",
                  translations: [%{language: "eng", label: "The arts: general"}],
                  children: [
                    %{
                      code: "ABA",
                      translations: [%{language: "eng", label: "Theory of art"}]
                    }
                  ]
                }
              ]
            },
            %{
              code: "B",
              translations: [%{language: "eng", label: "Biography"}],
              children: [
                %{code: "B1", translations: [%{language: "eng", label: "Biography: general"}]}
              ]
            }
          ]
        })

      assert [a_root, b_root] = Codelists.tree("onixedit", "onixedit:thema-mini")

      assert %{value: "A", label: "The arts", children: [ab]} = a_root
      assert %{value: "AB", label: "The arts: general", children: [aba]} = ab
      assert %{value: "ABA", label: "Theory of art", children: []} = aba

      assert %{value: "B", label: "Biography", children: [b1]} = b_root
      assert %{value: "B1", children: []} = b1
    end

    test "lookup/3 surfaces parent_code for hierarchical entries" do
      {:ok, _} =
        Codelists.register("onixedit", "onixedit:hier", %{
          issue: "1",
          values: [
            %{
              code: "ROOT",
              translations: [%{language: "eng", label: "Root"}],
              children: [
                %{code: "CHILD", translations: [%{language: "eng", label: "Child"}]}
              ]
            }
          ]
        })

      assert %{value: "CHILD", label: "Child", parent_code: "ROOT"} =
               Codelists.lookup("onixedit", "onixedit:hier", "CHILD")

      assert %{value: "ROOT", parent_code: nil} =
               Codelists.lookup("onixedit", "onixedit:hier", "ROOT")
    end
  end

  describe "idempotent re-registration" do
    test "re-registering with the same (plugin, list, issue) is stable" do
      payload = %{
        issue: "1",
        name: "v1",
        values: [
          %{code: "A", translations: [%{language: "eng", label: "Alpha"}]},
          %{code: "B", translations: [%{language: "eng", label: "Beta"}]}
        ]
      }

      assert {:ok, %Codelist{id: id_1}} = Codelists.register("onixedit", "onixedit:idem", payload)

      assert {:ok, %Codelist{id: id_2}} = Codelists.register("onixedit", "onixedit:idem", payload)

      assert id_1 == id_2,
             "re-registration should upsert the codelist row, not duplicate it"

      # Row counts stable: 1 codelist, 2 values, 2 translations.
      assert Repo.aggregate(
               from(c in Codelist,
                 where: c.plugin_name == "onixedit" and c.list_id == "onixedit:idem"
               ),
               :count
             ) == 1

      assert Repo.aggregate(
               from(v in Value, where: v.codelist_id == ^id_1),
               :count
             ) == 2

      value_ids = Repo.all(from v in Value, where: v.codelist_id == ^id_1, select: v.id)

      assert Repo.aggregate(
               from(t in Translation, where: t.codelist_value_id in ^value_ids),
               :count
             ) == 2
    end

    test "re-registration replaces values and translations" do
      list_id = "onixedit:idem-replace"

      assert {:ok, %Codelist{id: id_1}} =
               Codelists.register("onixedit", list_id, %{
                 issue: "1",
                 values: [
                   %{code: "A", translations: [%{language: "eng", label: "Alpha"}]},
                   %{code: "B", translations: [%{language: "eng", label: "Beta"}]}
                 ]
               })

      assert {:ok, %Codelist{id: id_2}} =
               Codelists.register("onixedit", list_id, %{
                 issue: "1",
                 values: [
                   %{code: "C", translations: [%{language: "eng", label: "Gamma"}]}
                 ]
               })

      assert id_1 == id_2

      assert is_nil(Codelists.lookup("onixedit", list_id, "A"))
      assert is_nil(Codelists.lookup("onixedit", list_id, "B"))
      assert %{value: "C", label: "Gamma"} = Codelists.lookup("onixedit", list_id, "C")
    end
  end

  describe "plugin discriminator isolation" do
    test "two plugins may register the same list_id and code without bleed" do
      {:ok, _} =
        Codelists.register("onixedit", "language", %{
          issue: "1",
          values: [
            %{code: "x", translations: [%{language: "eng", label: "Onix-X"}]}
          ]
        })

      {:ok, _} =
        Codelists.register("commerce", "language", %{
          issue: "1",
          values: [
            %{code: "x", translations: [%{language: "eng", label: "Commerce-X"}]}
          ]
        })

      assert %{label: "Onix-X"} = Codelists.lookup("onixedit", "language", "x")
      assert %{label: "Commerce-X"} = Codelists.lookup("commerce", "language", "x")
    end
  end

  describe "friendly-name alias fallback — View-mode read path (lookup/4 + tree/3)" do
    # Regression: View-mode `codelist_label/3` flows through `lookup/4`/`tree/3`,
    # which resolved a codelist by EXACT list_id only — skipping the
    # friendly-name→numeric alias fallback that the Edit dropdown (`get/2`)
    # applies. A numeric-seeded list (parser writes `onixedit:list_17`) that a
    # schema references by its friendly name (`aliastest:contributor_role`) then
    # rendered the raw CODE in View while Edit showed the real LABEL.
    #
    # A private plugin name ("aliastest") is used so the shared alias-cache ETS
    # key is not contended by other async tests looking up "onixedit".

    defp seed_alias_schema!(plugin) do
      alias Barkpark.Content.SchemaDefinition

      {:ok, _} =
        %SchemaDefinition{}
        |> SchemaDefinition.changeset(%{
          name: "alias-book-#{System.unique_integer([:positive])}",
          title: "Alias Book",
          dataset: "production",
          fields: [
            %{
              "name" => "role",
              "type" => "codelist",
              "codelistId" => "#{plugin}:contributor_role",
              "onix" => %{"codelistId" => 17}
            }
          ]
        })
        |> Barkpark.Repo.insert()

      Codelists.rebuild_alias_cache(plugin)
    end

    test "lookup/4 resolves a numeric-seeded list by its friendly name" do
      plugin = "aliastest"

      # EDItEUR parser writes the numeric list_id.
      {:ok, _} =
        Codelists.register(plugin, "#{plugin}:list_17", %{
          issue: "17",
          name: "ONIX Contributor Role",
          values: [%{code: "A01", translations: [%{language: "eng", label: "By (author)"}]}]
        })

      # Before the alias map exists, the friendly name misses (the exact bug).
      Codelists.rebuild_alias_cache(plugin)
      assert is_nil(Codelists.lookup(plugin, "#{plugin}:contributor_role", "A01"))

      # Schema declares the friendly→numeric mapping; now the View read path
      # resolves the human label just like the Edit dropdown does.
      seed_alias_schema!(plugin)

      assert %{value: "A01", label: "By (author)"} =
               Codelists.lookup(plugin, "#{plugin}:contributor_role", "A01")

      # View-mode label matches the Edit path (`get/2` via the same alias).
      edit = Codelists.get(plugin, "#{plugin}:contributor_role")
      assert %Codelist{} = edit
    end

    test "tree/3 resolves a numeric-seeded list by its friendly name" do
      plugin = "aliastest"

      {:ok, _} =
        Codelists.register(plugin, "#{plugin}:list_17", %{
          issue: "17",
          values: [%{code: "A01", translations: [%{language: "eng", label: "By (author)"}]}]
        })

      seed_alias_schema!(plugin)

      assert [%{value: "A01", label: "By (author)"}] =
               Codelists.tree(plugin, "#{plugin}:contributor_role")
    end

    test "Content.Labels.codelist_label/3 resolves the friendly name to the human label" do
      plugin = "aliastest"

      {:ok, _} =
        Codelists.register(plugin, "#{plugin}:list_17", %{
          issue: "17",
          values: [%{code: "A01", translations: [%{language: "eng", label: "By (author)"}]}]
        })

      seed_alias_schema!(plugin)

      assert "By (author)" =
               Barkpark.Content.Labels.codelist_label(plugin, "#{plugin}:contributor_role", "A01")
    end

    test "Thema (friendly-seeded) is unchanged — direct hit, no alias rewrite" do
      # Thema is seeded directly under its friendly id and is on the
      # external-scheme allowlist, so the alias resolver must never rewrite it
      # to a numeric list. Registered + looked up by the same friendly id, it
      # resolves directly — with NO numeric row present.
      {:ok, _} =
        Codelists.register("onixedit", "onixedit:thema", %{
          issue: "93",
          values: [%{code: "F", translations: [%{language: "eng", label: "Fiction"}]}]
        })

      assert %{value: "F", label: "Fiction"} =
               Codelists.lookup("onixedit", "onixedit:thema", "F")
    end
  end

  describe "memberships/1" do
    test "memberships/1 skips a code holding a NUL byte without a query error" do
      {:ok, _} =
        Codelists.register("plugin-a", "plugin-a:nul", %{
          issue: "1",
          values: [%{code: "A01", translations: [%{language: "eng", label: "A"}]}]
        })

      good = {"plugin-a", "plugin-a:nul", "A01"}
      nul = {"plugin-a", "plugin-a:nul", "A0\0"}

      assert Codelists.memberships([good, nul]) == %{good => true}
      assert Codelists.memberships([nul]) == %{}
      assert {:ok, _} = Barkpark.Repo.query("SELECT 1")
    end
  end

  describe "latest issue" do
    setup do
      for {issue, code} <- [{9, "A"}, {10, "B"}] do
        {:ok, _} =
          Codelists.register("plugin-a", "plugin-a:issues", %{
            issue: issue,
            values: [%{code: code, translations: [%{language: "eng", label: code}]}]
          })
      end

      :ok
    end

    test "issue 10 wins over issue 9 in get, lookup, tree, memberships and list" do
      assert %Codelist{issue: "10"} = Codelists.get("plugin-a", "plugin-a:issues")

      assert %{value: "B"} = Codelists.lookup("plugin-a", "plugin-a:issues", "B")
      assert is_nil(Codelists.lookup("plugin-a", "plugin-a:issues", "A"))

      assert [%{value: "B"}] = Codelists.tree("plugin-a", "plugin-a:issues")

      a = {"plugin-a", "plugin-a:issues", "A"}
      b = {"plugin-a", "plugin-a:issues", "B"}
      assert Codelists.memberships([a, b]) == %{a => false, b => true}

      assert [%Codelist{issue: "10"} | _] = Codelists.list("plugin-a")
    end

    test "issues that are not all digits keep string order" do
      for issue <- ["2024-q2", "2024-q1"] do
        {:ok, _} = Codelists.register("plugin-a", "plugin-a:dated", %{issue: issue, values: []})
      end

      assert %Codelist{issue: "2024-q2"} = Codelists.get("plugin-a", "plugin-a:dated")
    end
  end

  describe "list/1" do
    test "returns codelists registered under a plugin" do
      {:ok, _} = Codelists.register("plugin-a", "plugin-a:one", %{issue: "1", values: []})

      {:ok, _} = Codelists.register("plugin-a", "plugin-a:two", %{issue: "1", values: []})

      {:ok, _} = Codelists.register("plugin-b", "plugin-b:one", %{issue: "1", values: []})

      ids =
        "plugin-a"
        |> Codelists.list()
        |> Enum.map(& &1.list_id)
        |> Enum.sort()

      assert ids == ["plugin-a:one", "plugin-a:two"]
    end
  end
end
