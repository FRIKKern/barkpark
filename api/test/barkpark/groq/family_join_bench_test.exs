defmodule Barkpark.Groq.FamilyJoinBenchTest do
  @moduledoc """
  Run from api/:

      MIX_ENV=test MIX_TEST_PARTITION=8 mix test --include groq_bench test/barkpark/groq/family_join_bench_test.exs

  Set GROQ_FAMILY_EXPLAIN=1 to print EXPLAIN (ANALYZE, BUFFERS) for the inner read.
  """

  use Barkpark.DataCase, async: false

  alias Barkpark.{Content, Groq, Repo, TenancyFixtures}
  alias Barkpark.Test.GroqSyntheticProducts

  @dataset "groq-family-bench"
  @ids for k <- 1..50, do: "p#{4 * k + 1}"
  @role_match Enum.map_join([1, 2, 4, 6, 13, 20], " && ", fn code ->
                ~s'("undervisningsmateriell.#{code}" in bokbasen.undervisningsmateriell[]._ref) == ' <>
                  ~s'("undervisningsmateriell.#{code}" in ^.bokbasen.undervisningsmateriell[]._ref)'
              end)

  @query """
  *[_type == "product" && _id in $ids]{
    _id, "variants": *[
      _type == "product" && _id != ^._id &&
      (defined(isbn) || defined(onix.isbn)) && (
        (references(^._id) && (
          mainProduct._ref == ^._id || ^._id in bokbasen.languageFormatVariants[]._ref
        )) ||
        _id == ^.mainProduct._ref ||
        (defined(^.mainProduct._ref) && references(^.mainProduct._ref) && (
          mainProduct._ref == ^.mainProduct._ref ||
          ^.mainProduct._ref in bokbasen.languageFormatVariants[]._ref
        )) ||
        _id in ^.bokbasen.languageFormatVariants[]._ref ||
        (defined(^.onix.publicationId) && defined(onix.publicationId) &&
          onix.publicationId == ^.onix.publicationId &&
          (!defined(title) || !defined(^.title) || lower(title) == lower(^.title)))
      ) &&
      (!defined(bokbasen.undervisningsmateriell) ||
        !defined(^.bokbasen.undervisningsmateriell) ||
        (#{@role_match}))
    ] | order(_id asc)._id
  }
  """

  @tag :groq_bench
  @tag timeout: 300_000, ownership_timeout: 300_000
  test "50 products with their family join answer in under two seconds" do
    scope = GroqSyntheticProducts.seed_site!(@dataset, 20_000)[:scope]

    # Add distinct 4 KiB descriptions so the catalog exercises TOAST reads.
    Repo.query!(
      """
      UPDATE documents
      SET content = jsonb_set(content, '{onix,mainDescription}',
        to_jsonb((SELECT string_agg(md5(doc_id || g), '' ORDER BY g) FROM generate_series(1, 128) AS g)))
      WHERE dataset = $1 AND type = 'product' AND doc_id <> 'template'
      """,
      [@dataset],
      timeout: 90_000
    )

    Repo.query!("ANALYZE documents")

    handler = if System.get_env("GROQ_FAMILY_EXPLAIN") == "1", do: attach_explain()

    timings =
      try do
        for _ <- 1..3 do
          {elapsed, response} =
            :timer.tc(fn ->
              Groq.query(@query, %{"ids" => @ids},
                dataset: @dataset,
                perspective: :published,
                scope_opts: scope
              )
            end)

          IO.puts("50-product family join: #{elapsed / 1_000} ms")
          assert {:ok, %{result_json: json}} = response

          results =
            Map.new(Jason.decode!(IO.iodata_to_binary(json)), &{&1["_id"], &1["variants"]})

          assert results ==
                   Map.new(1..50, fn k ->
                     g = 4 * k
                     siblings = Enum.sort(["p#{g}", "p#{g + 2}", "p#{g + 3}", "p#{g + 401}"])
                     {"p#{g + 1}", siblings}
                   end)

          elapsed
        end
      after
        if handler do
          :telemetry.detach(handler)
          explain()
        end
      end

    assert Enum.max(timings) < 2_000_000
  end

  test "a batch preserves editorial and publication matches inside its perspective and scope" do
    scope = product_scope!(@dataset)

    publication = fn id, title ->
      %{"_id" => id, "title" => title, "isbn" => id, "onix" => %{"publicationId" => "family-1"}}
    end

    publish!(
      scope,
      @dataset,
      publication.("anchor", "Book")
      |> Map.put("mainProduct", ref("parent"))
      |> Map.put("bokbasen", %{
        "languageFormatVariants" => [ref("outgoing")],
        "undervisningsmateriell" => [ref("undervisningsmateriell.6")]
      })
    )

    for attrs <- [
          publication.("same-publication", "BOOK"),
          publication.("other-title", "Different book"),
          Map.put(publication.("other-role", "Book"), "bokbasen", %{
            "undervisningsmateriell" => [ref("undervisningsmateriell.2")]
          }),
          Map.put(publication.("array-id", "Book"), "onix", %{"publicationId" => ["family-1"]}),
          %{"_id" => "parent", "isbn" => "parent"},
          %{"_id" => "outgoing", "isbn" => "outgoing"},
          %{"_id" => "incoming", "isbn" => "incoming", "mainProduct" => ref("anchor")},
          %{"_id" => "co-sibling", "isbn" => "co-sibling", "mainProduct" => ref("parent")},
          %{"_id" => "unrelated-link", "isbn" => "unrelated-link", "cta" => ref("anchor")},
          %{"_id" => "other-anchor", "isbn" => "other-anchor"}
        ] do
      publish!(scope, @dataset, attrs)
    end

    assert {:ok, _} =
             Content.create_document(
               "product",
               publication.("drafts.same-publication", "Changed title"),
               @dataset,
               scope
             )

    assert {:ok, _} =
             Content.create_document(
               "product",
               publication.("drafts.draft-only", "Book"),
               @dataset,
               scope
             )

    other_scope = product_scope!(@dataset)
    publish!(other_scope, @dataset, publication.("other-workspace", "Book"))

    other_dataset = "other-family-dataset"
    register_product!(scope, other_dataset)
    publish!(scope, other_dataset, publication.("other-dataset", "Book"))

    params = %{"ids" => ["anchor", "other-anchor"]}

    assert families(params, scope, :published) == %{
             "anchor" => ~w(co-sibling incoming outgoing parent same-publication),
             "other-anchor" => []
           }

    assert families(params, scope, :raw) == %{
             "anchor" =>
               ~w(co-sibling drafts.draft-only incoming outgoing parent same-publication),
             "other-anchor" => []
           }

    assert families(params, scope, :drafts) == %{
             "anchor" => ~w(co-sibling draft-only incoming outgoing parent),
             "other-anchor" => []
           }
  end

  defp product_scope!(dataset) do
    workspace = TenancyFixtures.create_workspace!()
    project = TenancyFixtures.create_project!(workspace)
    scope = [workspace_id: workspace.id, project_id: project.id]
    register_product!(scope, dataset)
    scope
  end

  defp register_product!(scope, dataset) do
    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "product", "title" => "Product", "visibility" => "public", "fields" => []},
        dataset,
        scope
      )
  end

  defp publish!(scope, dataset, attrs) do
    {:ok, _} = Content.create_document("product", attrs, dataset, scope)
    {:ok, _} = Content.publish_document(attrs["_id"], "product", dataset, scope)
  end

  defp ref(id), do: %{"_type" => "reference", "_ref" => id}

  defp families(params, scope, perspective) do
    {:ok, %{result_json: json}} =
      Groq.query(@query, params, dataset: @dataset, perspective: perspective, scope_opts: scope)

    Map.new(Jason.decode!(IO.iodata_to_binary(json)), &{&1["_id"], &1["variants"]})
  end

  defp attach_explain do
    observer = self()
    id = {__MODULE__, observer}

    :ok =
      :telemetry.attach(id, [:barkpark, :repo, :query], &__MODULE__.record_query/4, observer)

    id
  end

  def record_query(_event, _measurements, meta, observer) do
    if meta.query =~ "pg_column_size" and @dataset in meta.params do
      send(observer, {:explain, meta.query, meta.params})
    end
  end

  defp explain do
    receive do
      {:explain, sql, params} ->
        %{rows: rows} =
          Repo.query!("EXPLAIN (ANALYZE, BUFFERS) " <> sql, params,
            prepare: :unnamed,
            timeout: 90_000
          )

        IO.puts(Enum.map_join(rows, "\n", &hd/1))
    after
      0 -> flunk("the family join did not execute an inner SQL admission read")
    end
  end
end
