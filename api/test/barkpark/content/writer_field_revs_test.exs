defmodule Barkpark.Content.WriterFieldRevsTest do
  use Barkpark.DataCase, async: true

  alias Barkpark.{Content, TenancyFixtures}
  alias Barkpark.Content.{Export, Writer}

  @dataset "test"
  @type_name "stampPost"
  @target %{"id" => "stamps", "type" => @type_name}
  @attrs %{"_id" => "stamps", "_type" => @type_name, "title" => "Post", "note" => "A"}

  setup do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => @type_name, "title" => "Post", "fields" => []},
        @dataset,
        scope
      )

    %{scope: scope}
  end

  defp write!(mutation, scope) do
    assert {:ok, {_, [%{id: id, document: echo}]}} =
             Content.apply_mutations([mutation], @dataset, scope)

    refute Map.has_key?(echo, "_fieldRevs")
    refute Map.has_key?(echo, "field_revs")
    {:ok, doc} = Content.get_document(id, @type_name, @dataset, scope)
    assert doc.rev == echo["_rev"]
    doc
  end

  defp patch!(changes, scope), do: write!(%{"patch" => Map.merge(@target, changes)}, scope)

  test "create, fenced nested patch, deltas, array edits and unset track only changed roots", %{
    scope: scope
  } do
    attrs =
      Map.merge(@attrs, %{
        "meta" => %{"label" => "one"},
        "count" => 1,
        "list" => ["a"],
        "gone" => nil
      })

    first = write!(%{"create" => attrs}, scope)
    assert first.field_revs == Map.new(~w(title note meta count list gone), &{&1, first.rev})

    second =
      patch!(
        %{
          "ifRevisionID" => first.rev,
          "set" => %{"meta.label" => "two", "title" => "New"},
          "setIfMissing" => %{"note" => "ignored", "flag" => true},
          "inc" => %{"count" => 2},
          "insert" => %{"after" => "list[0]", "items" => ["b"]},
          "unset" => ["gone"]
        },
        scope
      )

    assert second.rev != first.rev

    assert second.field_revs == %{
             "note" => first.rev,
             "meta" => second.rev,
             "title" => second.rev,
             "list" => second.rev,
             "count" => second.rev,
             "flag" => second.rev
           }

    third =
      patch!(
        %{"dec" => %{"count" => 1}, "unset" => ["note"], "append" => %{"list" => ["c"]}},
        scope
      )

    assert third.field_revs ==
             second.field_revs
             |> Map.delete("note")
             |> Map.merge(%{"count" => third.rev, "list" => third.rev})

    assert third.content["list"] == ["a", "b", "c"]
    assert third.content["count"] == 2
    refute Map.has_key?(third.content, "note")
  end

  test "createIfNotExists preserves existing stamps and replacement drops omitted keys", %{
    scope: scope
  } do
    first = write!(%{"createIfNotExists" => @attrs}, scope)
    assert first.field_revs == %{"title" => first.rev, "note" => first.rev}
    noop = write!(%{"createIfNotExists" => %{@attrs | "title" => "ignored"}}, scope)
    assert noop.rev == first.rev
    assert noop.field_revs == first.field_revs
    replacement = @attrs |> Map.delete("note") |> Map.put("extra", 1)
    updated = write!(%{"createOrReplace" => replacement}, scope)
    assert updated.field_revs == %{"title" => first.rev, "extra" => updated.rev}
  end

  test "flat, nested and patched revision attributes cannot forge stamps or become content", %{
    scope: scope
  } do
    fake = %{"field_revs" => %{"note" => "fake"}, "_fieldRevs" => %{"note" => "fake"}}
    {:ok, flat} = Writer.create_document(@type_name, Map.merge(@attrs, fake), @dataset, scope)
    nested_attrs = Map.merge(fake, %{"_id" => "nested", "content" => Map.put(fake, "note", "B")})
    refute Map.has_key?(Writer.from_envelope(nested_attrs), "field_revs")
    refute Map.has_key?(Writer.from_envelope(nested_attrs), "_fieldRevs")
    {:ok, nested} = Writer.upsert_document(@type_name, nested_attrs, @dataset, scope)
    patched = patch!(%{"set" => Map.put(fake, "note", "C")}, scope)

    for doc <- [flat, nested, patched] do
      saved = Repo.reload!(doc)
      assert saved.field_revs["note"] == saved.rev
      assert Map.take(saved.content, Map.keys(fake)) == %{}
      assert Map.take(saved.field_revs, Map.keys(fake)) == %{}
    end
  end

  test "the first edit of an unstamped row retains its previous rev for unchanged fields", %{
    scope: scope
  } do
    first = write!(%{"create" => @attrs}, scope)
    Repo.update!(change(first, field_revs: %{}))
    next = patch!(%{"set" => %{"note" => "changed"}}, scope)
    assert next.field_revs == %{"title" => first.rev, "note" => next.rev}
  end

  test "direct publish tracks the committed row and no-op changes retain their stamps", %{
    scope: scope
  } do
    direct = %{"createOrReplace" => @attrs, "publish" => true}
    first = write!(direct, scope)
    assert first.field_revs == %{"title" => first.rev, "note" => first.rev}
    second = write!(put_in(direct, ["createOrReplace", "note"], "updated"), scope)
    assert second.field_revs == %{"title" => first.rev, "note" => second.rev}
    unchanged = patch!(%{"set" => %{"note" => "updated"}}, scope)
    assert unchanged.field_revs == second.field_revs
  end

  test "a fork preserves published stamps and a republish compares the previous published row", %{
    scope: scope
  } do
    write!(%{"create" => @attrs}, scope)
    pub = write!(%{"publish" => @target}, scope)
    assert pub.field_revs == %{"title" => pub.rev, "note" => pub.rev}
    draft = patch!(%{"set" => %{"note" => "B"}}, scope)
    assert draft.field_revs == %{"title" => pub.rev, "note" => draft.rev}
    next = write!(%{"publish" => @target}, scope)
    assert next.field_revs == %{"title" => pub.rev, "note" => next.rev}

    {:ok, [export]} =
      Repo.transaction(fn ->
        Export.export_stream(@dataset, [type: @type_name, perspective: :published] ++ scope)
        |> Enum.to_list()
      end)

    refute Map.has_key?(export, "_fieldRevs")
    refute Map.has_key?(export, "field_revs")
    refute Jason.encode!(export) =~ pub.rev
    {:ok, _} = Content.unpublish_document("stamps", @type_name, @dataset, scope)
    {:ok, copy} = Content.get_document("drafts.stamps", @type_name, @dataset, scope)
    assert copy.field_revs == next.field_revs
  end
end
