defmodule Barkpark.Content.Papers.TitleIntentTest do
  use Barkpark.DataCase, async: false

  alias Barkpark.{Content, LabelFixtures, TenancyFixtures}
  alias Barkpark.Content.{CallerContext, Envelope}
  alias BarkparkWeb.ShareMeta

  @ds "production"
  @id "paper-intent"
  @name "Field notes"

  setup do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]
    %{scope: scope}
  end

  defp create(scope, content, outer \\ %{"title" => @name}) do
    attrs = Map.merge(%{"doc_id" => @id, "content" => content}, outer)
    {:ok, draft} = Content.create_document("paper", attrs, @ds, scope)
    draft
  end

  defp mutate(scope, op) do
    assert {:ok, _} = Content.apply_mutations([op], @ds, scope)
    Content.get_paper(Content.draft_id(@id), @ds, scope)
  end

  defp patch(scope, op) do
    mutate(scope, %{"patch" => Map.merge(%{"id" => @id, "type" => "paper"}, op)})
  end

  defp blocks do
    [
      %{
        "id" => "p",
        "type" => "paragraph",
        "content" => [%{"type" => "text", "value" => "Morning tide"}]
      },
      %{"id" => "photo", "type" => "image", "src" => "/coast.jpg"}
    ]
  end

  defp assert_title(doc, title) do
    assert doc.title == title
    assert doc.content["title"] == title
    assert Envelope.render(doc)["title"] == title
  end

  defp assert_card(doc, title, alt) do
    card = doc.content["preview"]
    assert %{"title" => ^title, "image" => %{"url" => "/coast.jpg", "alt" => ^alt}} = card
    assert ShareMeta.manifest(doc.content, "/papers/" <> @id, "paper", doc.title) == card
  end

  test "omission on a nested round trip preserves the supplied name, null clears it", ctx do
    first = create(ctx.scope, %{})
    assert_title(first, @name)
    attrs = %{"doc_id" => @id, "content" => first.content}
    {:ok, same} = Content.upsert_document("paper", attrs, @ds, ctx.scope)
    assert_title(same, @name)

    clear = Map.merge(attrs, %{"title" => nil, "content" => same.content})
    {:ok, cleared} = Content.upsert_document("paper", clear, @ds, ctx.scope)
    assert is_nil(cleared.title)
    refute Map.has_key?(cleared.content, "title")
    assert Envelope.render(cleared)["title"] == @id
  end

  test "an outer rename and clear leave a distinct inner field alone", ctx do
    inner = "Independent name"
    create(ctx.scope, %{"title" => inner})
    renamed = patch(ctx.scope, %{"set" => %{"title" => "New column"}})
    assert renamed.title == "New column"
    assert renamed.content["title"] == inner
    assert Envelope.render(renamed)["title"] == inner
    cleared = patch(ctx.scope, %{"unset" => ["title"]})
    assert is_nil(cleared.title)
    assert cleared.content["title"] == inner
    assert Envelope.render(cleared)["title"] == inner
  end

  test "flat create, replace and two patch renames stamp the final title and fallback alt", ctx do
    attrs = %{"_id" => @id, "_type" => "paper", "blocks" => blocks(), "title" => @name}
    draft = mutate(ctx.scope, %{"create" => attrs})
    assert_title(draft, @name)
    assert_card(draft, @name, @name)

    next = mutate(ctx.scope, %{"replace" => Map.put(attrs, "title", "New name")})
    assert_title(next, "New name")
    assert_card(next, "New name", "New name")

    for title <- ["Sea charts", "Island guide"] do
      changed = patch(ctx.scope, %{"set" => %{"title" => title}})
      assert_title(changed, title)
      assert_card(changed, title, title)
    end
  end

  test "a fork records its new title and a clear removes both stamped copies", ctx do
    content = LabelFixtures.with_named_labels(%{"blocks" => blocks()}, @ds, ["coast", "travel"])
    create(ctx.scope, content)
    {:ok, _} = Content.publish_document(@id, "paper", @ds, ctx.scope)
    renamed = patch(ctx.scope, %{"set" => %{"title" => "Island guide"}})
    assert_title(renamed, "Island guide")
    assert_card(renamed, "Island guide", "Island guide")
    assert_title(Content.get_paper(@id, @ds, ctx.scope), @name)

    cleared = patch(ctx.scope, %{"unset" => ["title"]})
    assert is_nil(cleared.title)
    refute Map.has_key?(cleared.content, "title")
    assert_card(cleared, nil, nil)
    assert Envelope.render(cleared)["title"] == @id
    refute Jason.encode!(Envelope.render(cleared)) =~ "Island guide"
  end

  test "an image's own alt survives a null patch even when it equals the old title", ctx do
    [p, image] = blocks()
    create(ctx.scope, %{"blocks" => [p, Map.put(image, "alt", @name)]})
    cleared = patch(ctx.scope, %{"set" => %{"title" => nil}})
    assert is_nil(cleared.title)
    assert_card(cleared, nil, @name)
    assert get_in(Envelope.render(cleared), ["preview", "image", "alt"]) == @name
  end

  test "a private preview source never becomes a recorded title on create or rename", ctx do
    {:ok, schema} =
      Content.upsert_schema(
        %{
          "name" => "paper",
          "title" => "Papers",
          "visibility" => "public",
          "fields" => [%{"name" => "name", "type" => "string", "private" => true}],
          "list_preview" => %{"title" => "name"}
        },
        @ds,
        ctx.scope
      )

    first = create(ctx.scope, %{"name" => "Private north"}, %{})
    second = patch(ctx.scope, %{"set" => %{"name" => "Private east"}})

    attrs = %{
      "_type" => "paper",
      "_id" => @id,
      "title" => "Private east",
      "name" => "Private west",
      "blocks" => blocks()
    }

    third = mutate(ctx.scope, %{"createOrReplace" => attrs})

    for {doc, name} <- [
          {first, "Private north"},
          {second, "Private east"},
          {third, "Private west"}
        ] do
      assert doc.title == name
      refute Map.has_key?(doc.content, "title")
      fields = Envelope.render(doc, schema, CallerContext.anonymous())
      assert fields["title"] == @id
      refute Jason.encode!(fields) =~ "Private"
    end

    assert_card(third, nil, nil)
  end
end
