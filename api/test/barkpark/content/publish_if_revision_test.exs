defmodule Barkpark.Content.PublishIfRevisionTest do
  @moduledoc """
  gh-28265 (task-bda8661555dfd481): the `publish` mutation honours
  `ifRevisionID`. It publishes only the draft at that rev; a stale rev answers
  412 and the whole batch rolls back, so nothing in it lands and the published
  row is unchanged. Without `ifRevisionID` a publish behaves as before.
  """
  use Barkpark.DataCase, async: false

  import Ecto.Query

  alias Barkpark.{Content, Repo}
  alias Barkpark.Content.{Document, Errors}

  defmodule VanishBeforeLock do
    @moduledoc false
    def lifecycle_hooks, do: %{before_publish: [&__MODULE__.run/1]}

    def run(payload) do
      case Process.get(:publish_if_rev_vanish) do
        fun when is_function(fun, 1) -> fun.(payload)
        _ -> :ok
      end

      :ok
    end
  end

  @ds "production"
  @type_name "publish_if_rev"
  @live_type "publish_if_rev_live"

  setup do
    {ws, _project} = Barkpark.TenancyFixtures.ensure_default_scope!()

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Publish if rev",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "body", "type" => "text"}
          ]
        },
        @ds,
        workspace_id: ws.id
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @live_type,
          "title" => "Publish if rev, live",
          "visibility" => "public",
          "liveEdit" => true,
          "fields" => [%{"name" => "title", "type" => "string"}]
        },
        @ds,
        workspace_id: ws.id
      )

    %{opts: [source: :api, workspace_id: ws.id]}
  end

  defp draft!(id, title, opts) do
    {:ok, {_tx, [result]}} =
      Content.apply_mutations(
        [%{"createOrReplace" => %{"_id" => id, "_type" => @type_name, "title" => title}}],
        @ds,
        opts
      )

    result.document["_rev"]
  end

  defp publish(id, extra \\ %{}),
    do: %{"publish" => Map.merge(%{"id" => id, "type" => @type_name}, extra)}

  defp rows(id) do
    Repo.all(
      from(d in Document,
        where: d.doc_id in [^id, ^"drafts.#{id}"],
        order_by: d.doc_id,
        select: {d.doc_id, d.rev, d.title}
      )
    )
  end

  test "a stale ifRevisionID answers 412, publishes nothing and rolls the batch back",
       %{opts: opts} do
    rev1 = draft!("pir-stale", "first", opts)
    {:ok, _} = Content.apply_mutations([publish("pir-stale")], @ds, opts)
    stale = draft!("pir-stale", "second", opts)
    current = draft!("pir-stale", "third", opts)
    refute stale == current
    before = rows("pir-stale")
    side_before = rows("pir-side")

    side = %{"createOrReplace" => %{"_id" => "pir-side", "_type" => @type_name, "title" => "s"}}

    assert {:error, {:rev_mismatch, details} = reason} =
             Content.apply_mutations(
               [side, publish("pir-stale", %{"ifRevisionID" => stale})],
               @ds,
               opts
             )

    assert details.expected == stale
    assert details.actual == current
    assert details.id == "drafts.pir-stale"
    assert details.index == 1

    assert %{status: 412, code: "precondition_failed"} = Errors.to_envelope({:error, reason})

    # Nothing in the batch landed: the published row is the first publish, the
    # draft is untouched, and the other mutation in the batch rolled back.
    assert rows("pir-stale") == before
    assert {:ok, pub} = Content.get_document("pir-stale", @type_name, @ds, opts)
    assert pub.title == "first"
    assert side_before == []
    assert rows("pir-side") == []
    refute rev1 == current
  end

  test "the draft's current _rev publishes it", %{opts: opts} do
    rev = draft!("pir-current", "now", opts)

    assert {:ok, {_tx, [result]}} =
             Content.apply_mutations(
               [publish("pir-current", %{"ifRevisionID" => rev})],
               @ds,
               opts
             )

    assert result.operation == "publish"
    assert [{"pir-current", _, "now"}] = rows("pir-current")
  end

  test "a publish without ifRevisionID behaves as before", %{opts: opts} do
    _ = draft!("pir-none", "plain", opts)

    assert {:ok, {_tx, [result]}} =
             Content.apply_mutations([publish("pir-none")], @ds, opts)

    assert result.operation == "publish"
    assert [{"pir-none", _, "plain"}] = rows("pir-none")

    # And a publish with no draft is still the 404 it was.
    assert {:error, :not_found} = Content.apply_mutations([publish("pir-none")], @ds, opts)
  end

  test "an empty ifRevisionID is no fence, as on patch and delete", %{opts: opts} do
    _ = draft!("pir-empty", "plain", opts)

    assert {:ok, {_tx, [%{operation: "publish"}]}} =
             Content.apply_mutations([publish("pir-empty", %{"ifRevisionID" => ""})], @ds, opts)
  end

  test "ifRevisionID on a missing draft answers 412 naming the draft", %{opts: opts} do
    assert {:error, {:rev_mismatch, details}} =
             Content.apply_mutations(
               [publish("pir-missing", %{"ifRevisionID" => "some-rev"})],
               @ds,
               opts
             )

    assert %{expected: "some-rev", actual: nil, id: "drafts.pir-missing", index: 0} = details
  end

  test "a non-string ifRevisionID never matches and publishes nothing", %{opts: opts} do
    _ = draft!("pir-int", "plain", opts)

    for bad <- [42, false] do
      assert {:error, {:rev_mismatch, %{expected: ^bad}}} =
               Content.apply_mutations([publish("pir-int", %{"ifRevisionID" => bad})], @ds, opts)
    end

    assert {:error, {:rev_mismatch, %{expected: false}}} =
             Content.apply_mutations([publish("pir-int", %{"ifMatch" => false})], @ds, opts)

    assert [{"drafts.pir-int", _, "plain"}] = rows("pir-int")
  end

  test "ifMatch is honoured like ifRevisionID", %{opts: opts} do
    _ = draft!("pir-match", "plain", opts)

    assert {:error, {:rev_mismatch, _}} =
             Content.apply_mutations([publish("pir-match", %{"ifMatch" => "stale"})], @ds, opts)

    assert [{"drafts.pir-match", _, "plain"}] = rows("pir-match")
  end

  test "with no draft to publish, the no-op checks the published row's rev", %{opts: opts} do
    {:ok, {_tx, [written]}} =
      Content.apply_mutations(
        [%{"createOrReplace" => %{"_id" => "pir-live", "_type" => @live_type, "title" => "l"}}],
        @ds,
        opts
      )

    rev = written.document["_rev"]

    op = fn extra ->
      %{"publish" => Map.merge(%{"id" => "pir-live", "type" => @live_type}, extra)}
    end

    assert {:ok, {_tx, [%{operation: "noop"}]}} =
             Content.apply_mutations([op.(%{"ifRevisionID" => rev})], @ds, opts)

    assert {:error, {:rev_mismatch, %{expected: "stale", actual: ^rev, id: "pir-live"}}} =
             Content.apply_mutations([op.(%{"ifRevisionID" => "stale"})], @ds, opts)

    assert {:ok, {_tx, [%{operation: "noop"}]}} = Content.apply_mutations([op.(%{})], @ds, opts)
  end

  test "a draft that vanishes before locking still answers 412 without aborting the batch",
       %{opts: opts} do
    rev = draft!("pir-vanish", "v", opts)

    {1, _} =
      Repo.update_all(
        from(d in Document, where: d.doc_id == "drafts.pir-vanish"),
        set: [type: @live_type]
      )

    previous = Barkpark.PluginEnv.capture()

    Barkpark.PluginEnv.put!(
      Enum.map(Barkpark.Plugins.Registry.all(), & &1.module) ++ [VanishBeforeLock]
    )

    Process.put(:publish_if_rev_vanish, fn _payload ->
      Repo.delete_all(from(d in Document, where: d.doc_id == "drafts.pir-vanish"))
    end)

    on_exit(fn ->
      Process.delete(:publish_if_rev_vanish)
      Barkpark.PluginEnv.restore(previous)
    end)

    op = %{"publish" => %{"id" => "pir-vanish", "type" => @live_type, "ifRevisionID" => rev}}

    assert {:error, {:rev_mismatch, details}} = Content.apply_mutations([op], @ds, opts)
    assert %{expected: ^rev, actual: nil, id: "drafts.pir-vanish", index: 0} = details
  end
end
