defmodule Barkpark.Content.DerivedTest do
  @moduledoc """
  gh-23013, server-side publish hooks for derived fields.

    * [0] a publish runs the hook, which writes derived fields on the same
      document AND on the documents that refer to it (two hops);
    * [1] a failed hook run is retried and stays visible with its error;
    * [2] the recompute command rebuilds a whole type;

  plus the hook's own guarantees: loop safety (a derived write never starts
  another publish run, a reference cycle cancels, the cascade depth is
  capped), tenant isolation (same dataset name and ids in two workspaces) and
  the schema-apply refusal of a malformed rule.

  async: false: `:max_document_bytes` is node-global Application env.
  """
  use Barkpark.DataCase, async: false
  use Oban.Testing, repo: Barkpark.Repo

  import Ecto.Query
  import ExUnit.CaptureLog

  alias Barkpark.{Content, Repo, TenancyFixtures}
  alias Barkpark.Content.{Derived, Document, MutationEvent}
  alias Barkpark.Content.Derived.{Runs, Worker}

  @ds "derived_fields_test"
  @long_slug String.duplicate("z", 1_000)

  setup do
    %{scope: scope!()}
  end

  defp scope! do
    ws = TenancyFixtures.create_workspace!()
    scope = [workspace_id: ws.id, project_id: TenancyFixtures.create_project!(ws).id]
    schemas!(scope)
    scope
  end

  defp scope_map(scope),
    do: %{
      "workspace_id" => scope[:workspace_id],
      "project_id" => scope[:project_id],
      "dataset" => @ds
    }

  defp schemas!(scope) do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "dv_category",
          "title" => "Category",
          "visibility" => "public",
          "fields" => [
            %{"name" => "slug", "type" => "string"},
            %{"name" => "parent", "type" => "reference", "refType" => "dv_category"},
            %{"name" => "ownBrand", "type" => "string"},
            %{
              "name" => "urlPath",
              "type" => "string",
              "derived" => %{
                "kind" => "path",
                "from" => "slug",
                "via" => "parent",
                "prefix" => "/kategori"
              }
            },
            %{
              "name" => "ancestors",
              "type" => "array",
              "of" => [%{"type" => "string"}],
              "derived" => %{"kind" => "ancestors", "via" => "parent"}
            },
            %{
              "name" => "brand",
              "type" => "string",
              "derived" => %{"kind" => "inherit", "from" => "ownBrand", "via" => "parent"}
            }
          ]
        },
        @ds,
        scope
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "dv_book",
          "title" => "Book",
          "visibility" => "public",
          "fields" => [
            %{"name" => "slug", "type" => "string"},
            %{"name" => "category", "type" => "reference", "refType" => "dv_category"},
            %{
              "name" => "urlPath",
              "type" => "string",
              "derived" => %{"kind" => "path", "from" => "slug", "via" => "category"}
            },
            %{
              "name" => "brand",
              "type" => "string",
              "derived" => %{"kind" => "inherit", "via" => "category"}
            }
          ]
        },
        @ds,
        scope
      )
  end

  defp publish!(type, id, attrs, scope) do
    {:ok, _} =
      Content.create_document(type, Map.merge(%{"_id" => id, "title" => id}, attrs), @ds, scope)

    {:ok, doc} = Content.publish_document(id, type, @ds, scope)
    doc
  end

  defp republish!(type, id, attrs, scope) do
    {:ok, %Document{content: content}} = Content.get_document(id, type, @ds, scope)
    publish!(type, id, Map.merge(content, attrs), scope)
  end

  defp ref(id), do: %{"_type" => "reference", "_ref" => id}

  defp content!(type, id, scope) do
    {:ok, %Document{status: "published", content: content}} =
      Content.get_document(id, type, @ds, scope)

    content
  end

  defp drain, do: Oban.drain_queue(queue: :default, with_scheduled: true, with_recursion: true)

  defp derived_jobs(scope) do
    ws = scope[:workspace_id]

    Repo.all(
      from(j in Oban.Job,
        where: j.worker == ^inspect(Worker) and fragment("?->>'workspace_id' = ?", j.args, ^ws),
        order_by: j.id
      )
    )
  end

  defp tree!(scope) do
    publish!("dv_category", "c-root", %{"slug" => "boker", "ownBrand" => "Gyldendal"}, scope)
    publish!("dv_category", "c-kid", %{"slug" => "roman", "parent" => ref("c-root")}, scope)
    publish!("dv_book", "b-1", %{"slug" => "min-bok", "category" => ref("c-kid")}, scope)
    drain()
  end

  describe "[0] a publish runs the hook" do
    test "writes derived fields on the published document itself", %{scope: scope} do
      publish!("dv_category", "c-root", %{"slug" => "boker", "ownBrand" => "Gyldendal"}, scope)

      assert [%Oban.Job{args: %{"doc_id" => "c-root", "trigger" => "publish"}}] =
               all_enqueued(worker: Worker)

      drain()

      root = content!("dv_category", "c-root", scope)
      assert root["urlPath"] == "/kategori/boker"
      assert root["ancestors"] == []
      assert root["brand"] == "Gyldendal"
    end

    test "builds on the referenced documents and reads flat", %{scope: scope} do
      tree!(scope)

      kid = content!("dv_category", "c-kid", scope)
      assert kid["urlPath"] == "/kategori/boker/roman"
      assert kid["ancestors"] == ["c-root"]
      assert kid["brand"] == "Gyldendal"

      book = content!("dv_book", "b-1", scope)
      assert book["urlPath"] == "/kategori/boker/roman/min-bok"
      assert book["brand"] == "Gyldendal"
    end

    test "patches the documents that refer to it, two hops down", %{scope: scope} do
      tree!(scope)

      republish!("dv_category", "c-root", %{"slug" => "litteratur", "ownBrand" => "Ny"}, scope)
      drain()

      assert content!("dv_category", "c-root", scope)["urlPath"] == "/kategori/litteratur"
      kid = content!("dv_category", "c-kid", scope)
      assert kid["urlPath"] == "/kategori/litteratur/roman"
      assert kid["brand"] == "Ny"

      book = content!("dv_book", "b-1", scope)
      assert book["urlPath"] == "/kategori/litteratur/roman/min-bok"
      assert book["brand"] == "Ny"
    end

    test "a referring document's write is a revision with a derived event", %{scope: scope} do
      tree!(scope)
      {:ok, before} = Content.get_document("c-kid", "dv_category", @ds, scope)

      republish!("dv_category", "c-root", %{"slug" => "fag"}, scope)
      drain()

      {:ok, after_doc} = Content.get_document("c-kid", "dv_category", @ds, scope)
      refute after_doc.rev == before.rev

      assert Repo.exists?(
               from(e in MutationEvent,
                 where:
                   e.doc_id == "c-kid" and e.rev == ^after_doc.rev and e.source == "derived" and
                     e.mutation == "update"
               )
             )
    end

    test "unpublishing a parent rebuilds its children as roots", %{scope: scope} do
      tree!(scope)

      {:ok, _} = Content.unpublish_document("c-root", "dv_category", @ds, [force: true] ++ scope)
      drain()

      kid = content!("dv_category", "c-kid", scope)
      assert kid["urlPath"] == "/kategori/roman"
      assert kid["ancestors"] == []
      refute Map.has_key?(kid, "brand")
    end

    test "a dataset with no derived rule enqueues nothing", %{scope: scope} do
      {:ok, _} =
        Content.upsert_schema(
          %{"name" => "dv_plain", "title" => "Plain", "visibility" => "public", "fields" => []},
          "derived_fields_plain",
          scope
        )

      {:ok, _} =
        Content.create_document(
          "dv_plain",
          %{"_id" => "p-1", "title" => "p"},
          "derived_fields_plain",
          scope
        )

      {:ok, _} = Content.publish_document("p-1", "dv_plain", "derived_fields_plain", scope)
      assert all_enqueued(worker: Worker) == []
    end
  end

  describe "loop safety" do
    test "a derived write starts no new run and a second drain is a no-op", %{scope: scope} do
      tree!(scope)
      jobs = derived_jobs(scope)

      # Three publishes, each cascading once at most: a bounded number of runs.
      assert length(jobs) <= 6
      assert Enum.all?(jobs, &(&1.state == "completed"))
      assert Enum.count(jobs, &(&1.args["trigger"] == "publish")) == 3

      assert %{success: 0, failure: 0} = drain()
      assert length(derived_jobs(scope)) == length(jobs)
    end

    test "a reference cycle cancels the run with the reason on record", %{scope: scope} do
      publish!("dv_category", "c-a", %{"slug" => "a"}, scope)
      publish!("dv_category", "c-b", %{"slug" => "b", "parent" => ref("c-a")}, scope)
      drain()

      log =
        capture_log(fn ->
          republish!("dv_category", "c-a", %{"parent" => ref("c-b")}, scope)
          drain()
        end)

      assert log =~ "the parent chain loops"

      {:ok, runs} = Runs.list(scope_map(scope), "dv_category", state: "failed")
      assert [%{"state" => "cancelled", "docId" => doc_id, "errors" => [error | _]} | _] = runs
      assert doc_id in ["c-a", "c-b"]
      assert error["error"] =~ "c-a -> c-b -> c-a" or error["error"] =~ "c-b -> c-a -> c-b"

      # The drain above terminated, and nothing is left waiting.
      assert all_enqueued(worker: Worker) == []
    end

    test "the cascade depth is capped", %{scope: scope} do
      args =
        scope_map(scope)
        |> Worker.doc_args("c-x", "dv_category", depth: Worker.max_depth() + 1, cascade: false)

      assert {:cancel, message} = perform_job(Worker, args)
      assert message =~ "cascade stopped at depth"
    end
  end

  describe "tenant isolation" do
    test "the same dataset and ids in another workspace are never read or written",
         %{scope: scope} do
      other = scope!()
      tree!(scope)
      tree!(other)

      republish!("dv_category", "c-root", %{"slug" => "bare-her"}, scope)
      drain()

      assert content!("dv_category", "c-kid", scope)["urlPath"] == "/kategori/bare-her/roman"
      assert content!("dv_category", "c-kid", other)["urlPath"] == "/kategori/boker/roman"

      {:ok, mine} = Runs.list(scope_map(scope), "dv_category")
      {:ok, theirs} = Runs.list(scope_map(other), "dv_category")
      mine_ids = MapSet.new(mine, & &1["id"])
      assert theirs != [] and Enum.all?(theirs, &(&1["id"] not in mine_ids))
    end

    test "a reference to another workspace's id resolves to nothing", %{scope: scope} do
      other = scope!()
      publish!("dv_category", "c-elsewhere", %{"slug" => "fremmed", "ownBrand" => "X"}, other)

      publish!(
        "dv_category",
        "c-mine",
        %{"slug" => "egen", "parent" => ref("c-elsewhere")},
        scope
      )

      drain()

      mine = content!("dv_category", "c-mine", scope)
      assert mine["urlPath"] == "/kategori/egen"
      assert mine["ancestors"] == []
    end
  end

  describe "[1] failures are visible and retried" do
    setup do
      previous = Application.get_env(:barkpark, :max_document_bytes)

      on_exit(fn ->
        if previous,
          do: Application.put_env(:barkpark, :max_document_bytes, previous),
          else: Application.delete_env(:barkpark, :max_document_bytes)
      end)
    end

    test "a refused write is retried, listed with its error, then completes", %{scope: scope} do
      long = String.duplicate("x", 1_000)
      publish!("dv_category", "c-root", %{"slug" => "boker", "ownBrand" => long}, scope)
      drain()

      # The cap lets each document stand alone, but not the child plus the
      # path and brand derived for it.
      Application.put_env(:barkpark, :max_document_bytes, 2_600)
      publish!("dv_category", "c-kid", %{"slug" => @long_slug, "parent" => ref("c-root")}, scope)

      # Only what is due now: the retry Oban schedules stays waiting.
      log = capture_log(fn -> Oban.drain_queue(queue: :default, with_recursion: true) end)
      assert log =~ "derived fields: error for dv_category c-kid"

      {:ok, [run]} = Runs.list(scope_map(scope), "dv_category", state: "failed")
      assert run["docId"] == "c-kid"
      assert run["state"] == "retryable"
      assert run["failed"] == true
      assert run["attempt"] == 1
      assert run["maxAttempts"] == 5
      assert [%{"attempt" => 1, "error" => error}] = run["errors"]
      assert error =~ "write_refused"
      refute Map.has_key?(content!("dv_category", "c-kid", scope), "brand")

      # Once the cause is gone, the retry lands the value.
      Application.put_env(:barkpark, :max_document_bytes, 10_000_000)
      drain()

      assert content!("dv_category", "c-kid", scope)["brand"] == long
      {:ok, [done | _]} = Runs.list(scope_map(scope), "dv_category", state: "completed")
      assert done["id"] == run["id"]
      assert done["attempt"] == 2
      assert [%{"attempt" => 1}] = done["errors"]
    end

    test "the attempts run out into a kept, discarded run", %{scope: scope} do
      Application.put_env(:barkpark, :max_document_bytes, 2_600)
      long = String.duplicate("y", 1_000)
      publish!("dv_category", "c-root", %{"slug" => "r", "ownBrand" => long}, scope)
      drain()

      capture_log(fn ->
        publish!(
          "dv_category",
          "c-kid",
          %{"slug" => @long_slug, "parent" => ref("c-root")},
          scope
        )

        # Every retry, back to back.
        drain()
      end)

      {:ok, runs} = Runs.list(scope_map(scope), "dv_category", state: "discarded")
      assert [%{"docId" => "c-kid", "attempt" => 5, "errors" => errors}] = runs
      assert length(errors) == 5
    end

    test "an unknown state filter is refused", %{scope: scope} do
      assert {:error, {:invalid_state, "bogus"}} =
               Runs.list(scope_map(scope), "dv_category", state: "bogus")
    end
  end

  describe "[2] the recompute command" do
    test "rebuilds the derived fields of every published document of a type", %{scope: scope} do
      tree!(scope)

      # Strip the stored values behind the hook's back.
      from(d in Document,
        where: d.workspace_id == ^scope[:workspace_id] and d.type == "dv_category"
      )
      |> Repo.all()
      |> Enum.each(fn doc ->
        doc
        |> Ecto.Changeset.change(
          content: Map.drop(doc.content, ["urlPath", "ancestors", "brand"])
        )
        |> Repo.update!()
      end)

      refute Map.has_key?(content!("dv_category", "c-kid", scope), "urlPath")

      assert {:ok, %{documents: 2, job: %Oban.Job{}}} =
               Derived.recompute_type(scope_map(scope), "dv_category")

      drain()

      assert content!("dv_category", "c-root", scope)["urlPath"] == "/kategori/boker"
      kid = content!("dv_category", "c-kid", scope)
      assert kid["urlPath"] == "/kategori/boker/roman"
      assert kid["ancestors"] == ["c-root"]

      {:ok, runs} = Runs.list(scope_map(scope), "dv_category")
      assert Enum.any?(runs, &(&1["mode"] == "type" and &1["state"] == "completed"))
      assert Enum.count(runs, &(&1["trigger"] == "recompute" and &1["mode"] == "doc")) == 2
    end

    test "walks a type in pages", %{scope: scope} do
      previous = Application.get_env(:barkpark, Worker)
      Application.put_env(:barkpark, Worker, page: 2)

      on_exit(fn ->
        if previous,
          do: Application.put_env(:barkpark, Worker, previous),
          else: Application.delete_env(:barkpark, Worker)
      end)

      for n <- 1..5, do: publish!("dv_category", "c-#{n}", %{"slug" => "s#{n}"}, scope)
      drain()

      Repo.update_all(
        from(d in Document,
          where: d.workspace_id == ^scope[:workspace_id] and d.type == "dv_category"
        ),
        set: [content: %{"slug" => "reset"}]
      )

      {:ok, _} = Derived.recompute_type(scope_map(scope), "dv_category")
      drain()

      for n <- 1..5 do
        assert content!("dv_category", "c-#{n}", scope)["urlPath"] == "/kategori/reset"
      end

      {:ok, runs} = Runs.list(scope_map(scope), "dv_category")
      assert Enum.count(runs, &(&1["mode"] == "type")) == 3
    end

    test "a type without a derived rule is refused", %{scope: scope} do
      {:ok, _} =
        Content.upsert_schema(
          %{"name" => "dv_none", "title" => "None", "visibility" => "public", "fields" => []},
          @ds,
          scope
        )

      assert {:error, :no_rules} = Derived.recompute_type(scope_map(scope), "dv_none")
    end
  end

  describe "schema apply" do
    test "refuses a malformed derived rule", %{scope: scope} do
      bad = fn derived, extra ->
        Content.upsert_schema(
          %{
            "name" => "dv_bad",
            "title" => "Bad",
            "visibility" => "public",
            "fields" =>
              [
                %{"name" => "slug", "type" => "string"},
                %{"name" => "title2", "type" => "string"},
                %{"name" => "out", "type" => "string", "derived" => derived}
              ] ++ extra
          },
          @ds,
          scope
        )
      end

      assert {:error, cs} = bad.(%{"kind" => "magic"}, [])
      assert error_text(cs) =~ "kind \"magic\" is not one of path, ancestors, inherit"

      assert {:error, cs} = bad.(%{"kind" => "inherit", "via" => "title2"}, [])
      assert error_text(cs) =~ "via \"title2\" is not a reference field"

      assert {:error, cs} = bad.(%{"kind" => "path"}, [])
      assert error_text(cs) =~ "kind path needs from"

      assert {:error, cs} = bad.(%{"kind" => "path", "from" => "slug", "script" => "x"}, [])
      assert error_text(cs) =~ "unknown keys script"

      nested = [
        %{
          "name" => "seo",
          "type" => "object",
          "fields" => [
            %{"name" => "canon", "type" => "string", "derived" => %{"kind" => "inherit"}}
          ]
        }
      ]

      assert {:error, cs} = bad.(%{"kind" => "path", "from" => "slug"}, nested)
      assert error_text(cs) =~ "seo.canon: derived is read on top-level fields only"

      assert {:ok, _} = bad.(%{"kind" => "path", "from" => "slug"}, [])
    end
  end

  defp error_text(%Ecto.Changeset{} = cs) do
    cs
    |> Ecto.Changeset.traverse_errors(fn {msg, _} -> msg end)
    |> Map.values()
    |> List.flatten()
    |> Enum.join("\n")
  end
end
